#ifndef FRAMELESSHELPER_H
#define FRAMELESSHELPER_H

#include <QAbstractNativeEventFilter>
#include <QPointer>

class QWindow;

// Windows 无边框窗口的原生支持（自绘标题栏版）。
//
// 为什么走原生事件而不是 QML 手写拖动/缩放：Qt 5.12 没有
// startSystemMove()/startSystemResize()（5.15 才有），QML 手写拖动会丢掉
// Aero Snap/贴边/系统动画，8 向手写缩放的边界情况（多屏、DPI、最小尺寸）
// 极难穷举。本类采用 Qt 官方 DWM Custom Frame 示例同款思路：
//   1. 保留窗口的原生 WS_CAPTION|WS_THICKFRAME 样式（系统 sizing/贴边/
//      最大化动画/Alt+Space 菜单全部原生可用）；
//   2. WM_NCCALCSIZE 返回 0 —— 非客户区被吃掉，客户区占满整个窗口，
//      系统标题栏视觉消失，由 QML 顶部状态栏充当自绘标题栏；
//   3. WM_NCHITTEST 自定义命中：窗口边缘 8 向缩放、顶部 32 逻辑像素内
//      HTCAPTION（系统级拖动，双击最大化/拖拽还原免费获得）、右端窗口
//      控制按钮区除外（否则按钮收不到鼠标——HTCAPTION 的点击由系统消费）。
//
// 仅支持单主窗口（本应用无第二个无边框需求）。仅 Windows 有效，其他
// 平台 nativeEventFilter 不被触发，setWindow 后等于无操作。
// QObject 多继承（2026-10-20）：告警条迁入顶栏后，其可点击区需要随告警
// 状态动态扩豁免带（HTCAPTION 纯几何判定，QML 侧按条宽实时调
// setCaptionExcludeRight），故经 setContextProperty 暴露给 QML。
class FramelessHelper : public QObject, public QAbstractNativeEventFilter
{
    Q_OBJECT
public:
    explicit FramelessHelper(QObject *parent = nullptr) : QObject(parent) {}

    void setWindow(QWindow *window);
    // 标题栏拖动区高度（逻辑像素），须与 QML 顶部状态栏高度一致
    void setTitleBarHeight(int logicalPx) { m_titleBarHeight = logicalPx; }
    // 标题栏右端排除区宽度（逻辑像素）：窗口控制按钮组 + 右边距，
    // 该区域内不返回 HTCAPTION，让 QML 按钮收到点击
    Q_INVOKABLE void setCaptionExcludeRight(int logicalPx) { m_excludeRight = logicalPx; }
    // 标题栏左端排除区宽度（逻辑像素）：设置页等全窗覆盖层若把可交互
    // 按钮放在窗口左上角（如设置页"‹ 返回"），落在拖动区内的点击会被
    // 系统消费，必须豁免。主界面顶栏左端对应区域为 logo/标题（非交互），
    // 拖动区损失可忽略。
    // Q_INVOKABLE：豁免带必须按实际控件右缘动态设置（2026-12-02 审查 S-08）
    Q_INVOKABLE void setCaptionExcludeLeft(int logicalPx) { m_excludeLeft = logicalPx; }
    // 边缘缩放命中带宽度（逻辑像素）
    void setResizeBorder(int logicalPx) { m_resizeBorder = logicalPx; }

    bool nativeEventFilter(const QByteArray &eventType, void *message,
                           long *result) override;

private:
    // ---- 原生消息分支（R12 2026-12-03 纯搬移，几何逻辑一行未改）----
    // 参数沿用 nativeEventFilter 的 message/result：实现内才转成 MSG*，
    // 头文件因此不需要引入 <windows.h>。返回 true = 已处理并写入 *result。
    // 注：代码中不存在 WM_GETMINMAXINFO 分支（尺寸限制由系统按 WS_THICKFRAME
    // 默认策略处理），因此未新增空分支——那会改变"未处理"语义。
    bool onNcCalcSize(void *message, long *result);
    bool onNcHitTest(void *message, long *result);

    QPointer<QWindow> m_window;
    int m_titleBarHeight = 32;
    int m_excludeRight = 144;
    int m_excludeLeft = 0;
    int m_resizeBorder = 6;
};

#endif // FRAMELESSHELPER_H
