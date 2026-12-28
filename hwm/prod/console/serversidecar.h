#pragma once

// 合并部署（sidecar）：console.exe 同目录存在 hwm-server.exe 时，
// 管理端启动时自动拉起内嵌服务端，退出时一并回收。默认零配置：
//   - 管理口固定 127.0.0.1:18444（回环明文免登录，console 默认 HWM_API_BASE 直连）；
//   - Agent 口：certs\server.crt + server.key 存在时绑 0.0.0.0:18443（TLS），
//     缺证书则退回 127.0.0.1:18443（仅本机可用，保证双击必然能起）；
//   - 数据与日志默认落在 exe 同目录 data\，不可写时退回 %APPDATA%\HWM；
//   - data\server.env 首次运行自动生成审计链 HMAC 密钥与共享管理令牌
//     （只补齐缺失键，不重写已有值；变更会破坏审计链与已发令牌）。
//     管理口在生产模式（Agent 口绑非回环）下要求 Bearer 会话或共享令牌，
//     console 进程注入 HWM_API_TOKEN 后由既有请求头逻辑自动携带。
// 可选环境变量：HWM_EMBEDDED_SERVER=0 关闭内嵌；HWM_EMBEDDED_AGENT_PORT /
// HWM_EMBEDDED_MGMT_PORT 覆盖端口；HWM_EMBEDDED_DATA_DIR 覆盖数据目录。

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QMap>
#include <QObject>
#include <QProcess>
#include <QRandomGenerator>
#include <QStandardPaths>
#include <QString>
#include <QStringList>
#include <QTemporaryFile>
#include <QTimer>
#include <QtGlobal>

class EmbeddedServer : public QObject {
public:
    explicit EmbeddedServer(QObject *parent = nullptr)
        : QObject(parent)
    {
        const QString appDir = QCoreApplication::applicationDirPath();
        serverPath_ = QDir(appDir).filePath(QStringLiteral("hwm-server.exe"));
        if (qEnvironmentVariable("HWM_EMBEDDED_SERVER") == QStringLiteral("0") ||
            !QFileInfo::exists(serverPath_)) {
            enabled_ = false;
        }
    }

    bool enabled() const { return enabled_; }

    void start()
    {
        if (!enabled_ || proc_ != nullptr)
            return;
        dataDir_ = resolveDataDir();
        const QString mgmtToken = ensureEnvFile();
        if (!mgmtToken.isEmpty())
            qputenv("HWM_API_TOKEN", mgmtToken.toUtf8());

        const QString certDir = QDir(QCoreApplication::applicationDirPath()).filePath(QStringLiteral("certs"));
        const QString certFile = QDir(certDir).filePath(QStringLiteral("server.crt"));
        const QString keyFile = QDir(certDir).filePath(QStringLiteral("server.key"));
        tls_ = QFileInfo::exists(certFile) && QFileInfo::exists(keyFile);
        const QString agentHost = tls_ ? QStringLiteral("0.0.0.0") : QStringLiteral("127.0.0.1");

        QStringList args;
        args << QStringLiteral("--host") << agentHost
             << QStringLiteral("--port") << QString::number(envPort("HWM_EMBEDDED_AGENT_PORT", 18443))
             << QStringLiteral("--mgmt-host") << QStringLiteral("127.0.0.1")
             << QStringLiteral("--mgmt-port") << QString::number(envPort("HWM_EMBEDDED_MGMT_PORT", 18444))
             << QStringLiteral("--dsn") << QDir(dataDir_).filePath(QStringLiteral("hwm.db"))
             << QStringLiteral("--log-file") << QDir(QDir(dataDir_).filePath(QStringLiteral("logs"))).filePath(QStringLiteral("hwm-server.log"))
             << QStringLiteral("--env-file") << QDir(dataDir_).filePath(QStringLiteral("server.env"));
        if (tls_) {
            args << QStringLiteral("--tls-cert") << certFile
                 << QStringLiteral("--tls-key") << keyFile;
        }

        proc_ = new QProcess(this);
        QObject::connect(proc_, &QProcess::errorOccurred, this, [this](QProcess::ProcessError err) {
            qWarning("[console] 内嵌服务端进程错误: %d", static_cast<int>(err));
        });
        QObject::connect(proc_, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
                         this, [this](int code, QProcess::ExitStatus status) {
            onFinished(code, status);
        });
        startedMs_ = QDateTime::currentMSecsSinceEpoch();
        proc_->start(serverPath_, args);
        qInfo("[console] 内嵌服务端已拉起: %s (%s:%d, tls=%d, data=%s)",
              qUtf8Printable(serverPath_), qUtf8Printable(agentHost),
              envPort("HWM_EMBEDDED_AGENT_PORT", 18443), static_cast<int>(tls_),
              qUtf8Printable(dataDir_));
    }

