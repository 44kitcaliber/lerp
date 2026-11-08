#include "checks.h"
#include "io.h"
#include "jsonutil.h"
#include "manifest.h"
#include "util.h"

#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTextStream>

#include <algorithm>

namespace {

QString readText(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return QString();
    return QString::fromUtf8(file.readAll());
}

QString relative(const QString &root, const QString &path)
{
    return QDir(root).relativeFilePath(path);
}

QStringList argumentsAfter(const QStringList &arguments, const QString &option)
{
    const int at = arguments.indexOf(option);
    if (at >= 0 && at + 1 < arguments.size())
        return {arguments.at(at + 1)};
    return {};
}

} // namespace

int luaCheckMain(const QStringList &arguments)
{
    Q_UNUSED(arguments);
    const QString root = Manifest::rootFromExecutable();
    const QDir config(root + QStringLiteral("/config/hypr"));
    QStringList files;
    QDirIterator it(config.absolutePath(), {QStringLiteral("*.lua")}, QDir::Files | QDir::Hidden,
                    QDirIterator::Subdirectories);
    while (it.hasNext())
        files << it.next();
    std::sort(files.begin(), files.end());
    if (files.isEmpty()) {
        err() << "lua-check: no Hyprland Lua files\n";
        return 1;
    }

    QString program;
    QStringList prefix;
    for (const QString &name : {QStringLiteral("luac"), QStringLiteral("luac5.4"),
                                QStringLiteral("luac5.3"), QStringLiteral("luac5.2"),
                                QStringLiteral("luac5.1")}) {
        const QString path = QStandardPaths::findExecutable(name);
        if (!path.isEmpty()) {
            program = path;
            prefix = {QStringLiteral("-p")};
            break;
        }
    }
    if (program.isEmpty()) {
        for (const QString &name : {QStringLiteral("lua"), QStringLiteral("lua5.4"),
                                    QStringLiteral("lua5.3"), QStringLiteral("lua5.2"),
                                    QStringLiteral("lua5.1"), QStringLiteral("luajit")}) {
            const QString path = QStandardPaths::findExecutable(name);
            if (!path.isEmpty()) {
                program = path;
                prefix = {QStringLiteral("-e"),
                          QStringLiteral("local f,e=loadfile(arg[1]); if not f then "
                                         "io.stderr:write(e..'\\n'); os.exit(1) end")};
                break;
            }
        }
    }
    if (program.isEmpty()) {
        err() << "lua-check: no Lua interpreter (install lua5.4 or luajit)\n";
        return 2;
    }

    int failed = 0;
    for (const QString &path : files) {
        QProcess process;
        process.start(program, prefix + QStringList{path});
        process.waitForFinished(-1);
        if (process.exitCode() != 0) {
            ++failed;
            QString message = QString::fromUtf8(process.readAllStandardError()).trimmed();
            if (message.isEmpty())
                message = QString::fromUtf8(process.readAllStandardOutput()).trimmed();
            err() << relative(root, path) << ": " << message << '\n';
        }
    }
    if (failed) {
        err() << "lua-check: " << failed << " file(s) failed\n";
        return 1;
    }
    out() << "lua-check: ok (" << files.size() << " files)\n";
    return 0;
}

namespace {

int blockEnd(const QString &masked, int start)
{
    int depth = 0;
    for (int i = start; i < masked.size(); ++i) {
        if (masked.at(i) == QLatin1Char('{'))
            ++depth;
        else if (masked.at(i) == QLatin1Char('}')) {
            --depth;
            if (depth == 0)
                return i;
        }
    }
    return masked.size() - 1;
}

// Arithmetic evaluator: numeric literals, parentheses, unary +/-, and + - * / // %.
class NumberParser
{
public:
    explicit NumberParser(const QString &text)
        : m_text(text)
    {
    }

    bool parse(double *value)
    {
        m_pos = 0;
        const bool ok = expression(value);
        skipSpace();
        return ok && m_pos == m_text.size();
    }

private:
    void skipSpace()
    {
        while (m_pos < m_text.size() && m_text.at(m_pos).isSpace())
            ++m_pos;
    }

    bool expression(double *value)
    {
        if (!term(value))
            return false;
        for (;;) {
            skipSpace();
            if (m_pos >= m_text.size())
                return true;
            const QChar op = m_text.at(m_pos);
            if (op != QLatin1Char('+') && op != QLatin1Char('-'))
                return true;
            ++m_pos;
            double right = 0;
            if (!term(&right))
                return false;
            *value = op == QLatin1Char('+') ? *value + right : *value - right;
        }
    }

