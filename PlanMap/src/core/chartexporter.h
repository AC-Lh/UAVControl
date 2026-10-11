#pragma once

#include <QObject>
#include <QString>
#include <QStringList>
#include <QVariantList>
#include <QVariantMap>

// 遥测曲线 CSV 导出（M4）：QML 无法直接写文件，落盘由本类收口。
// 数据结构由 QML 组装（列名 + 二维行数组），与图表缓冲同构——
// 这样导出内容永远跟屏幕上画的曲线一致，不会出现两套字段定义分叉。
class ChartExporter : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool lastOk READ lastOk NOTIFY lastMessageChanged)
    Q_PROPERTY(QString lastMessage READ lastMessage NOTIFY lastMessageChanged)

public:
    explicit ChartExporter(QObject *parent = nullptr);

    // 导出默认目录（文档/PlanMap），QML 拼文件名用。
    // 放文档目录而不是 exe 目录：程序可能装在 Program Files（无写权限）。
    // 环境变量 PLANMAP_EXPORT_DIR 可整体覆盖（单测隔离用，正式流程不设）。
    Q_INVOKABLE QString defaultDir() const;

    // 导出 CSV。header 为列名；rows 为等宽行（QVariantList of QVariantList），
    // 无效样本以空字段落盘（对应图表断线语义，不写成 0）。
    Q_INVOKABLE bool exportCsv(const QString &path,
                               const QStringList &header,
                               const QVariantList &rows);

    // ---- 曲线/看板配置 profile（JSON 落盘，支持保存与分享）----
    // 目录 = defaultDir()；文件名 = sanitizeProfileName(name) + ".json"。
    // 名字白名单化防路径拼接逃逸（"../../x" 只会落到目录内的 x.json）。
    // 分享 = 把该 json 文件发给对方，对方在"载配置"弹窗导入。
    Q_INVOKABLE bool exportProfile(const QString &name,
                                   const QVariantMap &profile);
    Q_INVOKABLE QVariantMap readProfile(const QString &name);
    Q_INVOKABLE QVariantList listProfiles() const;   // [{name, modified}] 时间倒序
    Q_INVOKABLE bool deleteProfile(const QString &name);

    // 名字白名单：仅保留字母/数字/下划线/连字符/中日韩等字母字符，
    // 其余（含路径分隔符与 .. 的点）剥除；剥空返回空串（调用方拒绝）。
    static QString sanitizeProfileName(const QString &name);

    bool lastOk() const { return m_lastOk; }
    QString lastMessage() const { return m_lastMessage; }

signals:
    void lastMessageChanged();

private:
    QString profilePath(const QString &name) const;

    bool m_lastOk = false;
    QString m_lastMessage = QStringLiteral("");
};
