#ifndef QFIQUICKINSTRUMENTS_H
#define QFIQUICKINSTRUMENTS_H

#include <QQuickPaintedItem>

class qfi_EADI;
class qfi_EHSI;

// QFlightInstruments（MIT，third_party/QFlightInstruments）→ Qt Quick 薄封装。
//
// qfi 的仪表是 QGraphicsView 子类（SVG 表盘 + QPainter 绘制），仓库没有官方
// QML 封装；这里用 QQuickPaintedItem 承载：paint() 时先把 view resize 到
// item 尺寸，再用 QGraphicsView::render(QPainter*) 直接渲染 —— widget 无需
// show，矢量内容按目标尺寸重新栅格化，缩放不失真。
//
// 尺寸：qfi 内部按 300x300 设计尺寸做 scaleX/scaleY 自适应（见 qfi_EADI.cpp
// 的 resizeEvent），任意尺寸都能正确布局；为避免 X/Y 比例不一致导致表盘
// 拉伸，item 保持正方形使用（150x150）。
//
// 单位约定：对外一律与 VehicleState 一致（角度=度，高度=米，速度=m/s，
// 升降率=m/s）；qfi 的英制换算（ft / kt / fpm×1000，见 example/MainWindow.cpp
// 与 qfi_EADI.cpp 的 ±6.8 上限）全部收在本层，QML 侧零换算。
//
// 注意：qfi 控件是 QWidget 系，必须在 QApplication 下构造（main.cpp 已切回
// QApplication；QGC 同样是 QApplication + QML 组合）。

// 电子姿态指引仪（EADI）：姿态球 + 航向带 + 空速/高度带 + 升降率。
class QfiQuickEadi : public QQuickPaintedItem
{
    Q_OBJECT

    // 角度一律为度（VehicleState 的 ATTITUDE 已做弧度→度转换）
    Q_PROPERTY(double pitch READ pitch WRITE setPitch)
    Q_PROPERTY(double roll READ roll WRITE setRoll)
    Q_PROPERTY(double heading READ heading WRITE setHeading)
    // 高度[米]、速度[m/s]、升降率[m/s]
    Q_PROPERTY(double altitude READ altitude WRITE setAltitude)
    Q_PROPERTY(double speed READ speed WRITE setSpeed)
    Q_PROPERTY(double climbRate READ climbRate WRITE setClimbRate)

public:
    explicit QfiQuickEadi(QQuickItem *parent = nullptr);
    ~QfiQuickEadi() override;

    void paint(QPainter *painter) override;

    double pitch() const { return m_pitch; }
    void setPitch(double pitch);
    double roll() const { return m_roll; }
    void setRoll(double roll);
    double heading() const { return m_heading; }
    void setHeading(double heading);
    double altitude() const { return m_altitude; }
    void setAltitude(double altitude);
    double speed() const { return m_speed; }
    void setSpeed(double speed);
    double climbRate() const { return m_climbRate; }
    void setClimbRate(double climbRate);

private:
    void apply();

    qfi_EADI *m_eadi = nullptr;   // 无 QWidget 父对象，本类全权持有

    double m_pitch = 0.0;      // deg
    double m_roll = 0.0;       // deg
    double m_heading = 0.0;    // deg
    double m_altitude = 0.0;   // m
    double m_speed = 0.0;      // m/s
    double m_climbRate = 0.0;  // m/s
};

// 电子水平状态指示器（EHSI）：罗盘环 + 航向/航迹 + 方位指针。
// 已注册 QML 类型（备用）；尚未接入 UI —— CompassGauge 的返航/航点方位
// 标记升级为 EHSI 方位指针时的现成路径。
class QfiQuickEhsi : public QQuickPaintedItem
{
    Q_OBJECT

    Q_PROPERTY(double heading READ heading WRITE setHeading)
    Q_PROPERTY(double course READ course WRITE setCourse)
    // 绝对方位角（度，0=正北），与 MAVLink bearing 语义一致
    Q_PROPERTY(double bearing READ bearing WRITE setBearing)
    Q_PROPERTY(bool bearingVisible READ bearingVisible WRITE setBearingVisible)

public:
    explicit QfiQuickEhsi(QQuickItem *parent = nullptr);
    ~QfiQuickEhsi() override;

    void paint(QPainter *painter) override;

    double heading() const { return m_heading; }
    void setHeading(double heading);
    double course() const { return m_course; }
    void setCourse(double course);
    double bearing() const { return m_bearing; }
    void setBearing(double bearing);
    bool bearingVisible() const { return m_bearingVisible; }
    void setBearingVisible(bool bearingVisible);

private:
    void apply();

    qfi_EHSI *m_ehsi = nullptr;

    double m_heading = 0.0;        // deg
    double m_course = 0.0;         // deg
    double m_bearing = 0.0;        // deg
    bool m_bearingVisible = false;
};

#endif // QFIQUICKINSTRUMENTS_H