    bool term(double *value)
    {
        if (!factor(value))
            return false;
        for (;;) {
            skipSpace();
            if (m_pos >= m_text.size())
                return true;
            const QChar op = m_text.at(m_pos);
            if (op == QLatin1Char('*') || op == QLatin1Char('/')) {
                bool floor = false;
                ++m_pos;
                if (op == QLatin1Char('/') && m_pos < m_text.size()
                    && m_text.at(m_pos) == QLatin1Char('/')) {
                    floor = true;
                    ++m_pos;
                }
                double right = 0;
                if (!factor(&right))
                    return false;
                if (op == QLatin1Char('*')) {
                    *value = *value * right;
                } else {
                    if (right == 0)
                        return false;
                    *value = floor ? qFloor(*value / right) : *value / right;
                }
                continue;
            }
            if (op == QLatin1Char('%')) {
                ++m_pos;
                double right = 0;
                if (!factor(&right) || right == 0)
                    return false;
                *value = std::fmod(*value, right);
                continue;
            }
            return true;
        }
    }

    bool factor(double *value)
    {
        skipSpace();
        if (m_pos >= m_text.size())
            return false;
        if (m_text.at(m_pos) == QLatin1Char('+') || m_text.at(m_pos) == QLatin1Char('-')) {
            const bool negative = m_text.at(m_pos) == QLatin1Char('-');
            ++m_pos;
            if (!factor(value))
                return false;
            if (negative)
                *value = -*value;
            return true;
        }
        if (m_text.at(m_pos) == QLatin1Char('(')) {
            ++m_pos;
            if (!expression(value))
                return false;
            skipSpace();
            if (m_pos >= m_text.size() || m_text.at(m_pos) != QLatin1Char(')'))
                return false;
            ++m_pos;
            return true;
        }
        const int start = m_pos;
        while (m_pos < m_text.size()
               && (m_text.at(m_pos).isDigit() || m_text.at(m_pos) == QLatin1Char('.')))
            ++m_pos;
        bool ok = false;
        const double number = m_text.mid(start, m_pos - start).toDouble(&ok);
        if (ok)
            *value = number;
        return ok;
    }

    QString m_text;
    int m_pos = 0;
};

struct TimerScan {
    QStringList problems;
    QStringList notes;
};

TimerScan scanTimerFile(const QString &path, const QString &root)
{
    TimerScan result;
    const QString text = readText(path);
    const QString masked = maskQml(text);
    static const QRegularExpression timer(QStringLiteral("\\bTimer\\s*\\{"));
    static const QRegularExpression intervalRe(QStringLiteral("\\binterval\\s*:\\s*([^;\\n]+)"));
    static const QRegularExpression repeatRe(QStringLiteral("\\brepeat\\s*:\\s*true\\b"));
    static const QRegularExpression runningRe(QStringLiteral("\\brunning\\s*:\\s*([^;\\n]+)"));
    auto it = timer.globalMatch(masked);
    while (it.hasNext()) {
        const QRegularExpressionMatch match = it.next();
        const int start = match.capturedEnd() - 1;
        const int end = blockEnd(masked, start);
        const QString block = text.mid(start, end - start + 1);
        const QRegularExpressionMatch interval = intervalRe.match(block);
        if (!interval.hasMatch())
            continue;
        const QString raw = interval.captured(1).trimmed();
        double value = 0;
        NumberParser parser(raw);
        if (!parser.parse(&value) || value > 200)
            continue;
        const bool repeating = repeatRe.match(block).hasMatch();
        const QRegularExpressionMatch running = runningRe.match(block);
        const int line = text.left(match.capturedStart()).count(QLatin1Char('\n')) + 1;
        const QString label = relative(root, path);
        if (repeating && !running.hasMatch()) {
            result.problems << QStringLiteral("%1:%2: repeating interval %3 ms without running:")
                                   .arg(label).arg(line).arg(raw);
        } else if (repeating && running.hasMatch()
                   && running.captured(1).trimmed() == QLatin1String("true")) {
            result.notes << QStringLiteral("%1:%2: repeating interval %3 ms is always running: true")
                                .arg(label).arg(line).arg(raw);
        }
    }
    return result;
}

} // namespace

int timerCheckMain(const QStringList &arguments)
{
    QString root = Manifest::rootFromExecutable();
    QString path = QStringLiteral("config/quickshell");
    const QStringList rootArg = argumentsAfter(arguments, QStringLiteral("--root"));
    if (!rootArg.isEmpty())
        root = QDir::current().absoluteFilePath(rootArg.first());
    const QStringList pathArg = argumentsAfter(arguments, QStringLiteral("--path"));
    if (!pathArg.isEmpty())
        path = pathArg.first();
    root = QDir(root).absolutePath();
    QString target = QDir(root).absoluteFilePath(path);
    QList<QPair<QString, QString>> targets;
    if (QFileInfo::exists(target)) {
        targets.append({root, target});
    } else if (rootArg.isEmpty() && pathArg.isEmpty()) {
        const QString classicRoot = Manifest::repoRoot(QStringLiteral("mac"), root);
        const QString classicTarget = QDir(classicRoot).absoluteFilePath(path);
        if (QFileInfo::exists(classicTarget))
            targets.append({classicRoot, classicTarget});
        const QString coreRoot = Manifest::repoRoot(QStringLiteral("core"), root);
        const QString coreTarget = QDir(coreRoot).absoluteFilePath(QStringLiteral("qml/LerpCore"));
        if (QFileInfo::exists(coreTarget))
            targets.append({coreRoot, coreTarget});
        if (targets.isEmpty()) {
            out() << "SKIP: timer-check: mac and core not present "
                     "(set LERP_MAC_DIR / LERP_CORE_DIR)\n";
            return 0;
        }
    } else {
        err() << "timer-check: path does not exist: " << target << '\n';
        return 2;
    }

    QStringList problems;
    QStringList warnings;
    int files = 0;
    for (const auto &entry : targets) {
        QDirIterator it(entry.second, {QStringLiteral("*.qml")}, QDir::Files | QDir::Hidden,
                        QDirIterator::Subdirectories);
        QStringList paths;
        while (it.hasNext())
            paths << it.next();
        std::sort(paths.begin(), paths.end());
        for (const QString &file : paths) {
            ++files;
            const TimerScan scan = scanTimerFile(file, entry.first);
            problems += scan.problems;
            warnings += scan.notes;
        }
    }
    if (!warnings.isEmpty()) {
        err() << "always-on fast timer(s) (review):\n";
        for (const QString &warning : warnings)
            err() << "  " << warning << '\n';
    }
    if (!problems.isEmpty()) {
        err() << "ungated fast timer(s):\n";
        for (const QString &problem : problems)
            err() << "  " << problem << '\n';
        err() << "FAILED: " << problems.size() << " timer(s)\n";
        return 1;
    }
    out() << "timer-check: ok (" << files << " QML files)\n";
    return 0;
}

