#ifdef GL_ES
precision mediump float;
#endif

// 环形进度仪表弧（Qt 5.12 ShaderEffect 片元着色器）。
// 顶部起点、顺时针；percent=0 时只剩轨道；软端帽近似圆头。
// 设计动机：遥测 100Hz→显示 30Hz 每帧只改 uniform percent，GPU 合成
// 零 CPU 光栅——Canvas 全量重绘的替代方案（2026-10-21 PFD 去 Canvas）。

uniform float percent;      // 0..1 进度
uniform vec4  trackColor;   // 轨道（含 alpha）
uniform vec4  arcColor;     // 进度弧
uniform float ringWidth;    // 环带半宽（归一化，0..0.5）

varying vec2 qt_TexCoord0;

const float PI = 3.14159265;

void main() {
    vec2 c = qt_TexCoord0 - vec2(0.5);
    float d = length(c) * 2.0;              // 圆心 0 → 边缘 1
    float R = 0.82;                         // 环带中心半径
    float aa = 0.035;                       // 抗锯齿带宽
    float band = 1.0 - smoothstep(ringWidth - aa, ringWidth + aa, abs(d - R));

    // 顶部起、顺时针的参数角 0..1
    float ang = fract(atan(c.x, -c.y) / (2.0 * PI));

    // 端点羽化 ≈ 圆头帽（角度容差由环宽换算）
    float feather = (ringWidth / R) * 0.6;
    float on = step(0.002, percent)
             * smoothstep(percent + feather, max(percent - feather, 0.0), ang);
    on = clamp(on, 0.0, 1.0);

    vec3 rgb = mix(trackColor.rgb, arcColor.rgb, on);
    float a = band * mix(trackColor.a, arcColor.a, on);
    gl_FragColor = vec4(rgb * a, a);        // ShaderEffect 走预乘输出
}
