#include "framelesshelper.h"

#include <QPoint>
#include <QPointF>
#include <QWindow>

#include <dwmapi.h>
#include <windows.h>
#include <windowsx.h>

// MinGW 7.3 的头文件缺失以下 Win10/11 常量（值取自微软 SDK）
#ifndef SM_CXPADDEDBORDER
#define SM_CXPADDEDBORDER 92
#endif
#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34          // Win11 22H1+：窗口边框颜色
#endif
#ifndef DWMWA_COLOR_NONE
#define DWMWA_COLOR_NONE 0xFFFFFFFE    // 边框"无色"
#endif

void FramelessHelper::setWindow(QWindow *window)
{
    m_window = window;
    // 关键时序修正：本 filter 在 engine.load() 之前安装，但 setWindow 只能
    // 在 load 之后调用（此时才有窗口对象）——窗口**创建期**的 WM_NCCALCSIZE
    // 已错过（m_window 尚为 null，未被拦截），标题栏布局就此定型。这里
    // 主动触发一次框架重算，让系统重发 WM_NCCALCSIZE，此时 m_window 已
    // 就位、拦截才真正生效（实测缺这一步标题栏不消失）。
    HWND hwnd = reinterpret_cast<HWND>(window->winId());
    SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE
                 | SWP_NOZORDER | SWP_NOACTIVATE);

    // 去掉 NCCALCSIZE=0 后残留的 1px DWM 边框线（企业级终审：应用自绘
    // 顶栏已有 Theme.border 分隔，DWM 描边是双重复线）。两招并用、静默
    // 容错：DWMWA_BORDER_COLOR=NONE 在 Win11 22H1+ 生效（Win10 返回错误
    // 码忽略）；零延伸在部分 Win10 版本消除白边。只去边框色——DWM 阴影
    // 与 Win11 圆角保留（投影是窗口分层的关键视觉）。
    const DWORD colorNone = DWMWA_COLOR_NONE;
    DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &colorNone,
                          sizeof(colorNone));
    const MARGINS margins = { 0, 0, 0, 0 };
    DwmExtendFrameIntoClientArea(hwnd, &margins);
}

bool FramelessHelper::nativeEventFilter(const QByteArray &eventType,
                                        void *message, long *result)
{
    if (eventType != QByteArrayLiteral("windows_generic_MSG") || m_window.isNull())
        return false;

    MSG *msg = static_cast<MSG *>(message);
    if (msg->hwnd != reinterpret_cast<HWND>(m_window->winId()))
        return false;

    switch (msg->message) {
    case WM_NCCALCSIZE:
        return onNcCalcSize(message, result);
    case WM_NCHITTEST:
        return onNcHitTest(message, result);
    default:
        return false;
    }
}

// 非客户区重算：返回 0 让客户区占满整个窗口矩形（系统标题栏与边框不占
// 空间，视觉由 QML 自绘）。最大化时把客户区缩回屏幕内，否则四周内容被裁
// 掉约 8px。逻辑与拆分前逐行一致。
bool FramelessHelper::onNcCalcSize(void *message, long *result)
{
    MSG *msg = static_cast<MSG *>(message);
    // wParam==TRUE：系统请求重算非客户区。
    if (msg->wParam != TRUE)
        return false;

    if (IsZoomed(msg->hwnd)) {
        const int frameX = GetSystemMetrics(SM_CXSIZEFRAME)
                         + GetSystemMetrics(SM_CXPADDEDBORDER);
        const int frameY = GetSystemMetrics(SM_CYSIZEFRAME)
                         + GetSystemMetrics(SM_CXPADDEDBORDER);
        auto *rc = reinterpret_cast<RECT *>(msg->lParam);
        rc->left += frameX;
        rc->top += frameY;
        rc->right -= frameX;
        rc->bottom -= frameY;
    }
    *result = 0;
    return true;
}

// 命中测试：边缘 8 向缩放 + 标题栏拖动区（HTCAPTION），右端窗口控制按钮
// 与左端豁免带除外。逻辑与拆分前逐行一致。
bool FramelessHelper::onNcHitTest(void *message, long *result)
{
    MSG *msg = static_cast<MSG *>(message);
    // lParam 是屏幕物理像素；Qt 几何是逻辑像素（manifest dpiAware
    // + AA_EnableHighDpiScaling），按 devicePixelRatio 归一后比较。
    const qreal dpr = m_window->devicePixelRatio();
    if (dpr <= 0)
        return false;
    const QPointF logicalScreen(GET_X_LPARAM(msg->lParam) / dpr,
                                GET_Y_LPARAM(msg->lParam) / dpr);
    const QPointF rel = logicalScreen
                        - QPointF(m_window->x(), m_window->y());
    const qreal w = m_window->width();
    const qreal h = m_window->height();
    const bool maximized =
        (m_window->windowStates() & Qt::WindowMaximized) != 0;

    // 边缘 8 向缩放（最大化时交给系统，不再手动给边缘命中）
    if (!maximized) {
        const qreal b = m_resizeBorder;
        const bool nearL = rel.x() < b;
        const bool nearR = rel.x() > w - b;
        const bool nearT = rel.y() < b;
        const bool nearB = rel.y() > h - b;
        if (nearT && nearL)      { *result = HTTOPLEFT;     return true; }
        if (nearT && nearR)      { *result = HTTOPRIGHT;    return true; }
        if (nearB && nearL)      { *result = HTBOTTOMLEFT;  return true; }
        if (nearB && nearR)      { *result = HTBOTTOMRIGHT; return true; }
        if (nearL)               { *result = HTLEFT;        return true; }
        if (nearR)               { *result = HTRIGHT;       return true; }
        if (nearT)               { *result = HTTOP;         return true; }
        if (nearB)               { *result = HTBOTTOM;      return true; }
    }

    // 标题栏拖动区：顶栏高度内、左右端排除区之外（左端豁免覆盖
    // 设置页"‹ 返回"等落在窗口左上角的可交互按钮）。
    // HTCAPTION 让系统接管：拖动移动、双击最大化/还原、贴边分屏
    // 全部原生，最大化时拖动=系统级还原跟随。
    if (rel.y() < m_titleBarHeight && rel.x() < w - m_excludeRight
            && rel.x() >= m_excludeLeft) {
        *result = HTCAPTION;
        return true;
    }
    return false;   // 其余区域 HTCLIENT，QML 正常收鼠标
}