int namingCheckMain(const QStringList &arguments)
{
    QString root = Manifest::rootFromExecutable();
    const QStringList rootArg = argumentsAfter(arguments, QStringLiteral("--root"));
    if (!rootArg.isEmpty())
        root = QDir::current().absoluteFilePath(rootArg.first());
    root = QDir(root).absolutePath();

    QStringList tracked;
    QProcess git;
    git.setWorkingDirectory(root);
    git.start(QStringLiteral("git"), {QStringLiteral("ls-files"), QStringLiteral("-z")});
    git.waitForFinished(-1);
    if (git.exitCode() == 0) {
        const QByteArray listing = git.readAllStandardOutput();
        for (const QByteArray &item : listing.split('\0'))
            if (!item.isEmpty())
                tracked << QString::fromUtf8(item);
    } else {
        const QStringList skipDirs = {
            QStringLiteral(".git"), QStringLiteral("build"), QStringLiteral("node_modules"),
            QStringLiteral("__pycache__"), QStringLiteral("dist"),
        };
        QDirIterator it(root, QDir::Files | QDir::Hidden, QDirIterator::Subdirectories);
        while (it.hasNext()) {
            const QString rel = relative(root, it.next());
            bool skip = false;
            for (const QString &part : rel.split(QLatin1Char('/')))
                if (skipDirs.contains(part))
                    skip = true;
            if (!skip)
                tracked << rel;
        }
        std::sort(tracked.begin(), tracked.end());
    }

    static const QRegularExpression retired(QStringLiteral(
        R"(\b(?:MacBar|MacDock|MacWidgets|MacUI|MacSettings|MacLock|MACSHELL_|macshell-[a-z0-9-]+)|quickshell/MacShell\b)"));
    static const QRegularExpression history(QStringLiteral(
        R"(^(CHANGELOG\.md|LICENSES/|THIRD_PARTY_NOTICES\.md|docs/adr/|tools/lerp-dev/))"));

    int bad = 0;
    for (const QString &rel : tracked) {
        if (history.match(rel).hasMatch())
            continue;
        if (retired.match(rel).hasMatch()) {
            out() << rel << ": path uses a retired name\n";
            ++bad;
        }
        const QFileInfo info(QDir(root).filePath(rel));
        if (!info.isFile() || info.isSymLink())
            continue;
        const QString text = readText(info.absoluteFilePath());
        if (text.isNull())
            continue;
        const QStringList lines = text.split(QLatin1Char('\n'));
        for (int i = 0; i < lines.size(); ++i) {
            const QString &line = lines.at(i);
            if (line.contains(QLatin1String("legacy-name")))
                continue;
            const QRegularExpressionMatch match = retired.match(line);
            if (match.hasMatch()) {
                out() << rel << ':' << (i + 1) << ": `" << match.captured(0)
                      << "` is a retired internal name\n";
                ++bad;
            }
        }
    }
    if (bad) {
        err() << "naming-check: " << bad << " use(s) of retired names\n";
        return 1;
    }
    out() << "naming-check: ok\n";
    return 0;
}

