#include "QfiQuickInstruments.h"

#include "qfi_EADI.h"
#include "qfi_EHSI.h"

#include <QPainter>

namespace {

// qfi 英制换算（VehicleState 是公制 SI）：
//   ft = m * 3.28084
//   kt = m/s * 1.94384
//   fpm*1000 = m/s * 196.850 / 1000（qfi_EADI.cpp 的 VSI 带按 fpm/1000 分段，±6.8 封顶）
const double FT_PER_M = 3.28084;
const double KT_PER_MPS = 1.94384;
const double KPFT_PER_MPS = 0.19685;

} // namespace

// ------------------------------------------------------------ QfiQuickEadi

QfiQuickEadi::QfiQuickEadi(QQuickItem *parent)
    : QQuickPaintedItem(parent)
    , m_eadi(new qfi_EADI(nullptr))
{
    // QGraphicsView 默认带边框和滚动条，叠在 QML 里都要关掉
    m_eadi->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    m_eadi->setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    m_eadi->setFrameShape(QFrame::NoFrame);
    // 顶栏标注与气压基准：FD = 飞行指引仪；1013.25 MB = 标准气压
    m_eadi->setFltMode(qfi_EADI::FltMode::FD);
    m_eadi->setPressure(1013.25, qfi_EADI::PressureMode::MB);
    m_eadi->resize(150, 150);
}

QfiQuickEadi::~QfiQuickEadi() = default;

void QfiQuickEadi::paint(QPainter *painter)
{
    const QSize size(qRound(width()), qRound(height()));
    if (size.width() < 16 || size.height() < 16) {
        return;
    }
    if (m_eadi->size() != size) {
        // resize 触发 qfi 的 resizeEvent → 按 300x300 设计尺寸重算 scaleX/scaleY
        m_eadi->resize(size);
    }
    m_eadi->render(painter);
}

void QfiQuickEadi::apply()
{
    m_eadi->setPitch(m_pitch);
    m_eadi->setRoll(m_roll);
    m_eadi->setHeading(m_heading);
    m_eadi->setAltitude(m_altitude * FT_PER_M);
    m_eadi->setAirspeed(m_speed * KT_PER_MPS);
    m_eadi->setClimbRate(m_climbRate * KPFT_PER_MPS);
    m_eadi->redraw();
    update();
}

void QfiQuickEadi::setPitch(double pitch)
{
    if (m_pitch == pitch) return;
    m_pitch = pitch;
    apply();
}

void QfiQuickEadi::setRoll(double roll)
{
    if (m_roll == roll) return;
    m_roll = roll;
    apply();
}

void QfiQuickEadi::setHeading(double heading)
{
    if (m_heading == heading) return;
    m_heading = heading;
    apply();
}

void QfiQuickEadi::setAltitude(double altitude)
{
    if (m_altitude == altitude) return;
    m_altitude = altitude;
    apply();
}

void QfiQuickEadi::setSpeed(double speed)
{
    if (m_speed == speed) return;
    m_speed = speed;
    apply();
}

void QfiQuickEadi::setClimbRate(double climbRate)
{
    if (m_climbRate == climbRate) return;
    m_climbRate = climbRate;
    apply();
}

// ------------------------------------------------------------ QfiQuickEhsi

QfiQuickEhsi::QfiQuickEhsi(QQuickItem *parent)
    : QQuickPaintedItem(parent)
    , m_ehsi(new qfi_EHSI(nullptr))
{
    m_ehsi->setHorizontalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    m_ehsi->setVerticalScrollBarPolicy(Qt::ScrollBarAlwaysOff);
    m_ehsi->setFrameShape(QFrame::NoFrame);
    m_ehsi->resize(150, 150);
}

QfiQuickEhsi::~QfiQuickEhsi() = default;

void QfiQuickEhsi::paint(QPainter *painter)
{
    const QSize size(qRound(width()), qRound(height()));
    if (size.width() < 16 || size.height() < 16) {
        return;
    }
    if (m_ehsi->size() != size) {
        m_ehsi->resize(size);
    }
    m_ehsi->render(painter);
}

void QfiQuickEhsi::apply()
{
    m_ehsi->setHeading(m_heading);
    m_ehsi->setCourse(m_course);
    m_ehsi->setBearing(m_bearing, m_bearingVisible);
    m_ehsi->redraw();
    update();
}

void QfiQuickEhsi::setHeading(double heading)
{
    if (m_heading == heading) return;
    m_heading = heading;
    apply();
}

void QfiQuickEhsi::setCourse(double course)
{
    if (m_course == course) return;
    m_course = course;
    apply();
}

void QfiQuickEhsi::setBearing(double bearing)
{
    if (m_bearing == bearing) return;
    m_bearing = bearing;
    apply();
}

void QfiQuickEhsi::setBearingVisible(bool bearingVisible)
{
    if (m_bearingVisible == bearingVisible) return;
    m_bearingVisible = bearingVisible;
    apply();
}
