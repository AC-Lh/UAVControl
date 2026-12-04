#ifndef MISSIONFILE_H
#define MISSIONFILE_H

#include <QObject>
#include <QVariantList>
#include <QVariantMap>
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

    // ---- 每机一个航线任务 ----
    // 所有读写都按 droneKey 分目录：missions/<droneKey>/<name>.waypoints
    // 用子目录而不是文件名前缀，是因为"当前机可选的任务列表"必须天然隔离 ——
    // 否则操作员会在列表里看到别的飞机的航线，可能误载入。
    // droneKey 由 QML 传入选中的 sysid；无飞机连接时用 unassigned（允许先规划后上传）。
    //
    // name 不带扩展名也可；内部补 .waypoints
    // homeLat/homeLon 为 WPL110 的第 0 行（Home）。homeIsFallback 仅影响提示文案：
    // 无 Home 数据时调用方会用第一个航点顶替，这件事必须让操作员知道 ——
    // 导出的 Home 是猜的，之后拿去飞可能起点不对。
    Q_INVOKABLE bool saveWpl(const QString &droneKey, const QString &name,
                             const QVariantList &waypoints,
                             double homeLat, double homeLon, bool homeIsFallback);

    // 返回 QVariantList，每项 {seq, cmd, lat, lon, alt}。seq 为文件原
    // 序号（1..N；0=Home 已剥离；坏行跳过后可能有空洞——上传侧按索引
    // 重编号，此 seq 供对账）。失败返回空列表，原因在 lastMessage。
    Q_INVOKABLE QVariantList loadWpl(const QString &droneKey, const QString &name);

    // ---- QGC .plan 互操作（P1 2026-11-04）----
    // QGroundControl 的计划文件（JSON，fileType "Plan"）。WPL110 是
    // 上传/机间交换的主格式；.plan 用于**与 QGC 双向对账**（QGC 里
    // 规划/检查后拷回来，或把本机航线丢进 QGC 看）。只承载任务项子集：
    // command 16/19/20/21/22、frame 3（相对高度），复杂任务项（survey
    // 等 ComplexItem）跳过并在提示里报数量——不静默丢数据。
    Q_INVOKABLE bool savePlan(const QString &droneKey, const QString &name,
                              const QVariantList &waypoints,
                              double homeLat, double homeLon, bool homeIsFallback);
    Q_INVOKABLE QVariantList loadPlan(const QString &droneKey, const QString &name);

    Q_INVOKABLE QStringList listMissions(const QString &droneKey) const;

    // 该飞机是否有未保存的草稿。
    // 单独提供而不是"直接 load 失败就算没有"：那样首次启动会把
    // "文件不存在"当成错误显示出来，操作员会以为出问题了。
    Q_INVOKABLE bool hasDraft(const QString &droneKey) const;

    // 草稿摘要（UX-ER-06 会话恢复卡）：{exists, waypoints, modifiedMs,
    // modifiedText}。只读文件元数据 + 行计数，不触发 loadWpl 的错误提示；
    // 文件不存在返回 exists=false（其余字段 0/空）。
    Q_INVOKABLE QVariantMap draftInfo(const QString &droneKey) const;

    // 删除草稿（草稿清空语义，2026-10-27 航线 bug 修复）：编辑器删光
    // 航点后草稿必须跟着清——否则 _draft 滞留旧内容，重开应用会恢复出
    // "已删除的航线"。幂等：本就无草稿返回 true。无独立"清空草稿"入口
    // 的后果是防抖保存对空模型无能为力（saveWpl 拒存空列表）。
    Q_INVOKABLE bool removeDraft(const QString &droneKey);

    // 根目录（仅用于日志/显示）
    Q_INVOKABLE QString missionsRoot() const;
    // 某架飞机的任务目录
    Q_INVOKABLE QString droneDir(const QString &droneKey) const;

    QString lastMessage() const { return m_lastMessage; }
    bool    lastOk()      const { return m_lastOk; }

signals:
    void lastMessageChanged();

private:
    QString filePathFor(const QString &droneKey, const QString &name) const;
    // 指定扩展名的路径（.waypoints / .plan）：name 已带同后缀时先剥掉，
    // 避免保存 "foo.plan" 变成 "foo_plan.plan"（sanitize 会把点替换成下划线）
    QString filePathWithExt(const QString &droneKey, const QString &name,
                            const QString &ext) const;
    void setMessage(bool ok, const QString &msg);

    QString m_lastMessage;
    bool    m_lastOk = true;
};

#endif // MISSIONFILE_H