int licenseCheckMain(const QStringList &arguments)
{
    QString root = Manifest::rootFromExecutable();
    const QStringList rootArg = argumentsAfter(arguments, QStringLiteral("--root"));
    if (!rootArg.isEmpty())
        root = QDir::current().absoluteFilePath(rootArg.first());
    root = QDir(root).absolutePath();
    const bool isSessionRepo = QFileInfo::exists(QDir(root).filePath(QStringLiteral("manifest.toml")));

    struct Required {
        QString label;
        QString base;
        QString path;
    };
    QList<Required> required = {
        {QStringLiteral("root LICENSE"), root, QStringLiteral("LICENSE")},
        {QStringLiteral("third-party notices"), root, QStringLiteral("THIRD_PARTY_NOTICES.md")},
    };
    if (isSessionRepo) {
        required.append({
            {QStringLiteral("Hyprland BSD"), root, QStringLiteral("LICENSES/BSD-3-Hyprland.txt")},
        });
    }

    QString shellBase;
    QString shellDirName = QStringLiteral("Mac");
    if (QFileInfo(QDir(root).filePath(QStringLiteral("config/quickshell/Mac"))).isDir()) {
        shellBase = root;
    } else if (isSessionRepo) {
        const QString classicSibling = Manifest::repoRoot(QStringLiteral("mac"), root);
        if (QFileInfo(classicSibling + QStringLiteral("/config/quickshell/Mac")).isDir())
            shellBase = classicSibling;
        else
            out() << "license check: note: mac not present, skipping shell license/source scan\n";
    }
    if (!shellBase.isEmpty()) {
        required.append({
            {QStringLiteral("shell MIT notice"), shellBase,
             QStringLiteral("config/quickshell/") + shellDirName + QStringLiteral("/LICENSE")},
            {QStringLiteral("lock MIT notice"), shellBase, QStringLiteral("config/quickshell/LerpLock/LICENSE")},
            {QStringLiteral("MacShell MIT text (mac)"), shellBase, QStringLiteral("LICENSES/MIT-MacShell.txt")},
            {QStringLiteral("Open Runde OFL (mac)"), shellBase, QStringLiteral("LICENSES/OFL-1.1.txt")},
            {QStringLiteral("Hugeicons MIT (mac)"), shellBase, QStringLiteral("LICENSES/MIT-Hugeicons.txt")},
        });
    }

    QString coreBase;
    if (isSessionRepo) {
        const QString sibling = Manifest::repoRoot(QStringLiteral("core"), root);
        if (QFileInfo(sibling).isDir()) {
            coreBase = sibling;
            required.append({
                {QStringLiteral("core LICENSE"), coreBase, QStringLiteral("LICENSE")},
                {QStringLiteral("gemoji MIT (core)"), coreBase, QStringLiteral("LICENSES/MIT-gemoji.txt")},
                {QStringLiteral("MacShell MIT text (core)"), coreBase, QStringLiteral("LICENSES/MIT-MacShell.txt")},
            });
        } else {
            out() << "license check: note: core not present, skipping core license/source scan\n";
        }
    }

    QString pluginBase;
    if (isSessionRepo) {
        const QString sibling = Manifest::repoRoot(QStringLiteral("hyprdecor"), root);
        if (QFileInfo(sibling).isDir()) {
            pluginBase = sibling;
            required.append({
                {QStringLiteral("window plugin LICENSE"), pluginBase, QStringLiteral("LICENSE")},
                {QStringLiteral("Hugeicons MIT (hyprdecor)"), pluginBase, QStringLiteral("LICENSES/MIT-Hugeicons.txt")},
            });
        } else {
            out() << "license check: note: hyprdecor not present, skipping plugin license/source scan\n";
        }
    }

    const QStringList noticeTokens = {
        QStringLiteral("Quickshell"), QStringLiteral("Hyprland"),
    };
    const QStringList fontDirs = {
        QStringLiteral("config/quickshell/") + shellDirName + QStringLiteral("/assets/fonts"),
        QStringLiteral("config/quickshell/LerpLock/fonts"),
    };
    const QStringList suffixes = {
        QStringLiteral("qml"), QStringLiteral("js"), QStringLiteral("cpp"),
        QStringLiteral("hpp"), QStringLiteral("h"), QStringLiteral("c"),
        QStringLiteral("cc"), QStringLiteral("py"), QStringLiteral("sh"),
        QStringLiteral("lua"),
    };
    const QStringList excludeParts = {
        QStringLiteral("LICENSES"), QStringLiteral("docs"), QStringLiteral("node_modules"),
        QStringLiteral("__pycache__"), QStringLiteral(".git"), QStringLiteral("build"),
    };
    const QStringList excludeFiles = {
        QStringLiteral("config/quickshell/Lerp/LICENSE"),
        QStringLiteral("config/quickshell/Mac/LICENSE"),
        QStringLiteral("config/quickshell/LerpLock/LICENSE"),
    };
    static const QRegularExpression incompatible(
        QStringLiteral("SPDX-License-Identifier:\\s*(?:GPL-2\\.0-only|AGPL-|Proprietary)"),
        QRegularExpression::CaseInsensitiveOption);

    QStringList errors;
    for (const Required &item : required) {
        const QFileInfo info(QDir(item.base).filePath(item.path));
        if (!info.isFile())
            errors << QStringLiteral("missing %1: %2").arg(item.label, item.path);
        else if (info.size() < 32)
            errors << QStringLiteral("%1 looks empty: %2").arg(item.label, item.path);
    }

    const QString rootLicense = readText(QDir(root).filePath(QStringLiteral("LICENSE")));
    if (!rootLicense.contains(QLatin1String("GNU GENERAL PUBLIC LICENSE"))
        || !rootLicense.contains(QLatin1String("Version 3"))) {
        errors << QStringLiteral("root LICENSE does not appear to be GNU GPL v3");
    }

    if (isSessionRepo) {
        const QString notices = readText(QDir(root).filePath(QStringLiteral("THIRD_PARTY_NOTICES.md")));
        for (const QString &token : noticeTokens)
            if (!notices.contains(token))
                errors << QStringLiteral("THIRD_PARTY_NOTICES.md does not mention %1").arg(token);
    }

    if (!shellBase.isEmpty()) {
        for (const QString &rel : fontDirs) {
            const QDir directory(QDir(shellBase).filePath(rel));
            if (!directory.exists())
                continue;
            bool found = false;
            for (const QString &name : directory.entryList(QDir::Files)) {
                if (name.startsWith(QLatin1String("OFL"), Qt::CaseInsensitive)
                    || name.startsWith(QLatin1String("ofl"), Qt::CaseInsensitive)) {
                    found = true;
                    break;
                }
            }
            if (!found)
                errors << QStringLiteral("font directory has no OFL notice: %1").arg(rel);
        }
    }

    QList<QPair<QString, QString>> scanTargets;
    for (const QString &rel : {QStringLiteral("scripts"), QStringLiteral("bin"),
                               QStringLiteral("lib"), QStringLiteral("tools"),
                               QStringLiteral("config/hypr"),
                               QStringLiteral("config/hypr-lerp"), QStringLiteral("compositor"),
                               QStringLiteral("src")}) {
        scanTargets.append({root, rel});
    }
    if (!shellBase.isEmpty()) {
        for (const QString &rel : {QStringLiteral("config/quickshell/") + shellDirName,
                                   QStringLiteral("config/quickshell/LerpSettings"),
                                   QStringLiteral("config/quickshell/LerpLock"),
                                   QStringLiteral("settings-core")}) {
            scanTargets.append({shellBase, rel});
        }
    }
    if (!coreBase.isEmpty()) {
        for (const QString &rel : {QStringLiteral("qml/LerpCore"),
                                   QStringLiteral("settings-core"),
                                   QStringLiteral("bin")}) {
            scanTargets.append({coreBase, rel});
        }
    }
    if (!pluginBase.isEmpty())
        scanTargets.append({pluginBase, QStringLiteral("src")});

    int scanned = 0;
    for (const auto &target : scanTargets) {
        const QDir directory(QDir(target.first).filePath(target.second));
        if (!directory.exists())
            continue;
        QDirIterator it(directory.absolutePath(), QDir::Files | QDir::Hidden,
                        QDirIterator::Subdirectories);
        while (it.hasNext()) {
            const QString path = it.next();
            const QFileInfo info(path);
            if (!suffixes.contains(info.suffix()))
                continue;
            const QString rel = relative(target.first, path);
            if (excludeFiles.contains(rel))
                continue;
            bool excluded = false;
            for (const QString &part : rel.split(QLatin1Char('/')))
                if (excludeParts.contains(part))
                    excluded = true;
            if (excluded)
                continue;
            ++scanned;
            const QString text = readText(path);
            if (incompatible.match(text).hasMatch())
                errors << QStringLiteral("GPL-3.0-incompatible license header in source: %1").arg(rel);
        }
    }

    out() << "license check: " << required.size() << " required files, " << scanned
          << " source files scanned\n";
    if (!errors.isEmpty()) {
        for (const QString &error : errors)
            out() << "error: " << error << '\n';
        out() << "FAILED: " << errors.size() << " license issue(s)\n";
        return 1;
    }
    out() << "license check: ok\n";
    return 0;
}

