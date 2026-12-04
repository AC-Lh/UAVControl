#pragma once

#include <QObject>
#include <QTemporaryDir>

class TestChartExporter : public QObject
{
    Q_OBJECT
private slots:
    // 配置 profile 往返：export → read 内容一致 → delete → read 为空
    void profileRoundtrip();
    // 名字白名单：路径分隔符/点号剥除，绝无目录逃逸
    void profileNameSanitized();
    // listProfiles 列出已保存配置且按修改时间倒序
    void listProfilesFindsExported();
    // 非法名字（剥空）拒绝且不落盘
    void rejectsEmptyAfterSanitize();
    // readProfile 大小上限：>1MB 的配置拒绝（排查轮 D2）
    void readProfileRejectsOversizedFile();
    // CSV 公式注入守卫：= + - @ 开头的非数字字段前置单引号（排查轮 D8）
    void csvFormulaInjectionGuarded();
    // 路径单点（2026-12-03 R14）：目录名是现场数据位置，必须逐字稳定
    void appPathsAreStable();

public slots:
    // 每用例独立子目录（init 建立 + 设环境变量），互不污染
    void init();
    void cleanup();

private:
    QTemporaryDir m_dir;
    int m_run = 0;
};
