#include "bench.h"

#include "io.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QRegularExpression>
#include <QTextStream>
#include <QThread>

#include <cmath>
#include <unistd.h>

namespace {

QStringList shellPids()
{
    QStringList pids;
    const QStringList entries = QDir(QStringLiteral("/proc"))
        .entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name);
    for (const QString &entry : entries) {
        bool number = !entry.isEmpty();
        for (const QChar ch : entry)
            if (!ch.isDigit())
                number = false;
        if (!number)
            continue;
        QFile file(QStringLiteral("/proc/") + entry + QStringLiteral("/cmdline"));
        if (!file.open(QIODevice::ReadOnly))
            continue;
        const QList<QByteArray> args = file.readAll().split('\0');
        if (args.contains("qs") && args.contains("Lerp"))
            pids << (QStringLiteral("/proc/") + entry);
    }
    return pids;
}

qint64 readInt(const QString &path, const QString &key)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return 0;
    const QList<QByteArray> lines = file.readAll().split('\n');
    for (const QByteArray &raw : lines) {
        const QString line = QString::fromUtf8(raw);
        if (line.startsWith(key)) {
            bool ok = false;
            const qint64 value = line.split(QRegularExpression(QStringLiteral("\\s+")),
                                            Qt::SkipEmptyParts)
                                     .value(1)
                                     .toLongLong(&ok);
            return ok ? value : 0;
        }
    }
    return 0;
}

qint64 pss(const QStringList &pids)
{
    qint64 total = 0;
    for (const QString &proc : pids)
        total += readInt(proc + QStringLiteral("/smaps_rollup"), QStringLiteral("Pss:"));
    return qint64(std::nearbyint(double(total) / 1024.0));
}

qint64 cpuTicks(const QStringList &pids)
{
    qint64 total = 0;
    for (const QString &proc : pids) {
        QFile file(proc + QStringLiteral("/stat"));
        if (!file.open(QIODevice::ReadOnly))
            continue;
        const QList<QByteArray> fields = file.readAll().split(' ');
        bool ok1 = false;
        bool ok2 = false;
        const qint64 utime = fields.value(13).toLongLong(&ok1);
        const qint64 stime = fields.value(14).toLongLong(&ok2);
        if (ok1 && ok2)
            total += utime + stime;
    }
    return total;
}

QPair<int, int> fdCounts(const QStringList &pids)
{
    int dmabuf = 0;
    int inotify = 0;
    for (const QString &proc : pids) {
        const QStringList fds = QDir(proc + QStringLiteral("/fd"))
            .entryList(QDir::AllEntries | QDir::NoDotAndDotDot);
        for (const QString &fd : fds) {
            const QString target = QFile::symLinkTarget(proc + QStringLiteral("/fd/") + fd);
            if (target.contains(QStringLiteral("dmabuf")))
                ++dmabuf;
            if (target.contains(QStringLiteral("inotify")))
                ++inotify;
        }
    }
    return {dmabuf, inotify};
}

qint64 wakeups(const QStringList &pids)
{
    qint64 total = 0;
    for (const QString &proc : pids)
        total += readInt(proc + QStringLiteral("/status"),
                         QStringLiteral("voluntary_ctxt_switches:"));
    return total;
}

QByteArray hyprctlJson(const QString &what)
{
    QProcess process;
    process.start(QStringLiteral("hyprctl"), {what, QStringLiteral("-j")});
    process.waitForFinished(-1);
    if (process.exitCode() != 0)
        return {};
    return process.readAllStandardOutput();
}

int layerSurfaces()
{
    const QJsonDocument document = QJsonDocument::fromJson(hyprctlJson(QStringLiteral("layers")));
    if (!document.isObject())
        return -1;
    int total = 0;
    const QJsonObject monitors = document.object();
    for (auto monitor = monitors.begin(); monitor != monitors.end(); ++monitor) {
        const QJsonObject levels = monitor.value().toObject().value(QStringLiteral("levels"))
                                       .toObject();
        for (auto level = levels.begin(); level != levels.end(); ++level)
            total += level.value().toArray().size();
    }
    return total;
}

int windows()
{
    const QJsonDocument document = QJsonDocument::fromJson(hyprctlJson(QStringLiteral("clients")));
    return document.isArray() ? document.array().size() : -1;
}

} // namespace

int benchMain(const QStringList &arguments)
{
    if (!arguments.isEmpty()) {
        err() << "usage: lerp-dev bench\n";
        return 2;
    }
    const QStringList pids = shellPids();
    const qint64 t0 = cpuTicks(pids);
    const qint64 w0 = wakeups(pids);
    QThread::sleep(5);
    const qint64 t1 = cpuTicks(pids);
    const qint64 w1 = wakeups(pids);
    const QPair<int, int> fds = fdCounts(pids);
    const long ticks = sysconf(_SC_CLK_TCK);
    const double cpu = ticks > 0 ? double(t1 - t0) / double(ticks) / 5.0 * 100.0 : 0.0;
    const QJsonObject result{
        {QStringLiteral("pss_mb"), pss(pids)},
        {QStringLiteral("cpu_pct"), std::nearbyint(cpu * 100.0) / 100.0},
        {QStringLiteral("dmabuf_fds"), fds.first},
        {QStringLiteral("capture_contexts"), fds.first},
        {QStringLiteral("inotify_fds"), fds.second},
        {QStringLiteral("wakeups_per_s"), std::nearbyint(double(w1 - w0) / 5.0 * 10.0) / 10.0},
        {QStringLiteral("layer_surfaces"), layerSurfaces()},
        {QStringLiteral("qs_procs"), pids.size()},
        {QStringLiteral("windows"), windows()},
    };
    out() << QString::fromUtf8(QJsonDocument(result).toJson(QJsonDocument::Compact))
          << '\n';
    return 0;
}
