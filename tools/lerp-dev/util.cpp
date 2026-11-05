#include "util.h"

#include "manifest.h"

#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QStandardPaths>

QString homeDir()
{
    const QString value = qEnvironmentVariable("HOME");
    return value.isEmpty() ? QDir::homePath() : value;
}

QString xdgDir(const char *envVar, const QString &fallbackRel)
{
    const QString value = qEnvironmentVariable(envVar);
    return QDir::cleanPath(value.isEmpty() ? homeDir() + QLatin1Char('/') + fallbackRel : value);
}

QString configHome() { return xdgDir("XDG_CONFIG_HOME", QStringLiteral(".config")); }
QString dataHome() { return xdgDir("XDG_DATA_HOME", QStringLiteral(".local/share")); }
QString stateHome() { return xdgDir("XDG_STATE_HOME", QStringLiteral(".local/state")); }
QString cacheHome() { return xdgDir("XDG_CACHE_HOME", QStringLiteral(".cache")); }
QString binHome() { return xdgDir("XDG_BIN_HOME", QStringLiteral(".local/bin")); }

QString findShellDir(const QString &repoRoot)
{
    QString repo = repoRoot;
    const QString env = qEnvironmentVariable("LERP_DIR");
    if (!env.isEmpty()) {
        const QString abs = QDir::cleanPath(QFileInfo(env).absoluteFilePath());
        if (QFileInfo(abs + QStringLiteral("/plugins/builtin")).isDir()
            || !QFileInfo::exists(abs + QStringLiteral("/manifest.toml"))) {
            return abs;
        }
        repo = abs;
    }
    const QString coreRepo = Manifest::repoRoot(QStringLiteral("core"), repo);
    const QString classicRepo = Manifest::repoRoot(QStringLiteral("mac"), repo);
    const QStringList candidates = {
        coreRepo + QStringLiteral("/qml/LerpCore"),
        dataHome() + QStringLiteral("/lerp/qml/LerpCore"),
        classicRepo + QStringLiteral("/config/quickshell/Mac"),
        configHome() + QStringLiteral("/quickshell/Lerp"),
        QStringLiteral("/usr/share/quickshell/Lerp"),
    };
    for (const QString &candidate : candidates)
        if (QFileInfo(candidate + QStringLiteral("/plugins/builtin")).isDir())
            return candidate;
    return candidates.first();
}

QString findClassicUiRoot(const QString &repoRoot, QString *shellBaseOut)
{
    QString root = repoRoot;
    QString uiRoot;
    const QString envLerpDir = qEnvironmentVariable("LERP_DIR");
    if (!envLerpDir.isEmpty() && QFileInfo(envLerpDir).isDir()) {
        const QString abs = QDir::cleanPath(QFileInfo(envLerpDir).absoluteFilePath());
        if (QFileInfo::exists(abs + QStringLiteral("/manifest.toml"))
            && !QFileInfo(abs + QStringLiteral("/ui")).isDir()
            && !QFileInfo(abs + QStringLiteral("/plugins/builtin")).isDir()) {
            root = abs;
        } else {
            uiRoot = abs;
        }
    }
    QString shellBase = Manifest::repoRoot(QStringLiteral("mac"), root);
    if (!uiRoot.isEmpty()) {
        if (uiRoot.endsWith(QLatin1String("/config/quickshell/Mac"))
            || uiRoot.endsWith(QLatin1String("/config/quickshell/Lerp"))) {
            shellBase = QDir::cleanPath(uiRoot + QStringLiteral("/../../.."));
        }
    } else if (QFileInfo(shellBase + QStringLiteral("/config/quickshell/Mac")).isDir()) {
        uiRoot = shellBase + QStringLiteral("/config/quickshell/Mac");
    } else if (QFileInfo(QDir::current().filePath(QStringLiteral("config/quickshell/Mac"))).isDir()) {
        shellBase = QDir::currentPath();
        uiRoot = shellBase + QStringLiteral("/config/quickshell/Mac");
    } else {
        shellBase = root;
        uiRoot = configHome() + QStringLiteral("/quickshell/Lerp");
    }
    if (shellBaseOut)
        *shellBaseOut = shellBase;
    return uiRoot;
}