namespace {

QStringList qmlFiles(const QString &target)
{
    QStringList paths;
    QDirIterator it(target, {QStringLiteral("*.qml")}, QDir::Files | QDir::Hidden,
                    QDirIterator::Subdirectories);
    while (it.hasNext())
        paths << it.next();
    std::sort(paths.begin(), paths.end());
    return paths;
}

QString canonicalDuration(const QString &raw)
{
    bool ok = false;
    const double value = raw.toDouble(&ok);
    if (!ok)
        return raw;
    if (value == qint64(value))
        return QString::number(qint64(value));
    return QString::number(value, 'g', 15);
}

struct MotionFound {
    QMap<QString, QMap<QString, QList<int>>> files;
};

MotionFound scanMotion(const QString &target, const QString &root)
{
    MotionFound found;
    static const QRegularExpression duration(
        QStringLiteral("\\bduration\\s*:\\s*(-?\\d+(?:\\.\\d+)?)\\b"));
    for (const QString &path : qmlFiles(target)) {
        const QString text = readText(path);
        const QString masked = maskQml(text);
        const QString rel = relative(root, path);
        auto it = duration.globalMatch(masked);
        while (it.hasNext()) {
            const QRegularExpressionMatch match = it.next();
            const double value = match.captured(1).toDouble();
            if (value <= 0)
                continue;
            const QString tail = masked.mid(match.capturedEnd()).trimmed();
            if (!tail.isEmpty() && QStringLiteral("+-*/%?").contains(tail.at(0)))
                continue;
            const QString key = canonicalDuration(match.captured(1));
            const int line = masked.left(match.capturedStart()).count(QLatin1Char('\n')) + 1;
            found.files[rel][key].append(line);
        }
    }
    return found;
}

QList<QString> sortedByNumber(const QMap<QString, QList<int>> &values)
{
    QList<QString> keys = values.keys();
    std::sort(keys.begin(), keys.end(), [](const QString &a, const QString &b) {
        return a.toDouble() < b.toDouble();
    });
    return keys;
}

bool loadMotionBaseline(const QString &path, QJsonObject *allow, QString *problem)
{
    const QFileInfo info(path);
    if (!info.exists()) {
        *allow = QJsonObject();
        return true;
    }
    const QString text = readText(path);
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(text.toUtf8(), &error);
    if (error.error != QJsonParseError::NoError) {
        *problem = QStringLiteral("motion-literal-check: invalid baseline %1: %2")
                       .arg(path, error.errorString());
        return false;
    }
    if (!document.isObject() || document.object().value(QStringLiteral("version")).toInt() != 1) {
        *problem = QStringLiteral("motion-literal-check: unsupported baseline schema in %1").arg(path);
        return false;
    }
    const QJsonValue value = document.object().value(QStringLiteral("allow"));
    if (!value.isObject()) {
        *problem = QStringLiteral("motion-literal-check: 'allow' must be an object in %1").arg(path);
        return false;
    }
    *allow = value.toObject();
    return true;
}

QList<QString> motionProblems(const MotionFound &found, const QJsonObject &allow)
{
    QList<QString> problems;
    QStringList names = allow.keys();
    std::sort(names.begin(), names.end());
    for (const QString &rel : names) {
        const QJsonValue entryValue = allow.value(rel);
        if (!entryValue.isObject()) {
            problems << QStringLiteral("baseline: %1: entry must be an object").arg(rel);
            continue;
        }
        const QJsonObject entry = entryValue.toObject();
        const QString reason = entry.value(QStringLiteral("reason")).toString();
        if (reason.trimmed().isEmpty()
            || reason.trimmed().toUpper().startsWith(QLatin1String("UNREVIEWED"))) {
            problems << QStringLiteral("baseline: %1: missing or unreviewed reason").arg(rel);
        }
        const QJsonValue durationsValue = entry.value(QStringLiteral("durations"));
        if (!durationsValue.isObject()) {
            problems << QStringLiteral("baseline: %1: 'durations' must be an object").arg(rel);
            continue;
        }
        const QJsonObject durations = durationsValue.toObject();
        const auto actual = found.files.value(rel);
        QList<QString> values = durations.keys();
        std::sort(values.begin(), values.end(), [](const QString &a, const QString &b) {
            return a.toDouble() < b.toDouble();
        });
        for (const QString &value : values) {
            const double number = durations.value(value).toDouble();
            const int count = int(number);
            if (number != count || count < 0) {
                problems << QStringLiteral("baseline: %1: bad count for duration %2")
                                .arg(rel, value);
                continue;
            }
            const QList<int> lines = actual.value(value);
            if (lines.size() < count) {
                problems << QStringLiteral("baseline: %1: allows %2 x duration: %3 but found %4 (stale)")
                                .arg(rel).arg(count).arg(value).arg(lines.size());
            } else if (lines.size() > count) {
                for (int i = count; i < lines.size(); ++i) {
                    problems << QStringLiteral("%1:%2: unallowlisted animation duration: %3 "
                                               "(baseline has %4)")
                                    .arg(rel).arg(lines.at(i)).arg(value).arg(count);
                }
            }
        }
        for (const QString &value : sortedByNumber(actual)) {
            if (!durations.contains(value)) {
                for (int line : actual.value(value))
                    problems << QStringLiteral("%1:%2: unallowlisted animation duration: %3")
                                    .arg(rel).arg(line).arg(value);
            }
        }
    }
    QStringList foundNames = found.files.keys();
    std::sort(foundNames.begin(), foundNames.end());
    for (const QString &rel : foundNames) {
        if (allow.contains(rel))
            continue;
        const auto values = found.files.value(rel);
        for (const QString &value : sortedByNumber(values)) {
            for (int line : values.value(value))
                problems << QStringLiteral("%1:%2: unallowlisted animation duration: %3")
                                .arg(rel).arg(line).arg(value);
        }
    }
    return problems;
}

QStringList optionValues(const QStringList &arguments, const QString &option)
{
    QStringList values;
    for (int i = 0; i < arguments.size(); ++i) {
        if (arguments.at(i) != option)
            continue;
        if (i + 1 < arguments.size()) {
            values << arguments.at(i + 1);
            ++i;
        }
    }
    return values;
}

} // namespace

