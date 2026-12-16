#ifndef MISSIONFILE_H
#define MISSIONFILE_H

#include <QObject>
#include <QVariantList>
#include <QString>
#include <QStringList>

// 任务文件的读写。
//
// 只做一种格式：**WPL110**（QGroundControl / Mission Planner 通用）。
// 不另造一套原生 JSON —— missionModel 的字段（seq/cmd/lat/lon/alt）WPL110
// 都能完整表达，多一套格式就多一份必须同步维护的债，而且会失去"导出的航线
// 能直接丢进 QGC 验证"这个最实际的好处。
//
// 与旧的 geometryfilehandler 的区别：那个存的是 point/line/circle/rectangle
// 这类标注几何，这份存的是有序任务航点。两者概念不同，不要混用。
class MissionFile : public QObject
{
    Q_OBJECT
    Q_PROPERTY(QString lastMessage READ lastMessage NOTIFY lastMessageChanged)
    Q_PROPERTY(bool    lastOk      READ lastOk      NOTIFY lastMessageChanged)

public:
    explicit MissionFile(QObject *parent = nullptr);

    // ---- 单机航线任务 ----
    // 所有读写都在同一个目录：missions/<name>.waypoints。
    // 单机地面站只服务一架飞机，不再按 sysid 分目录；旧版本按机分目录
    // （missions/<旧键>/）的文件在构造时迁移到根目录，见
    // migrateLegacyVehicleDirs()。
    //
    // name 不带扩展名也可；内部补 .waypoints
    // homeLat/homeLon 为 WPL110 的第 0 行（Home）。homeIsFallback 仅影响提示文案：
    // 无 Home 数据时调用方会用第一个航点顶替，这件事必须让操作员知道 ——
    // 导出的 Home 是猜的，之后拿去飞可能起点不对。
    Q_INVOKABLE bool saveWpl(const QString &name,
                             const QVariantList &waypoints,
                             double homeLat, double homeLon, bool homeIsFallback);

    // 返回 QVariantList，每项 {seq, cmd, lat, lon, alt}。seq 为文件原
    // 序号（1..N；0=Home 已剥离；坏行跳过后可能有空洞——上传侧按索引
    // 重编号，此 seq 供对账）。失败返回空列表，原因在 lastMessage。
    Q_INVOKABLE QVariantList loadWpl(const QString &name);

    Q_INVOKABLE QStringList listMissions() const;

    // 是否有未保存的草稿。
    // 单独提供而不是"直接 load 失败就算没有"：那样首次启动会把
    // "文件不存在"当成错误显示出来，操作员会以为出问题了。
    Q_INVOKABLE bool hasDraft() const;

    // 任务根目录（界面显示与文件管理共用）
    Q_INVOKABLE QString missionsRoot() const;

    QString lastMessage() const { return m_lastMessage; }
    bool    lastOk()      const { return m_lastOk; }

signals:
    void lastMessageChanged();

private:
    QString filePathFor(const QString &name) const;
    // 单机化迁移：把旧版本按机分的子目录里的航线移到 missions/ 根下。
    // 重名不覆盖（旧文件加 __<旧目录名> 后缀），迁移失败保留原文件。
    void migrateLegacyVehicleDirs();
    void setMessage(bool ok, const QString &msg);

    QString m_lastMessage;
    bool    m_lastOk = true;
};

#endif // MISSIONFILE_H
