#ifdef GL_ES
precision mediump float;
#endif

// 环形进度仪表弧（Qt 5.12 ShaderEffect 片元着色器）。
// 顶部起点、顺时针；percent=0 时只剩轨道；软端帽近似圆头。
// 设计动机：遥测 100Hz→显示 30Hz 每帧只改 uniform percent，GPU 合成
// 零 CPU 光栅——Canvas 全量重绘的替代方案（2026-10-21 PFD 去 Canvas）。
//
// 2026-10-22 通用化（四分之一环支持，全环视觉等值）：
//   uCenter 圆心可偏移——全环 (0.5,0.5)；右上四分之一环 (0,1)（item 左
//   下角），弧体占右上 90°（12 点→3 点），数值区落弧内右下。
//   d 改按像素半径 uRingR 归一（原 length(c)*2 相对半宽）——全环
//   uRingR=0.41×min 边与原 R=0.82 等值；顺带修正非正方形 item 的椭圆环。
//   span 弧跨度——1=全环；0.25=四分之一环；0.75=3/4 圆环，轨道与进度弧
//   都裁到 0..span。
//   uStart 起始角（全圈归一，默认 0=12 点）——0.625 时弧从 7 点半起，
//   3/4 环缺口朝正下方（与居中数值/单位文字呼应）。

uniform float percent;      // 0..1 进度
uniform vec4  trackColor;   // 轨道（含 alpha）
uniform vec4  arcColor;     // 进度弧
uniform float ringWidth;    // 环带半宽（相对 uRingR 归一）
uniform vec2  uCenter;      // 圆心（归一化坐标）
uniform vec2  uSizePx;      // item 像素尺寸
uniform float uRingR;       // 环带中心半径（像素）
uniform float span;         // 弧跨度 0..1（1=全环）
uniform float uStart;       // 起始角 0..1（0=12 点顶，顺时针）

varying vec2 qt_TexCoord0;

const float PI = 3.14159265;

void main() {
    vec2 c = (qt_TexCoord0 - uCenter) * uSizePx;   // 像素坐标，圆心可偏
    float d = length(c) / uRingR;                  // 圆心 0 → 环带中心 1
    float aa = 0.035;                              // 抗锯齿带宽
    float band = 1.0 - smoothstep(ringWidth - aa, ringWidth + aa, abs(d - 1.0));

    // 顶部起、顺时针的参数角 0..1（方向不受圆心偏移影响），再平移到
    // uStart 起点（fract 保持 0..1 环绕）
    float ang = fract(fract(atan(c.x, -c.y) / (2.0 * PI)) - uStart);

    // 端点羽化 ≈ 圆头帽（角度容差由环宽换算；0.73 = 原 (0.075/0.82)*0.6 等值）
    float feather = ringWidth * 0.73;

    // 轨道裁到 0..span（span≥0.999 全环不裁，避免 ang=0/1 重合处断弧）
    float inSpan = mix(smoothstep(span + feather, span - feather, ang),
                       1.0, step(0.999, span));

    // 进度弧：percent 映射到 0..span
    float p = clamp(percent, 0.0, 1.0) * span;
    float on = step(0.002, percent)
             * smoothstep(p + feather, max(p - feather, 0.0), ang)
             * inSpan;
    on = clamp(on, 0.0, 1.0);

    vec3 rgb = mix(trackColor.rgb, arcColor.rgb, on);
    float a = band * inSpan * mix(trackColor.a, arcColor.a, on);
    gl_FragColor = vec4(rgb * a, a);        // ShaderEffect 走预乘输出
}