int motionCheckMain(const QStringList &arguments)
{
    QString root = Manifest::rootFromExecutable();
    const QStringList rootArgs = optionValues(arguments, QStringLiteral("--root"));
    if (!rootArgs.isEmpty())
        root = QDir::current().absoluteFilePath(rootArgs.first());
    root = QDir(root).absolutePath();

    QStringList paths = optionValues(arguments, QStringLiteral("--path"));
    QString defaultShellRel = QStringLiteral("config/quickshell/Mac");
    if (paths.isEmpty()) {
        if (!QFileInfo::exists(QDir(root).absoluteFilePath(defaultShellRel)) && rootArgs.isEmpty()) {
            const QString classicRoot = Manifest::repoRoot(QStringLiteral("mac"), root);
            if (QFileInfo::exists(QDir(classicRoot).absoluteFilePath(defaultShellRel))) {
                root = classicRoot;
            } else {
                out() << "SKIP: motion-literal-check: mac not present (set LERP_MAC_DIR)\n";
                return 0;
            }
        }
        paths << defaultShellRel;
    } else {
        defaultShellRel = paths.first();
    }
    QString baseline = defaultShellRel + QStringLiteral("/tests/motion-literals.json");
    const QStringList baselineArgs = optionValues(arguments, QStringLiteral("--baseline"));
    if (!baselineArgs.isEmpty())
        baseline = baselineArgs.first();
    if (!QDir::isAbsolutePath(baseline))
        baseline = QDir(root).absoluteFilePath(baseline);
    const bool update = arguments.contains(QStringLiteral("--update"));
    const bool quiet = arguments.contains(QStringLiteral("--quiet"));
    const QStringList reasonArgs = optionValues(arguments, QStringLiteral("--reason"));

    MotionFound found;
    for (const QString &relPath : paths) {
        const QString target = QDir(root).absoluteFilePath(relPath);
        if (!QFileInfo::exists(target)) {
            err() << "motion-literal-check: path does not exist: " << target << '\n';
            return 2;
        }
        const MotionFound part = scanMotion(target, root);
        for (auto it = part.files.begin(); it != part.files.end(); ++it) {
            auto &destination = found.files[it.key()];
            for (auto value = it.value().begin(); value != it.value().end(); ++value)
                destination[value.key()].append(value.value());
        }
    }

    if (update) {
        QJsonObject old;
        QString problem;
        if (!loadMotionBaseline(baseline, &old, &problem)) {
            err() << problem << '\n';
            return 2;
        }
        QJsonObject allow;
        QStringList names = found.files.keys();
        std::sort(names.begin(), names.end());
        for (const QString &rel : names) {
            QString why;
            const QJsonValue previous = old.value(rel);
            if (previous.isObject())
                why = previous.toObject().value(QStringLiteral("reason")).toString();
            if (why.trimmed().isEmpty()) {
                why = reasonArgs.isEmpty()
                    ? QStringLiteral("UNREVIEWED: add a reason for this file")
                    : reasonArgs.first();
            }
            QJsonObject durations;
            const auto values = found.files.value(rel);
            for (const QString &value : sortedByNumber(values))
                durations.insert(value, values.value(value).size());
            QJsonObject entry;
            entry.insert(QStringLiteral("reason"), why);
            entry.insert(QStringLiteral("durations"), durations);
            allow.insert(rel, entry);
        }
        QJsonObject data;
        data.insert(QStringLiteral("version"), 1);
        data.insert(QStringLiteral("note"),
                    QStringLiteral("Intentional literal animation durations. Each file needs a "
                                   "reason. Theme.fast/base/slow are the accessible tokens; "
                                   "everything else must be reviewed here. Update explicitly "
                                   "with --update."));
        data.insert(QStringLiteral("allow"), allow);
        QDir().mkpath(QFileInfo(baseline).absolutePath());
        QFile file(baseline);
        if (!file.open(QIODevice::WriteOnly)) {
            err() << "motion-literal-check: cannot write " << baseline << '\n';
            return 2;
        }
        file.write((jsonPretty(data) + QLatin1Char('\n')).toUtf8());
        file.close();
        int total = 0;
        for (const auto &values : found.files)
            for (const auto &lines : values)
                total += lines.size();
        out() << "motion-literal-check: baseline updated (" << total
              << " literal durations in " << found.files.size() << " files)\n";
        return 0;
    }

    QJsonObject allow;
    QString problem;
    if (!loadMotionBaseline(baseline, &allow, &problem)) {
        err() << problem << '\n';
        return 2;
    }
    if (!QFileInfo::exists(baseline) && !found.files.isEmpty()) {
        err() << "motion-literal-check: no baseline at " << baseline
              << "; route durations through Theme.fast/base/slow or create one with --update\n";
        allow = QJsonObject();
    }
    const QList<QString> problems = motionProblems(found, allow);
    int total = 0;
    for (const auto &values : found.files)
        for (const auto &lines : values)
            total += lines.size();
    int allowed = 0;
    for (auto it = allow.begin(); it != allow.end(); ++it) {
        if (!it.value().isObject())
            continue;
        const QJsonObject durations =
            it.value().toObject().value(QStringLiteral("durations")).toObject();
        for (auto value = durations.begin(); value != durations.end(); ++value)
            if (value.value().isDouble())
                allowed += int(value.value().toDouble());
    }
    if (!problems.isEmpty()) {
        err() << "motion literal(s) need Theme.fast/base/slow or a baseline reason:\n";
        for (const QString &item : problems)
            err() << "  " << item << '\n';
        err() << "FAILED: " << problems.size() << " problem(s)\n";
        return 1;
    }
    if (!quiet) {
        out() << "motion-literal-check: ok (" << total << " literal durations, " << allowed
              << " allowlisted in " << allow.size() << " files)\n";
    }
    return 0;
}

