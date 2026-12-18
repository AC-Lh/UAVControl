// 坐标系转换：WGS84（MAVLink/任务数据）↔ GCJ-02（高德瓦片空间）。
//
// 为什么必须有这一层：高德 Web 瓦片（路网 style=8 / 卫星 style=6）使用
// GCJ-02（"火星坐标"），而飞控遥测、Home 点、任务航点、轨迹全是 WGS84。
// 两者直接叠加在国内会有数百米级系统性偏移（北京实测约 0.0014° /
// 0.0062° ≈ 150m / 530m），机标与影像对不上——航线规划与飞行判读都会
// 建立在错误的地理位置上。
//
// 约定：业务数据始终保存 WGS84；本模块只在"投影边界"调用——
//   显示：WGS84 → GCJ-02（叠加层画到瓦片空间）
//   取点：GCJ-02 → WGS84（点击/拖拽写回任务模型、坐标读数）
// 中国境外坐标原样返回（GCJ-02 只在中国范围内有偏移算法）。
//
// 正向公式是公开的 GCJ-02 变换；反向没有闭式解，用不动点迭代反解，
// 4 次迭代互逆误差 < 1e-9°（亚厘米级），对地图显示与任务坐标足够。

var PI = 3.1415926535897932384626;
var A = 6378245.0;                    // 克拉索夫斯基椭球长半轴
var EE = 0.00669342162296594323;      // 第一偏心率平方

// 中国范围粗判（境外不做偏移；边界附近的越界误差在米级，可接受）
function outOfChina(lat, lon) {
    return lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271;
}

function transformLat(x, y) {
    var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y
              + 0.2 * Math.sqrt(Math.abs(x));
    ret += (20.0 * Math.sin(6.0 * x * PI) + 20.0 * Math.sin(2.0 * x * PI)) * 2.0 / 3.0;
    ret += (20.0 * Math.sin(y * PI) + 40.0 * Math.sin(y / 3.0 * PI)) * 2.0 / 3.0;
    ret += (160.0 * Math.sin(y / 12.0 * PI) + 320.0 * Math.sin(y * PI / 30.0)) * 2.0 / 3.0;
    return ret;
}

function transformLon(x, y) {
    var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y
              + 0.1 * Math.sqrt(Math.abs(x));
    ret += (20.0 * Math.sin(6.0 * x * PI) + 20.0 * Math.sin(2.0 * x * PI)) * 2.0 / 3.0;
    ret += (20.0 * Math.sin(x * PI) + 40.0 * Math.sin(x / 3.0 * PI)) * 2.0 / 3.0;
    ret += (150.0 * Math.sin(x / 12.0 * PI) + 300.0 * Math.sin(x / 30.0 * PI)) * 2.0 / 3.0;
    return ret;
}

// WGS84 → GCJ-02。返回 [lat, lon]。
// 非有限值原样返回（与地图层"无效坐标不伪装"的既有语义一致）。
function wgsToGcj(lat, lon) {
    lat = Number(lat); lon = Number(lon);
    if (!isFinite(lat) || !isFinite(lon)) return [lat, lon];
    if (outOfChina(lat, lon)) return [lat, lon];
    var dLat = transformLat(lon - 105.0, lat - 35.0);
    var dLon = transformLon(lon - 105.0, lat - 35.0);
    var radLat = lat / 180.0 * PI;
    var magic = Math.sin(radLat);
    magic = 1 - EE * magic * magic;
    var sqrtMagic = Math.sqrt(magic);
    dLat = (dLat * 180.0) / ((A * (1 - EE)) / (magic * sqrtMagic) * PI);
    dLon = (dLon * 180.0) / (A / sqrtMagic * Math.cos(radLat) * PI);
    return [lat + dLat, lon + dLon];
}

// GCJ-02 → WGS84（不动点迭代反解）。返回 [lat, lon]。
function gcjToWgs(lat, lon) {
    lat = Number(lat); lon = Number(lon);
    if (!isFinite(lat) || !isFinite(lon)) return [lat, lon];
    if (outOfChina(lat, lon)) return [lat, lon];
    var wLat = lat;
    var wLon = lon;
    for (var i = 0; i < 4; ++i) {
        var g = wgsToGcj(wLat, wLon);
        wLat += lat - g[0];
        wLon += lon - g[1];
    }
    return [wLat, wLon];
}
