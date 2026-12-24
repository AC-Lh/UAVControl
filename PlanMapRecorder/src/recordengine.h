#pragma once

#include <QObject>
#include <QString>
#include <QVariantList>
#include <QVector>

#include "linkchannel.h"

class QTimer;

// 记录引擎（PlanMapRecorder 的门面）：持有配置表 + 每路的运行通道。
//
// 配置表就是草稿图里的那张表：项目 / 本地IP / 记录组播:端口 /
// 目的组播:端口 / 帧头，按 video / down / up 三类分组（分组只影响
// 默认名字与排序展示，运行时不区别对待——都是组播流）。
//
// 配置落盘在 %APPDATA%/PlanMap/PlanMapRecorder/config.json（QSettings
// 不适合存结构化表）；记录文件落在
// <文档>/PlanMapRecorder/records/<项目名>/<项目名>_yyyyMMdd_hhmmss_0001.bin。
class RecordEngine : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool recording READ recording NOTIFY stateChanged)
    Q_PROPERTY(QVariantList items READ items NOTIFY itemsChanged)
    Q_PROPERTY(QVariantList rows READ rows NOTIFY rowsChanged)
    Q_PROPERTY(QString recordsRoot READ recordsRoot NOTIFY pathsChanged)
    Q_PROPERTY(QString configPath READ configPath NOTIFY pathsChanged)
    Q_PROPERTY(QString summaryText READ summaryText NOTIFY rowsChanged)

public:
    explicit RecordEngine(QObject *parent = nullptr);
    ~RecordEngine() override;

    bool recording() const { return m_recording; }
    QVariantList items() const;
    QVariantList rows() const;
    QString recordsRoot() const { return m_recordsRoot; }
    QString configPath() const { return m_configPath; }
    QString summaryText() const;

    // ---- 配置编辑（QML 直接调）----
    Q_INVOKABLE void addItem(const QString &kind);
    Q_INVOKABLE void removeItem(int index);
    Q_INVOKABLE void setItemField(int index, const QString &field,
                                  const QVariant &value);
    Q_INVOKABLE void saveConfig();
    Q_INVOKABLE void reloadConfig();
    // 打开记录根目录（资源管理器）
    Q_INVOKABLE void openRecordsFolder() const;
    // 某项目的记录文件列表：[{name,sizeText,sizeBytes,modifiedText}]
    Q_INVOKABLE QVariantList listFiles(const QString &itemName) const;
    // 项目名列表（回放下拉用）
    Q_INVOKABLE QVariantList itemNames() const;

    // ---- 记录开关 ----
    Q_INVOKABLE bool startRecording();
    Q_INVOKABLE void stopRecording();

signals:
    void stateChanged();
    void itemsChanged();
    void rowsChanged();
    void pathsChanged();
    // 界面提示（成功/失败/错误原因）
    void message(const QString &text);

private:
    struct Item {
        QString name;
        QString kind;      // video / down / up
        QString localIp;
        QString recGroup;
        int recPort = 0;
        QString dstGroup;
        int dstPort = 0;
        QString header;
    };

    void loadConfigFromDisk();
    void pushDefaults();
    QVariantMap itemToMap(const Item &item) const;
    QString kindLabel(const QString &kind) const;
    QString nextName(const QString &kind) const;

    QVector<Item> m_items;
    QVector<LinkChannel *> m_channels;   // 与 m_items 同索引（记录态）
    QTimer *m_rowsTimer = nullptr;
    bool m_recording = false;
    QString m_recordsRoot;
    QString m_configPath;
};