int exportScanMain(const QStringList &arguments)
{
    QString root = Manifest::rootFromExecutable();
    const QStringList rootArgs = optionValues(arguments, QStringLiteral("--root"));
    if (!rootArgs.isEmpty())
        root = QDir::current().absoluteFilePath(rootArgs.first());
    root = QDir(root).absolutePath();
    const bool quiet = arguments.contains(QStringLiteral("--quiet"));

    const QStringList roots = {
        QStringLiteral("applications"), QStringLiteral("bin"), QStringLiteral("lib"),
        QStringLiteral("config"),
        QStringLiteral("compositor"), QStringLiteral("qml"), QStringLiteral("src"),
        QStringLiteral("scripts"), QStringLiteral("settings-core"),
        QStringLiteral("tools"),
        QStringLiteral("examples"), QStringLiteral("tests"), QStringLiteral("docs"),
        QStringLiteral("LICENSES"), QStringLiteral(".github"), QStringLiteral("manifest.toml"),
        QStringLiteral("install.sh"), QStringLiteral("uninstall.sh"), QStringLiteral("README.md"),
        QStringLiteral("SECURITY.md"), QStringLiteral("CONTRIBUTING.md"),
        QStringLiteral("CHANGELOG.md"), QStringLiteral("THIRD_PARTY_NOTICES.md"),
        QStringLiteral("justfile"), QStringLiteral("LICENSE"),
    };
    const QStringList skipDirs = {
        QStringLiteral(".git"), QStringLiteral("node_modules"), QStringLiteral("__pycache__"),
        QStringLiteral("build"),
    };
    const QStringList skipSuffix = {
        QStringLiteral("qsb"), QStringLiteral("so"), QStringLiteral("o"),
        QStringLiteral("png"), QStringLiteral("jpg"), QStringLiteral("jpeg"),
        QStringLiteral("webp"), QStringLiteral("ttf"), QStringLiteral("otf"),
        QStringLiteral("ttc"), QStringLiteral("woff"), QStringLiteral("woff2"),
    };
    static const QRegularExpression secret(
        QStringLiteral("BEGIN (?:OPENSSH|RSA|EC|PGP) PRIVATE KEY|"
                       "ghp_[A-Za-z0-9]{20,}|sk-[A-Za-z0-9]{20,}|"
                       "xox[baprs]-[A-Za-z0-9-]{10,}"));
    static const QRegularExpression home(
        QStringLiteral("/(?:home|Users|var/home)/([A-Za-z0-9._-]+)"));
    const QStringList placeholders = {
        QStringLiteral("user"), QStringLiteral("username"), QStringLiteral("yourname"),
        QStringLiteral("you"), QStringLiteral("example"), QStringLiteral("me"),
        QStringLiteral("..."),
    };

    QStringList problems;
    const auto scanFile = [&problems, &placeholders, &root](const QString &path) {
        const QString text = readText(path);
        if (text.isNull())
            return;
        const QString rel = relative(root, path);
        const QStringList lines = text.split(QLatin1Char('\n'));
        for (int i = 0; i < lines.size(); ++i) {
            const QString &line = lines.at(i);
            if (secret.match(line).hasMatch())
                problems << QStringLiteral("%1:%2: possible secret material").arg(rel).arg(i + 1);
            auto it = home.globalMatch(line);
            while (it.hasNext()) {
                const QString name = it.next().captured(1);
                if (!placeholders.contains(name)) {
                    problems << QStringLiteral("%1:%2: absolute home path for '%3'")
                                    .arg(rel).arg(i + 1).arg(name);
                }
            }
        }
    };

    for (const QString &name : roots) {
        const QFileInfo info(QDir(root).filePath(name));
        if (!info.exists())
            continue;
        if (info.isFile()) {
            scanFile(info.absoluteFilePath());
            continue;
        }
        QDirIterator it(info.absoluteFilePath(), QDir::Files | QDir::Hidden,
                        QDirIterator::Subdirectories);
        while (it.hasNext()) {
            const QString path = it.next();
            const QString rel = relative(root, path);
            bool skip = false;
            for (const QString &part : rel.split(QLatin1Char('/')))
                if (skipDirs.contains(part))
                    skip = true;
            if (skip || skipSuffix.contains(QFileInfo(path).suffix().toLower()))
                continue;
            scanFile(path);
        }
    }

    if (!problems.isEmpty()) {
        for (const QString &problem : problems)
            err() << problem << '\n';
        err() << "export-scan: " << problems.size() << " problem(s)\n";
        return 1;
    }
    if (!quiet)
        out() << "export-scan: ok\n";
    return 0;
}