    void stop()
    {
        stopping_ = true;
        if (proc_ == nullptr)
            return;
        if (proc_->state() != QProcess::NotRunning) {
            // terminate() 对无窗口的 Go 服务端无效（WM_CLOSE 无人接收），
            // 超时后必须 kill() 并等待真正退出，避免 QProcess 析构时子进程仍在跑。
            proc_->terminate();
            if (!proc_->waitForFinished(2000)) {
                proc_->kill();
                proc_->waitForFinished(3000);
            }
        }
    }

private:
    static int envPort(const char *name, int def)
    {
        bool ok = false;
        const int v = qEnvironmentVariableIntValue(name, &ok);
        return (ok && v > 0 && v < 65536) ? v : def;
    }

    QString resolveDataDir() const
    {
        const QString overrideDir = qEnvironmentVariable("HWM_EMBEDDED_DATA_DIR");
        if (!overrideDir.trimmed().isEmpty()) {
            QDir().mkpath(overrideDir);
            return overrideDir;
        }
        const QString beside = QDir(QCoreApplication::applicationDirPath()).filePath(QStringLiteral("data"));
        QDir().mkpath(beside);
        QTemporaryFile probe(beside + QStringLiteral("/.probe"));
        if (probe.open())
            return beside;
        const QString fallback = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        QDir().mkpath(fallback);
        return fallback;
    }

    static QString randomHex(int bytes)
    {
        QString hex;
        QRandomGenerator *gen = QRandomGenerator::system();
        for (int i = 0; i < bytes; ++i)
            hex += QString::number(gen->generate() & 0xFF, 16).rightJustified(2, QLatin1Char('0'));
        return hex;
    }

    // 确保data\server.env存在且包含必需键；返回 HWM_MGMT_TOKEN（供console自身注入）。
    // 只追加缺失键，绝不重写已有值——HMAC 密钥变更会破坏审计链，令牌变更会让
    // 已分发出去的凭据失效。
    QString ensureEnvFile() const
    {
        const QString envFile = QDir(dataDir_).filePath(QStringLiteral("server.env"));
        QMap<QString, QString> existing;
        QFile rf(envFile);
        if (rf.open(QIODevice::ReadOnly | QIODevice::Text)) {
            const QStringList lines = QString::fromUtf8(rf.readAll()).split(QLatin1Char('\n'));
            for (const QString &line : lines) {
                const int eq = line.indexOf(QLatin1Char('='));
                if (eq > 0 && !line.startsWith(QLatin1Char('#')))
                    existing.insert(line.left(eq).trimmed(), line.mid(eq + 1).trimmed());
            }
        }
        QString mgmtToken = existing.value(QStringLiteral("HWM_MGMT_TOKEN"));
        QStringList additions;
        if (!existing.contains(QStringLiteral("HWM_AUDIT_HMAC_KEY"))) {
            additions << QStringLiteral("HWM_AUDIT_HMAC_KEY=") + randomHex(32);
        }
        if (mgmtToken.isEmpty()) {
            mgmtToken = randomHex(32);
            additions << QStringLiteral("HWM_MGMT_TOKEN=") + mgmtToken;
        }
        if (!additions.isEmpty()) {
            QFile f(envFile);
            if (f.open(QIODevice::Append | QIODevice::Text)) {
                if (existing.isEmpty())
                    f.write("# 由 hwm-console 首次运行自动生成（勿删除或手工变更键值）\n");
                for (const QString &kv : additions)
                    f.write(kv.toUtf8() + "\n");
            }
        }
        return mgmtToken;
    }

    void onFinished(int code, QProcess::ExitStatus status)
    {
        if (stopping_)
            return;
        const bool quickExit = QDateTime::currentMSecsSinceEpoch() - startedMs_ < 2000;
        if (quickExit && status == QProcess::NormalExit) {
            // 典型原因：18443/18444 已被占用——假定已有服务端实例在运行，管理端直接复用。
            qWarning("[console] 内嵌服务端启动即退出（exit=%d）：多半是端口已被占用，"
                     "若管理端仍能加载数据则说明已有服务端在运行", code);
            return;
        }
        if (restarts_ >= 3) {
            qWarning("[console] 内嵌服务端反复崩溃，放弃自动重启（exit=%d）", code);
            return;
        }
        ++restarts_;
        qWarning("[console] 内嵌服务端异常退出（exit=%d, status=%d），5 秒后重启（第 %d 次）",
                 code, static_cast<int>(status), restarts_);
        QTimer::singleShot(5000, this, [this]() {
            if (!stopping_ && proc_ != nullptr && proc_->state() == QProcess::NotRunning)
                proc_->start(serverPath_, proc_->arguments());
        });
    }

    bool enabled_ = true;
    bool stopping_ = false;
    bool tls_ = false;
    int restarts_ = 0;
    qint64 startedMs_ = 0;
    QString serverPath_;
    QString dataDir_;
    QProcess *proc_ = nullptr;
};