QString findSchemaDefaults(const QString &repoRoot)
{
    const QString coreRoot = Manifest::repoRoot(QStringLiteral("core"), repoRoot);
    const QString classicRoot = Manifest::repoRoot(QStringLiteral("mac"), repoRoot);
    const QStringList candidates = {
        coreRoot + QStringLiteral("/qml/LerpCore/settings/schema/defaults.json"),
        dataHome() + QStringLiteral("/lerp/qml/LerpCore/settings/schema/defaults.json"),
        classicRoot + QStringLiteral("/config/quickshell/Mac/settings/schema/defaults.json"),
        configHome() + QStringLiteral("/quickshell/Lerp/settings/schema/defaults.json"),
    };
    for (const QString &candidate : candidates)
        if (QFileInfo::exists(candidate))
            return candidate;
    return candidates.first();
}

QString maskQml(const QString &text)
{
    QString masked = text;
    const int n = text.size();
    int i = 0;
    while (i < n) {
        if (text.mid(i, 2) == QLatin1String("//")) {
            while (i < n && text.at(i) != QLatin1Char('\n'))
                masked[i++] = QLatin1Char(' ');
        } else if (text.mid(i, 2) == QLatin1String("/*")) {
            masked[i] = masked[i + 1] = QLatin1Char(' ');
            i += 2;
            while (i < n && text.mid(i, 2) != QLatin1String("*/")) {
                if (text.at(i) != QLatin1Char('\n'))
                    masked[i] = QLatin1Char(' ');
                ++i;
            }
            if (i < n) {
                masked[i] = masked[i + 1] = QLatin1Char(' ');
                i += 2;
            }
        } else if (text.at(i) == QLatin1Char('"') || text.at(i) == QLatin1Char('\'')
                   || text.at(i) == QLatin1Char('`')) {
            const QChar quote = text.at(i);
            ++i;
            while (i < n) {
                if (text.at(i) == QLatin1Char('\\')) {
                    masked[i] = QLatin1Char(' ');
                    if (i + 1 < n && text.at(i + 1) != QLatin1Char('\n'))
                        masked[i + 1] = QLatin1Char(' ');
                    i += 2;
                    continue;
                }
                if (text.at(i) == quote) {
                    ++i;
                    break;
                }
                if (text.at(i) != QLatin1Char('\n'))
                    masked[i] = QLatin1Char(' ');
                ++i;
            }
        } else {
            ++i;
        }
    }
    return masked;
}

QString findQsb()
{
    for (const QString &name : {QStringLiteral("qsb"), QStringLiteral("qsb6")}) {
        const QString found = QStandardPaths::findExecutable(name);
        if (!found.isEmpty())
            return found;
    }
    for (const QString &candidate : {QStringLiteral("/usr/lib/qt6/bin/qsb"),
                                     QStringLiteral("/usr/lib64/qt6/bin/qsb"),
                                     QStringLiteral("/usr/lib/qt/bin/qsb")}) {
        if (QFileInfo(candidate).isExecutable())
            return candidate;
    }
    return {};
}

QString slugify(const QString &value, const QString &fallback, int maxLen)
{
    QString slug = value.toLower();
    static const QRegularExpression unsafe(QStringLiteral("[^a-z0-9]+"));
    slug.replace(unsafe, QStringLiteral("-"));
    while (slug.startsWith(QLatin1Char('-')))
        slug.remove(0, 1);
    while (slug.endsWith(QLatin1Char('-')))
        slug.chop(1);
    if (maxLen > 0)
        slug = slug.left(maxLen);
    return slug.isEmpty() ? fallback : slug;
}

QString quoteValue(const QJsonValue &value)
{
    if (value.isString())
        return QLatin1Char('"') + value.toString() + QLatin1Char('"');
    if (value.isNull() || value.isUndefined())
        return QStringLiteral("null");
    if (value.isBool())
        return value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    if (value.isDouble()) {
        const double number = value.toDouble();
        return number == qint64(number) ? QString::number(qint64(number))
                                        : QString::number(number);
    }
    if (value.isArray())
        return QString::fromUtf8(QJsonDocument(value.toArray()).toJson(QJsonDocument::Compact));
    return QString::fromUtf8(QJsonDocument(value.toObject()).toJson(QJsonDocument::Compact));
}
