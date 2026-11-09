#include "plugin.h"

#include "io.h"
#include "jsonutil.h"
#include "manifest.h"
#include "util.h"

#include <QDateTime>
#include <QDir>
#include <QHash>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QRegularExpression>
#include <QSet>
#include <QStandardPaths>
#include <QTextStream>

#include <algorithm>

namespace {

const QStringList kKinds = {
    QStringLiteral("bar-widget"), QStringLiteral("bar"), QStringLiteral("panel"),
    QStringLiteral("overlay"), QStringLiteral("menu"), QStringLiteral("service"),
    QStringLiteral("dock-item"), QStringLiteral("desktop-widget"),
    QStringLiteral("control-tile"), QStringLiteral("search-provider"),
    QStringLiteral("settings-page"), QStringLiteral("command"), QStringLiteral("ipc"),
    QStringLiteral("theme"),
};
const QStringList kCapabilities = {
    QStringLiteral("exec"), QStringLiteral("network"), QStringLiteral("files"),
    QStringLiteral("clipboard"), QStringLiteral("notifications"),
    QStringLiteral("capture"), QStringLiteral("audio"), QStringLiteral("bluetooth"),
    QStringLiteral("power"), QStringLiteral("hyprland"), QStringLiteral("settings-write"),
    QStringLiteral("ipc"), QStringLiteral("keybind"),
};
const QHash<QString, QString> kEntryKeys = {
    {QStringLiteral("bar-widget"), QStringLiteral("barWidget")},
    {QStringLiteral("bar"), QStringLiteral("bar")},
    {QStringLiteral("panel"), QStringLiteral("panel")},
    {QStringLiteral("overlay"), QStringLiteral("overlay")},
    {QStringLiteral("menu"), QStringLiteral("menu")},
    {QStringLiteral("service"), QStringLiteral("service")},
    {QStringLiteral("dock-item"), QStringLiteral("dockItem")},
    {QStringLiteral("desktop-widget"), QStringLiteral("desktopWidget")},
    {QStringLiteral("control-tile"), QStringLiteral("controlTile")},
    {QStringLiteral("search-provider"), QStringLiteral("searchProvider")},
    {QStringLiteral("settings-page"), QStringLiteral("settingsPage")},
    {QStringLiteral("command"), QStringLiteral("command")},
    {QStringLiteral("ipc"), QStringLiteral("ipc")},
    {QStringLiteral("theme"), QStringLiteral("theme")},
};
const QSet<QString> kTileSizes = {
    QStringLiteral("1x1"), QStringLiteral("2x1"), QStringLiteral("2x2"),
};
const QSet<QString> kReservedIpc = {
    QStringLiteral("about"), QStringLiteral("appearance"), QStringLiteral("appstore"),
    QStringLiteral("bar"), QStringLiteral("clock"), QStringLiteral("config"),
    QStringLiteral("controlcenter"), QStringLiteral("dock"), QStringLiteral("files"),
    QStringLiteral("gaming"), QStringLiteral("glass"), QStringLiteral("hardware"),
    QStringLiteral("live"), QStringLiteral("notifications"), QStringLiteral("photos"),
    QStringLiteral("plugins"), QStringLiteral("preview"), QStringLiteral("reminders"),
    QStringLiteral("screenshot"), QStringLiteral("settings"), QStringLiteral("spotlight"),
    QStringLiteral("switcher"), QStringLiteral("wallpapers"), QStringLiteral("widgets"),
};

QString userDir() { return configHome() + QStringLiteral("/lerp/plugins"); }
QString configPath() { return configHome() + QStringLiteral("/lerp/config.json"); }
QString shellDir() { return findShellDir(Manifest::rootFromExecutable()); }
QString builtinDir() { return shellDir() + QStringLiteral("/plugins/builtin"); }

struct Descriptor {
    QString dir;
    bool builtin = false;
    QJsonObject manifest;
    QString error;
    QJsonArray ipc;
};

QString str(const QJsonValue &value)
{
    return value.isString() ? value.toString() : QString();
}

bool safeRelative(const QString &path)
{
    if (path.isEmpty() || path.startsWith(QLatin1Char('/')))
        return false;
    if (path.split(QLatin1Char('/')).contains(QStringLiteral("..")))
        return false;
    static const QRegularExpression scheme(QStringLiteral("^[a-z]+:"));
    return !scheme.match(path).hasMatch();
}

QStringList validateManifest(const QJsonValue &value, bool builtin)
{
    QStringList errors;
    if (!value.isObject())
        return {QStringLiteral("manifest is not an object")};
    const QJsonObject m = value.toObject();
    if (m.value(QStringLiteral("schemaVersion")).toInt() != 1
        || !m.value(QStringLiteral("schemaVersion")).isDouble())
        errors << QStringLiteral("schemaVersion must be 1");
    const QJsonValue api = m.value(QStringLiteral("apiVersion"));
    if (!api.isDouble() || api.toDouble() < 1
        || api.toDouble() != qint64(api.toDouble()))
        errors << QStringLiteral("apiVersion must be a positive integer");
    const QString id = str(m.value(QStringLiteral("id")));
    static const QRegularExpression idRe(QStringLiteral("^[a-z0-9]+(\\.[a-z0-9-]+)+$"));
    if (!idRe.match(id).hasMatch())
        errors << QStringLiteral("id must look like org.example.name");
    else if (!builtin && id.startsWith(QLatin1String("lerp.")))
        errors << QStringLiteral("id uses the reserved lerp. namespace");
    const QJsonValue name = m.value(QStringLiteral("name"));
    if (!name.isString() || name.toString().trimmed().isEmpty())
        errors << QStringLiteral("name is required");
    static const QRegularExpression versionRe(QStringLiteral("^\\d+\\.\\d+\\.\\d+$"));
    if (!versionRe.match(str(m.value(QStringLiteral("version")))).hasMatch())
        errors << QStringLiteral("version must be MAJOR.MINOR.PATCH");
    QStringList kinds;
    if (!m.value(QStringLiteral("kinds")).isArray()
        || m.value(QStringLiteral("kinds")).toArray().isEmpty()) {
        errors << QStringLiteral("kinds must be a non-empty array");
    } else {
        for (const QJsonValue &kind : m.value(QStringLiteral("kinds")).toArray()) {
            if (!kind.isString() || !kKinds.contains(kind.toString()))
                errors << QStringLiteral("unknown kind: ") + quoteValue(kind);
            else
                kinds << kind.toString();
        }
    }
    const QJsonValue epsValue = m.value(QStringLiteral("entryPoints"));
    const QJsonObject eps = epsValue.toObject();
    if (!epsValue.isObject())
        errors << QStringLiteral("entryPoints is required");
    for (const QString &kind : kinds) {
        const QString key = kEntryKeys.value(kind);
        if (key.isEmpty())
            continue;
        const QJsonValue entry = eps.value(key);
        if (eps.contains(key) && !entry.isString())
            errors << QStringLiteral("entryPoints.") + key + QStringLiteral(" must be a string");
        else if (!entry.isString() || entry.toString().isEmpty())
            errors << QStringLiteral("missing entryPoints.") + key + QStringLiteral(" for kind ") + kind;
        else if (!safeRelative(entry.toString()))
            errors << QStringLiteral("unsafe entry point path: ") + entry.toString();
    }
    for (const QString &key : {QStringLiteral("keepLoaded"), QStringLiteral("required")})
        if (m.contains(key) && !m.value(key).isBool())
            errors << key + QStringLiteral(" must be a boolean");
    if (m.contains(QStringLiteral("capabilities"))) {
        if (!m.value(QStringLiteral("capabilities")).isArray()) {
            errors << QStringLiteral("capabilities must be an array");
        } else {
            for (const QJsonValue &cap : m.value(QStringLiteral("capabilities")).toArray())
                if (!cap.isString() || !kCapabilities.contains(cap.toString()))
                    errors << QStringLiteral("unknown capability: ") + quoteValue(cap);
        }
    }
    if (m.contains(QStringLiteral("settings"))) {
        const QJsonObject settings = m.value(QStringLiteral("settings")).toObject();
        if (!m.value(QStringLiteral("settings")).isObject()
            || !settings.value(QStringLiteral("schema")).isArray()) {
            errors << QStringLiteral("settings.schema must be an array");
        } else {
            QSet<QString> seen;
            for (const QJsonValue &optionValue : settings.value(QStringLiteral("schema")).toArray()) {
                const QJsonObject option = optionValue.toObject();
                if (!optionValue.isObject() || !option.value(QStringLiteral("key")).isString()
                    || option.value(QStringLiteral("key")).toString().isEmpty()) {
                    errors << QStringLiteral("settings option without key");
                    continue;
                }
                const QString key = option.value(QStringLiteral("key")).toString();
                if (seen.contains(key))
                    errors << QStringLiteral("duplicate settings key: ") + key;
                seen.insert(key);
                const QString type = option.value(QStringLiteral("type")).toString();
                if (!QStringList{QStringLiteral("bool"), QStringLiteral("enum"),
                                 QStringLiteral("int"), QStringLiteral("real"),
                                 QStringLiteral("color"), QStringLiteral("string")}
                         .contains(type))
                    errors << QStringLiteral("settings %1: bad type").arg(key);
                if (type == QLatin1String("enum")) {
                    if (!option.value(QStringLiteral("values")).isArray()
                        || option.value(QStringLiteral("values")).toArray().isEmpty())
                        errors << QStringLiteral("settings %1: enum without values").arg(key);
                }
                if ((type == QLatin1String("int") || type == QLatin1String("real"))
                    && (!option.value(QStringLiteral("min")).isDouble()
                        || !option.value(QStringLiteral("max")).isDouble()
                        || option.value(QStringLiteral("min")).toDouble()
                               >= option.value(QStringLiteral("max")).toDouble()))
                    errors << QStringLiteral("settings %1: bad range").arg(key);
            }
        }
    }
    if (m.contains(QStringLiteral("barWidget"))) {
        const QJsonValue value = m.value(QStringLiteral("barWidget"));
        if (!value.isObject()) {
            errors << QStringLiteral("barWidget must be an object");
        } else {
            const QJsonObject bw = value.toObject();
            if (bw.contains(QStringLiteral("displayName"))
                && (!bw.value(QStringLiteral("displayName")).isString()
                    || bw.value(QStringLiteral("displayName")).toString().trimmed().isEmpty()))
                errors << QStringLiteral("barWidget.displayName must be a non-empty string");
            if (bw.contains(QStringLiteral("category"))
                && !bw.value(QStringLiteral("category")).isString())
                errors << QStringLiteral("barWidget.category must be a string");
            if (bw.contains(QStringLiteral("allowMultiple"))
                && !bw.value(QStringLiteral("allowMultiple")).isBool())
                errors << QStringLiteral("barWidget.allowMultiple must be a boolean");
            if (bw.contains(QStringLiteral("defaultSection"))) {
                QString section = bw.value(QStringLiteral("defaultSection")).toString().trimmed().toLower();
                section.remove(QRegularExpression(QStringLiteral("[\\s_]+")));
                const QSet<QString> sections = {
                    QStringLiteral("left"), QStringLiteral("right"), QStringLiteral("center"),
                    QStringLiteral("centre"), QStringLiteral("centerbegin"),
                    QStringLiteral("centrebegin"), QStringLiteral("center-begin"),
                    QStringLiteral("centre-begin"), QStringLiteral("centerend"),
                    QStringLiteral("centreend"), QStringLiteral("center-end"),
                    QStringLiteral("centre-end"),
                };
                if (!sections.contains(section))
                    errors << QStringLiteral("barWidget.defaultSection must be one of left, centerBegin, center, centerEnd, right");
            }
        }
    }
    if (m.contains(QStringLiteral("desktopWidget"))) {
        const QJsonValue value = m.value(QStringLiteral("desktopWidget"));
        if (!value.isObject()) {
            errors << QStringLiteral("desktopWidget must be an object");
        } else {
            const QJsonObject dw = value.toObject();
            for (const QString &key : {QStringLiteral("x"), QStringLiteral("y"),
                                       QStringLiteral("width"), QStringLiteral("height"),
                                       QStringLiteral("minWidth"), QStringLiteral("minHeight")}) {
                if (dw.contains(key) && (!dw.value(key).isDouble() || dw.value(key).isBool()))
                    errors << QStringLiteral("desktopWidget.%1 must be a number").arg(key);
            }
            for (const QString &key : {QStringLiteral("width"), QStringLiteral("height"),
                                       QStringLiteral("minWidth"), QStringLiteral("minHeight")})
                if (dw.value(key).isDouble() && dw.value(key).toDouble() <= 0)
                    errors << QStringLiteral("desktopWidget.%1 must be greater than 0").arg(key);
            for (const QString &key : {QStringLiteral("resizable"), QStringLiteral("draggable")})
                if (dw.contains(key) && !dw.value(key).isBool())
                    errors << QStringLiteral("desktopWidget.%1 must be a boolean").arg(key);
            if (dw.contains(QStringLiteral("sizes"))) {
                const QJsonValue sizesVal = dw.value(QStringLiteral("sizes"));
                if (!sizesVal.isArray()) {
                    errors << QStringLiteral("desktopWidget.sizes must be an array");
                } else {
                    for (const QJsonValue &sz : sizesVal.toArray()) {
                        if (!sz.isString() || !kTileSizes.contains(sz.toString()))
                            errors << QStringLiteral("desktopWidget.sizes entries must be one of 1x1, 2x1, 2x2");
                    }
                }
            }
        }
    }
    if (m.contains(QStringLiteral("controlTile"))) {
        const QJsonValue value = m.value(QStringLiteral("controlTile"));
        if (!value.isObject()) {
            errors << QStringLiteral("controlTile must be an object");
        } else {
            const QJsonObject ct = value.toObject();
            if (ct.contains(QStringLiteral("title"))
                && (!ct.value(QStringLiteral("title")).isString()
                    || ct.value(QStringLiteral("title")).toString().trimmed().isEmpty()))
                errors << QStringLiteral("controlTile.title must be a non-empty string");
            if (ct.contains(QStringLiteral("category"))
                && !ct.value(QStringLiteral("category")).isString())
                errors << QStringLiteral("controlTile.category must be a string");
            if (ct.contains(QStringLiteral("size"))) {
                const QJsonValue sz = ct.value(QStringLiteral("size"));
                if (!sz.isString() || !kTileSizes.contains(sz.toString()))
                    errors << QStringLiteral("controlTile.size must be one of 1x1, 2x1, 2x2");
            }
            if (ct.contains(QStringLiteral("defaultVisible"))
                && !ct.value(QStringLiteral("defaultVisible")).isBool())
                errors << QStringLiteral("controlTile.defaultVisible must be a boolean");
        }
    }
    if (m.contains(QStringLiteral("searchProvider"))) {
        const QJsonValue value = m.value(QStringLiteral("searchProvider"));
        if (!value.isObject()) {
            errors << QStringLiteral("searchProvider must be an object");
        } else {
            const QJsonObject sp = value.toObject();
            if (sp.contains(QStringLiteral("prefix"))
                && !sp.value(QStringLiteral("prefix")).isString())
                errors << QStringLiteral("searchProvider.prefix must be a string");
            if (sp.contains(QStringLiteral("minChars"))) {
                const QJsonValue mc = sp.value(QStringLiteral("minChars"));
                if (!mc.isDouble() || mc.isBool() || mc.toDouble() < 0
                    || mc.toDouble() != qint64(mc.toDouble()))
                    errors << QStringLiteral("searchProvider.minChars must be a non-negative integer");
            }
            if (sp.contains(QStringLiteral("priority"))
                && (!sp.value(QStringLiteral("priority")).isDouble()
                    || sp.value(QStringLiteral("priority")).isBool()))
                errors << QStringLiteral("searchProvider.priority must be a number");
        }
    }
    return errors;
}

QJsonObject readManifest(const QString &directory, QJsonValue *raw, QString *error)
{
    QFile file(directory + QStringLiteral("/manifest.json"));
    if (!file.open(QIODevice::ReadOnly)) {
        *error = file.errorString();
        return {};
    }
    QJsonParseError parseError;
    const QByteArray bytes = file.readAll();
    const QJsonDocument document = QJsonDocument::fromJson(bytes, &parseError);
    if (parseError.error != QJsonParseError::NoError) {
        const QByteArray trimmed = bytes.trimmed();
        const char first = trimmed.isEmpty() ? 0 : trimmed.at(0);
        const bool scalar = first == '"' || first == '-' || (first >= '0' && first <= '9')
            || first == 't' || first == 'f' || first == 'n';
        if (!scalar) {
            *error = parseError.errorString();
            return {};
        }
    }
    *raw = document.isObject() ? QJsonValue(document.object()) : QJsonValue();
    return document.object();
}

QJsonArray ipcTargetDetails(const QString &directory, const QJsonObject &manifest)
{
    const QJsonObject eps = manifest.value(QStringLiteral("entryPoints")).toObject();
    const QString relative = eps.value(QStringLiteral("ipc")).toString();
    if (relative.isEmpty() || !safeRelative(relative))
        return {};
    QFile file(directory + QLatin1Char('/') + relative);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    const QString text = QString::fromUtf8(file.readAll());
    static const QRegularExpression handler(QStringLiteral("\\bIpcHandler\\b"));
    static const QRegularExpression target(
        QStringLiteral("\\btarget\\s*:\\s*[\"']([^\"']+)[\"']"));
    QJsonArray details;
    auto it = handler.globalMatch(text);
    while (it.hasNext()) {
        const QRegularExpressionMatch start = it.next();
        int limit = qMin(text.size(), start.capturedEnd() + 4000);
        const int next = text.indexOf(QLatin1String("IpcHandler"), start.capturedEnd());
        if (next >= 0 && next < limit)
            limit = next;
        const QRegularExpressionMatch match =
            target.match(text.mid(start.capturedEnd(), limit - start.capturedEnd()));
        if (!match.hasMatch())
            continue;
        details.append(QJsonObject{
            {QStringLiteral("target"), match.captured(1)},
            {QStringLiteral("file"), relative},
            {QStringLiteral("line"),
             text.left(start.capturedStart()).count(QLatin1Char('\n')) + 1},
        });
    }
    return details;
}

QStringList folderSymlinks(const QString &path)
{
    QStringList links;
    QDirIterator it(path, QDir::AllEntries | QDir::NoDotAndDotDot | QDir::Hidden,
                    QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString current = it.next();
        if (current.contains(QStringLiteral("/.git/")))
            continue;
        if (QFileInfo(current).isSymLink())
            links << current;
    }
    return links;
}

QList<Descriptor> scan()
{
    QList<Descriptor> descriptors;
    const QList<QPair<QString, bool>> roots = {{userDir(), false}, {builtinDir(), true}};
    for (const auto &root : roots) {
        const QDir dir(root.first);
        if (!dir.exists())
            continue;
        for (const QString &name : dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot | QDir::Hidden,
                                                 QDir::Name)) {
            if (name.startsWith(QLatin1Char('.')) || name == QLatin1String("builtin"))
                continue;
            const QString path = dir.filePath(name);
            if (!QFileInfo(path + QStringLiteral("/manifest.json")).isFile())
                continue;
            Descriptor descriptor;
            descriptor.dir = path;
            descriptor.builtin = root.second;
            QJsonValue raw;
            QString error;
            readManifest(path, &raw, &error);
            if (!error.isEmpty()) {
                descriptor.error = error;
            } else if (raw.isObject()) {
                descriptor.manifest = raw.toObject();
                descriptor.error = validateManifest(raw, descriptor.builtin).join(QStringLiteral("; "));
                descriptor.ipc = ipcTargetDetails(path, descriptor.manifest);
            } else {
                descriptor.error = QStringLiteral("manifest is not an object");
            }
            descriptors << descriptor;
        }
    }
    return descriptors;
}

bool ipc(const QStringList &arguments, QString *output = nullptr)
{
    QProcess process;
    process.start(QStringLiteral("qs"),
                  QStringList{QStringLiteral("-c"), QStringLiteral("Lerp"),
                              QStringLiteral("ipc"), QStringLiteral("call"),
                              QStringLiteral("plugins")}
                      + arguments);
    if (!process.waitForFinished(4000)) {
        process.kill();
        return false;
    }
    if (output)
        *output = QString::fromUtf8(process.readAllStandardOutput()).trimmed();
    return process.exitCode() == 0;
}

bool configIpc(const QStringList &arguments, QString *output = nullptr)
{
    QProcess process;
    process.start(QStringLiteral("qs"),
                  QStringList{QStringLiteral("-c"), QStringLiteral("Lerp"),
                              QStringLiteral("ipc"), QStringLiteral("call"),
                              QStringLiteral("config")}
                      + arguments);
    if (!process.waitForFinished(6000)) {
        process.kill();
        return false;
    }
    if (output)
        *output = QString::fromUtf8(process.readAllStandardOutput()).trimmed();
    return process.exitCode() == 0;
}

QJsonObject loadConfig()
{
    QFile file(configPath());
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return QJsonDocument::fromJson(file.readAll()).object();
}

QJsonObject currentPlugins()
{
    QString output;
    if (configIpc({QStringLiteral("getSection"), QStringLiteral("plugins")}, &output)
        && !output.isEmpty()) {
        const QJsonDocument document = QJsonDocument::fromJson(output.toUtf8());
        if (document.isObject())
            return document.object();
    }
    return loadConfig().value(QStringLiteral("plugins")).toObject();
}

QStringList stringArray(const QJsonValue &value)
{
    QStringList result;
    for (const QJsonValue &item : value.toArray())
        if (item.isString())
            result << item.toString();
    return result;
}

bool writePlugins(const QJsonObject &plugins)
{
    if (!configIpc({QStringLiteral("patch"), QStringLiteral("plugins"),
                    QString::fromUtf8(QJsonDocument(plugins).toJson(QJsonDocument::Compact))})) {
        err() << "Lerp is not running; start it with lerp-start before changing plugin state\n";
        return false;
    }
    return true;
}

bool isEnabled(const Descriptor &descriptor, const QStringList &enabled,
               const QStringList &disabled)
{
    const QString id = descriptor.manifest.value(QStringLiteral("id")).toString();
    if (!descriptor.error.isEmpty())
        return false;
    if (descriptor.builtin) {
        if (descriptor.manifest.value(QStringLiteral("defaultEnabled")).isBool()
            && !descriptor.manifest.value(QStringLiteral("defaultEnabled")).toBool())
            return enabled.contains(id);
        return !disabled.contains(id);
    }
    return enabled.contains(id);
}

QJsonObject installedPin(const QString &directory)
{
    QFile file(directory + QStringLiteral("/.installed-rev.json"));
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return QJsonDocument::fromJson(file.readAll()).object();
}

void writePin(const QString &directory, const QString &url, const QString &rev)
{
    QJsonObject pin{{QStringLiteral("url"), url}, {QStringLiteral("rev"), rev},
                    {QStringLiteral("at"), qint64(QDateTime::currentSecsSinceEpoch())}};
    QFile file(directory + QStringLiteral("/.installed-rev.json"));
    if (file.open(QIODevice::WriteOnly))
        file.write((jsonPretty(pin) + QLatin1Char('\n')).toUtf8());
}

QString gitHead(const QString &path)
{
    QProcess process;
    process.start(QStringLiteral("git"), {QStringLiteral("-C"), path, QStringLiteral("rev-parse"),
                                           QStringLiteral("HEAD")});
    process.waitForFinished(10000);
    return process.exitCode() == 0 ? QString::fromUtf8(process.readAllStandardOutput()).trimmed()
                                   : QString();
}

QString manifestId(const Descriptor &descriptor)
{
    const QString id = descriptor.manifest.value(QStringLiteral("id")).toString();
    return id.isEmpty() ? descriptor.dir : id;
}

QJsonArray uniqueArray(const QStringList &values)
{
    QJsonArray array;
    QSet<QString> seen;
    for (const QString &value : values)
        if (!seen.contains(value)) {
            seen.insert(value);
            array.append(value);
        }
    return array;
}


QStringList validateDir(const QString &path, bool builtin, bool checkDuplicate,
                        bool checkIpcDuplicate)
{
    QJsonValue raw;
    QString error;
    const QJsonObject manifest = readManifest(path, &raw, &error);
    if (!error.isEmpty())
        return {QStringLiteral("cannot read manifest.json: ") + error};
    QStringList errors = validateManifest(raw, builtin);
    const QJsonObject eps = manifest.value(QStringLiteral("entryPoints")).toObject();
    for (auto it = eps.begin(); it != eps.end(); ++it) {
        const QString entry = it.value().toString();
        if (entry.isEmpty())
            errors << QStringLiteral("entryPoints.%1 must be a non-empty path").arg(it.key());
        else if (!safeRelative(entry))
            errors << QStringLiteral("unsafe entry point path: ") + entry;
        else if (!QFileInfo(path + QLatin1Char('/') + entry).isFile())
            errors << QStringLiteral("entry point not found: entryPoints.%1=%2").arg(it.key(), entry);
    }
    for (const QString &link : folderSymlinks(path))
        errors << QStringLiteral("symlink in plugin folder: ") + QDir(path).relativeFilePath(link);
    const QJsonArray ipcDetails = ipcTargetDetails(path, manifest);
    for (const QJsonValue &value : ipcDetails) {
        const QString target = value.toObject().value(QStringLiteral("target")).toString();
        if (kReservedIpc.contains(target))
            errors << QStringLiteral("ipc target is reserved by the shell: ") + target;
    }
    if (checkDuplicate || checkIpcDuplicate) {
        QSet<QString> mine;
        for (const QJsonValue &value : ipcDetails)
            mine.insert(value.toObject().value(QStringLiteral("target")).toString());
        const QString here = QFileInfo(path).canonicalFilePath();
        const QString id = manifest.value(QStringLiteral("id")).toString();
        const bool hasId = manifest.value(QStringLiteral("id")).isString();
        for (const Descriptor &other : scan()) {
            if (QFileInfo(other.dir).canonicalFilePath() == here)
                continue;
            if (checkIpcDuplicate) {
                QSet<QString> theirs;
                for (const QJsonValue &value : other.ipc)
                    theirs.insert(value.toObject().value(QStringLiteral("target")).toString());
                QSet<QString> overlap = mine & theirs;
                QStringList sorted = overlap.values();
                std::sort(sorted.begin(), sorted.end());
                for (const QString &target : sorted)
                    errors << QStringLiteral("ipc target is already used by %1: %2")
                                  .arg(manifestId(other), target);
            }
            if (checkDuplicate && hasId && other.manifest.value(QStringLiteral("id")).toString() == id)
                errors << QStringLiteral("duplicate plugin id already installed: %1 (%2)")
                              .arg(id, other.dir);
        }
    }
    QStringList unique;
    for (const QString &item : errors)
        if (!unique.contains(item))
            unique << item;
    return unique;
}

bool copyTree(const QString &source, const QString &destination, QString *error)
{
    if (!QDir().mkpath(destination)) {
        *error = QStringLiteral("cannot create ") + destination;
        return false;
    }
    QDirIterator it(source, QDir::Files | QDir::Dirs | QDir::NoDotAndDotDot
                                | QDir::Hidden, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString path = it.next();
        const QString relative = QDir(source).relativeFilePath(path);
        const QString target = destination + QLatin1Char('/') + relative;
        if (QFileInfo(path).isDir()) {
            if (!QDir().mkpath(target)) {
                *error = QStringLiteral("cannot create ") + target;
                return false;
            }
        } else if (!QFile::copy(path, target)) {
            *error = QStringLiteral("cannot copy ") + path;
            return false;
        }
    }
    return true;
}

bool setEnabledState(const QString &id, bool on)
{
    for (const Descriptor &descriptor : scan())
        if (manifestId(descriptor) == id
            && descriptor.manifest.value(QStringLiteral("required")).toBool() && !on) {
            out() << "refused: " << id << " is required by the shell\n";
            return false;
        }
    if (ipc({on ? QStringLiteral("enable") : QStringLiteral("disable"), id})) {
        out() << (on ? "enabled " : "disabled ") << id << '\n';
        return true;
    }
    QJsonObject plugins = currentPlugins();
    QStringList enabled = stringArray(plugins.value(QStringLiteral("enabled")));
    QStringList disabled = stringArray(plugins.value(QStringLiteral("disabled")));
    if (on) {
        if (!enabled.contains(id)) enabled << id;
        disabled.removeAll(id);
    } else {
        if (!disabled.contains(id)) disabled << id;
        enabled.removeAll(id);
    }
    plugins.insert(QStringLiteral("enabled"), uniqueArray(enabled));
    plugins.insert(QStringLiteral("disabled"), uniqueArray(disabled));
    if (!writePlugins(plugins))
        return false;
    out() << (on ? "enabled " : "disabled ") << id
          << " (config only; shell reloads on next start)\n";
    return true;
}

void clonePlacement(const QString &sourceId, const QString &newId)
{
    QJsonObject source;
    QString output;
    if (ipc({QStringLiteral("placements")}, &output)) {
        for (const QJsonValue &value : QJsonDocument::fromJson(output.toUtf8()).array())
            if (value.toObject().value(QStringLiteral("id")).toString() == sourceId) {
                source = value.toObject();
                break;
            }
    }
    QJsonObject plugins = currentPlugins();
    QJsonArray placements = plugins.value(QStringLiteral("placements")).toArray();
    if (source.isEmpty())
        for (const QJsonValue &value : placements)
            if (value.toObject().value(QStringLiteral("id")).toString() == sourceId) {
                source = value.toObject();
                break;
            }
    if (source.isEmpty())
        return;
    const QString section = source.value(QStringLiteral("section")).toString(
        QStringLiteral("right"));
    const int index = int(source.value(QStringLiteral("index")).toDouble());
    if (ipc({QStringLiteral("place"), newId, section, QString::number(index)}))
        return;
    for (const QJsonValue &value : placements)
        if (value.toObject().value(QStringLiteral("id")).toString() == newId)
            return;
    placements.append(QJsonObject{{QStringLiteral("id"), newId},
                                  {QStringLiteral("section"), section},
                                  {QStringLiteral("index"), index}});
    plugins.insert(QStringLiteral("placements"), placements);
    writePlugins(plugins);
}

int pluginAdd(const QString &url, bool enable, bool assumeYes, const QString &rev,
              const QString &expectId)
{
    if (!assumeYes) {
        out() << "Plugins are unsandboxed QML that runs inside the shell with your user rights.\n";
        out() << "Source: " << url << '\n';
        out() << "Continue? [y/N] ";
        out().flush();
        QTextStream input(stdin);
        const QString answer = input.readLine().trimmed().toLower();
        if (answer != QLatin1String("y") && answer != QLatin1String("yes")) {
            out() << "aborted\n";
            return 1;
        }
    }
    const QString staging = userDir() + QStringLiteral("/.staging");
    QDir(staging).removeRecursively();
    QDir().mkpath(staging);
    const auto abort = [&staging](const QString &message) {
        QDir(staging).removeRecursively();
        out() << message << '\n';
        return 1;
    };
    const QString target = staging + QStringLiteral("/clone");
    QProcess clone;
    clone.start(QStringLiteral("git"), {QStringLiteral("clone"), QStringLiteral("--depth"),
                                        QStringLiteral("1"), url, target});
    clone.waitForFinished(-1);
    if (clone.exitCode() != 0)
        return abort(QString::fromUtf8(clone.readAllStandardError()).trimmed());
    if (!rev.isEmpty()) {
        QProcess fetch;
        fetch.start(QStringLiteral("git"), {QStringLiteral("-C"), target, QStringLiteral("fetch"),
                                            QStringLiteral("--depth"), QStringLiteral("1"),
                                            QStringLiteral("origin"), rev});
        fetch.waitForFinished(-1);
        if (fetch.exitCode() != 0)
            return abort(QString::fromUtf8(fetch.readAllStandardError()).trimmed());
        QProcess checkout;
        checkout.start(QStringLiteral("git"), {QStringLiteral("-C"), target,
                                               QStringLiteral("checkout"), QStringLiteral("--detach"),
                                               QStringLiteral("FETCH_HEAD")});
        checkout.waitForFinished(-1);
        if (checkout.exitCode() != 0)
            return abort(QString::fromUtf8(checkout.readAllStandardError()).trimmed());
    }
    QJsonValue raw;
    QString error;
    const QJsonObject manifest = readManifest(target, &raw, &error);
    if (!error.isEmpty())
        return abort(QStringLiteral("not a plugin (manifest.json): ") + error);
    QStringList caps;
    for (const QJsonValue &cap : manifest.value(QStringLiteral("capabilities")).toArray())
        if (cap.isString()) caps << cap.toString();
    out() << "Requested capabilities: "
          << (caps.isEmpty() ? QStringLiteral("none") : caps.join(QStringLiteral(", "))) << '\n';
    out() << "Capabilities are declarations, not a sandbox; review the repository before enabling.\n";
    const QStringList errors = validateDir(target, false, true, false);
    if (!errors.isEmpty())
        return abort(QStringLiteral("invalid:\n  ") + errors.join(QStringLiteral("\n  ")));
    const QString id = manifest.value(QStringLiteral("id")).toString();
    if (!expectId.isEmpty() && id != expectId)
        return abort(QStringLiteral("manifest id %1 does not match the expected id %2; nothing installed")
                         .arg(id, expectId));
    const QString destination = userDir() + QLatin1Char('/') + id;
    if (QFileInfo::exists(destination))
        return abort(QStringLiteral("already installed: ") + id);
    QDir().mkpath(userDir());
    QString copyError;
    if (!copyTree(target, destination, &copyError))
        return abort(copyError);
    QDir(staging).removeRecursively();
    const QString head = gitHead(destination);
    writePin(destination, url, rev.isEmpty() ? head : rev);
    out() << "installed " << id << " -> " << destination;
    if (!head.isEmpty())
        out() << " @" << (rev.isEmpty() ? head : rev).left(12);
    out() << '\n';
    if (enable)
        setEnabledState(id, true);
    return 0;
}

int pluginRemove(const QString &id)
{
    if (id.isEmpty() || id == QLatin1String(".") || id == QLatin1String("..")
        || QFileInfo(id).fileName() != id || id.contains(QLatin1Char('\\'))) {
        out() << "invalid plugin directory name: " << quoteValue(QJsonValue(id)) << '\n';
        return 1;
    }
    const QString directory = userDir() + QLatin1Char('/') + id;
    if (QFileInfo(directory).isSymLink() || !QFileInfo(directory).isDir()) {
        out() << "not a user plugin: " << id << '\n';
        return 1;
    }
    QJsonValue raw;
    QString error;
    const QJsonObject manifest = readManifest(directory, &raw, &error);
    setEnabledState(id, false);
    if (manifest.value(QStringLiteral("clonedFrom")).isString()
        && manifest.value(QStringLiteral("cloneRestoresSource")).toBool()) {
        const QString source = manifest.value(QStringLiteral("clonedFrom")).toString();
        setEnabledState(source, true);
        out() << "restored " << source << '\n';
    }
    if (QFileInfo(directory + QStringLiteral("/.git")).isDir()) {
        QDir(directory).removeRecursively();
        out() << "removed " << id << '\n';
    } else {
        const QString backup = userDir() + QStringLiteral("/.") + id
            + QStringLiteral(".removed-")
            + QDateTime::currentDateTimeUtc().toString(QStringLiteral("yyyyMMdd-HHmmss"));
        QDir().rename(directory, backup);
        out() << "moved to " << backup << '\n';
    }
    return 0;
}

int pluginClone(const QString &sourceId)
{
    Descriptor source;
    bool found = false;
    for (const Descriptor &descriptor : scan())
        if (manifestId(descriptor) == sourceId) {
            if (!descriptor.builtin) {
                out() << "not a built-in plugin: " << sourceId << '\n';
                return 1;
            }
            source = descriptor;
            found = true;
            break;
        }
    if (!found) {
        out() << "no built-in plugin " << sourceId << '\n';
        return 1;
    }
    const QJsonObject plugins = currentPlugins();
    const QStringList enabled = stringArray(plugins.value(QStringLiteral("enabled")));
    const QStringList disabled = stringArray(plugins.value(QStringLiteral("disabled")));
    const bool sourceEnabled = isEnabled(source, enabled, disabled);
    const QString user = qEnvironmentVariable("USER").isEmpty()
        ? QStringLiteral("user") : qEnvironmentVariable("USER");
    const QString shortName = sourceId.split(QLatin1Char('.')).last();
    const QString newId = slugify(user, QStringLiteral("user")) + QLatin1Char('.')
        + slugify(shortName, QStringLiteral("user"));
    const QString destination = userDir() + QLatin1Char('/') + newId;
    if (QFileInfo::exists(destination)) {
        out() << "already exists: " << destination << '\n';
        return 1;
    }
    QDir().mkpath(userDir());
    QString error;
    if (!copyTree(source.dir, destination, &error)) {
        out() << error << '\n';
        return 1;
    }
    const QString manifestPath = destination + QStringLiteral("/manifest.json");
    QJsonValue raw;
    QJsonObject manifest = readManifest(destination, &raw, &error);
    manifest.insert(QStringLiteral("id"), newId);
    manifest.insert(QStringLiteral("name"),
                    manifest.value(QStringLiteral("name")).toString(shortName)
                        + QStringLiteral(" (my copy)"));
    manifest.insert(QStringLiteral("defaultEnabled"), true);
    manifest.insert(QStringLiteral("clonedFrom"), sourceId);
    if (sourceEnabled)
        manifest.insert(QStringLiteral("cloneRestoresSource"), true);
    QFile file(manifestPath);
    if (file.open(QIODevice::WriteOnly))
        file.write((jsonPretty(manifest) + QLatin1Char('\n')).toUtf8());
    out() << "cloned " << sourceId << " -> " << newId << '\n';
    setEnabledState(newId, true);
    clonePlacement(sourceId, newId);
    if (sourceEnabled) {
        setEnabledState(sourceId, false);
        out() << "disabled " << sourceId << " (now provided by " << newId << ")\n";
    }
    return 0;
}

int pluginUpdate(const QString &id, const QString &rev)
{
    int code = 0;
    bool any = false;
    for (const Descriptor &descriptor : scan()) {
        if (descriptor.builtin || QFileInfo(descriptor.dir).isSymLink()
            || !QFileInfo(descriptor.dir + QStringLiteral("/.git")).isDir())
            continue;
        const QString pluginId = manifestId(descriptor);
        if (!id.isEmpty() && pluginId != id)
            continue;
        any = true;
        QProcess status;
        status.start(QStringLiteral("git"), {QStringLiteral("-C"), descriptor.dir,
                                              QStringLiteral("status"), QStringLiteral("--porcelain"),
                                              QStringLiteral("--untracked-files=no")});
        status.waitForFinished(-1);
        if (status.exitCode() != 0
            || !QString::fromUtf8(status.readAllStandardOutput()).trimmed().isEmpty()) {
            out() << pluginId << ": update skipped (working tree is dirty or unreadable)\n";
            code = 1;
            continue;
        }
        const QString before = gitHead(descriptor.dir);
        QProcess update;
        if (!rev.isEmpty()) {
            update.start(QStringLiteral("git"), {QStringLiteral("-C"), descriptor.dir,
                                                  QStringLiteral("fetch"), QStringLiteral("origin"), rev});
            update.waitForFinished(-1);
            if (update.exitCode() == 0) {
                update.start(QStringLiteral("git"), {QStringLiteral("-C"), descriptor.dir,
                                                      QStringLiteral("checkout"), QStringLiteral("--detach"),
                                                      QStringLiteral("FETCH_HEAD")});
                update.waitForFinished(-1);
            }
        } else {
            update.start(QStringLiteral("git"), {QStringLiteral("-C"), descriptor.dir,
                                                  QStringLiteral("pull"), QStringLiteral("--ff-only")});
            update.waitForFinished(-1);
        }
        if (update.exitCode() != 0) {
            out() << pluginId << ": " << QString::fromUtf8(update.readAllStandardError()).trimmed() << '\n';
            code = 1;
            continue;
        }
        const QStringList errors = validateDir(descriptor.dir, false, false, false);
        if (!errors.isEmpty()) {
            QProcess reset;
            reset.start(QStringLiteral("git"), {QStringLiteral("-C"), descriptor.dir,
                                                 QStringLiteral("reset"), QStringLiteral("--hard"), before});
            reset.waitForFinished(-1);
            out() << pluginId << ": rolled back (" << errors.join(QStringLiteral("; ")) << ")\n";
            code = 1;
            continue;
        }
        const QJsonObject pin = installedPin(descriptor.dir);
        const QString head = gitHead(descriptor.dir);
        writePin(descriptor.dir, pin.value(QStringLiteral("url")).toString(),
                 rev.isEmpty() ? head : rev);
        out() << "updated " << pluginId;
        if (!head.isEmpty())
            out() << " @" << (rev.isEmpty() ? head : rev).left(12);
        out() << '\n';
    }
    if (!any) {
        out() << "no git-managed plugins\n";
        return 1;
    }
    return code;
}

} // namespace

int pluginMain(const QStringList &arguments)
{
    if (arguments.isEmpty()) {
        err() << "usage: lerp-plugin list|enable|disable|validate|add|update|remove|clone|doctor\n";
        return 2;
    }
    const QString command = arguments.first();
    const QStringList rest = arguments.mid(1);
    if (command == QLatin1String("list")) {
        const bool json = rest.contains(QStringLiteral("--json"));
        const QJsonObject plugins = currentPlugins();
        const QStringList enabled = stringArray(plugins.value(QStringLiteral("enabled")));
        const QStringList disabled = stringArray(plugins.value(QStringLiteral("disabled")));
        QJsonArray rows;
        for (const Descriptor &descriptor : scan()) {
            const QJsonObject m = descriptor.manifest;
            const QJsonObject pin = installedPin(descriptor.dir);
            QJsonObject row{
                {QStringLiteral("id"), m.value(QStringLiteral("id")).toString().isEmpty()
                     ? descriptor.dir : m.value(QStringLiteral("id"))},
                {QStringLiteral("name"), m.value(QStringLiteral("name")).toString().isEmpty()
                     ? QStringLiteral("?") : m.value(QStringLiteral("name"))},
                {QStringLiteral("version"), m.value(QStringLiteral("version"))},
                {QStringLiteral("builtin"), descriptor.builtin},
                {QStringLiteral("enabled"), isEnabled(descriptor, enabled, disabled)},
                {QStringLiteral("error"), descriptor.error},
                {QStringLiteral("required"), m.value(QStringLiteral("required")).toBool()},
                {QStringLiteral("git"), QFileInfo(descriptor.dir + QStringLiteral("/.git")).isDir()},
                {QStringLiteral("rev"), pin.value(QStringLiteral("rev"))},
            };
            rows.append(row);
        }
        if (json) {
            out() << jsonPretty(rows) << '\n';
            return 0;
        }
        for (const QJsonValue &value : rows) {
            const QJsonObject row = value.toObject();
            const QString state = row.value(QStringLiteral("enabled")).toBool()
                ? QStringLiteral("on ") : QStringLiteral("off");
            const QString flags = row.value(QStringLiteral("builtin")).toBool()
                ? QStringLiteral("built-in") : QStringLiteral("user");
            out() << state << "  "
                  << row.value(QStringLiteral("id")).toString().leftJustified(28, QLatin1Char(' '))
                  << " v"
                  << row.value(QStringLiteral("version")).toString().leftJustified(8, QLatin1Char(' '))
                  << " " << flags.leftJustified(9, QLatin1Char(' ')) << " "
                  << row.value(QStringLiteral("name")).toString();
            if (!row.value(QStringLiteral("error")).toString().isEmpty())
                out() << "  [error: " << row.value(QStringLiteral("error")).toString() << "]";
            out() << '\n';
        }
        return 0;
    }
    if (command == QLatin1String("enable") || command == QLatin1String("disable")) {
        if (rest.isEmpty()) {
            err() << "usage: lerp-plugin " << command << " <id>\n";
            return 2;
        }
        return setEnabledState(rest.first(), command == QLatin1String("enable")) ? 0 : 1;
    }
    if (command == QLatin1String("validate")) {
        if (rest.isEmpty()) {
            err() << "usage: lerp-plugin validate <dir>\n";
            return 2;
        }
        const QString path = QFileInfo(rest.first()).absoluteFilePath();
        QJsonValue raw;
        QString error;
        const QJsonObject manifest = readManifest(path, &raw, &error);
        if (!error.isEmpty()) {
            out() << "invalid: " << error << '\n';
            return 1;
        }
        const QString builtinPath = QFileInfo(builtinDir()).absoluteFilePath();
        const bool builtin = QFileInfo(path).absoluteFilePath().startsWith(builtinPath + QLatin1Char('/'));
        const QStringList errors = validateDir(path, builtin, false, true);
        if (!errors.isEmpty()) {
            out() << "invalid:\n  " << errors.join(QStringLiteral("\n  ")) << '\n';
            return 1;
        }
        out() << "ok: " << manifest.value(QStringLiteral("id")).toString() << " "
              << manifest.value(QStringLiteral("version")).toString() << '\n';
        return 0;
    }
    if (command == QLatin1String("add")) {
        QString url;
        QString rev;
        QString expectId;
        bool enable = false;
        bool yes = false;
        for (int i = 0; i < rest.size(); ++i) {
            const QString &argument = rest.at(i);
            if (argument == QLatin1String("--enable")) enable = true;
            else if (argument == QLatin1String("--yes")) yes = true;
            else if (argument == QLatin1String("--rev") || argument == QLatin1String("--expect-id")) {
                if (i + 1 >= rest.size()) {
                    err() << "lerp-plugin: " << argument << (argument == QLatin1String("--expect-id") ? " needs an id" : " needs a revision") << '\n';
                    return 2;
                }
                if (argument == QLatin1String("--rev"))
                    rev = rest.at(++i);
                else
                    expectId = rest.at(++i);
            }
            else if (!argument.startsWith(QLatin1Char('-')) && url.isEmpty()) url = argument;
        }
        if (url.isEmpty()) {
            err() << "usage: lerp-plugin add <git-url> [--enable] [--yes] [--rev REV] [--expect-id ID]\n";
            return 2;
        }
        return pluginAdd(url, enable, yes, rev, expectId);
    }
    if (command == QLatin1String("remove")) {
        if (rest.isEmpty()) {
            err() << "usage: lerp-plugin remove <id>\n";
            return 2;
        }
        return pluginRemove(rest.first());
    }
    if (command == QLatin1String("clone")) {
        if (rest.isEmpty()) {
            err() << "usage: lerp-plugin clone <built-in-id>\n";
            return 2;
        }
        return pluginClone(rest.first());
    }
    if (command == QLatin1String("update")) {
        QString id;
        QString rev;
        for (int i = 0; i < rest.size(); ++i) {
            const QString &argument = rest.at(i);
            if (i + 1 < rest.size() && argument == QLatin1String("--rev")) rev = rest.at(++i);
            else if (!argument.startsWith(QLatin1Char('-'))) id = argument;
        }
        return pluginUpdate(id, rev);
    }
    if (command == QLatin1String("doctor")) {
        const QJsonObject plugins = currentPlugins();
        const QStringList enabled = stringArray(plugins.value(QStringLiteral("enabled")));
        const QStringList disabled = stringArray(plugins.value(QStringLiteral("disabled")));
        out() << "config:  " << configPath() << '\n';
        out() << "user:    " << userDir() << '\n';
        out() << "builtin: " << builtinDir() << '\n';
        out() << "inotifywait: " << (QStandardPaths::findExecutable(QStringLiteral("inotifywait")).isEmpty()
                                        ? QStringLiteral("no (install inotify-tools for hot reload)")
                                        : QStringLiteral("yes")) << '\n';
        int collisions = 0;
        QHash<QString, QStringList> owners;
        const QList<Descriptor> descriptors = scan();
        for (const Descriptor &descriptor : descriptors)
            for (const QJsonValue &detail : descriptor.ipc)
                owners[detail.toObject().value(QStringLiteral("target")).toString()] << manifestId(descriptor);
        for (const Descriptor &descriptor : descriptors) {
            const QString id = manifestId(descriptor);
            out() << "\n" << id << '\n';
            out() << "  dir:     " << descriptor.dir << '\n';
            out() << "  version: " << quoteValue(descriptor.manifest.value(QStringLiteral("version")))
                  << "  api " << quoteValue(descriptor.manifest.value(QStringLiteral("apiVersion"))) << '\n';
            QStringList kinds;
            for (const QJsonValue &kind : descriptor.manifest.value(QStringLiteral("kinds")).toArray())
                if (kind.isString()) kinds << kind.toString();
            out() << "  kinds:   " << kinds.join(QStringLiteral(", ")) << '\n';
            out() << "  state:   " << (isEnabled(descriptor, enabled, disabled)
                                          ? QStringLiteral("enabled") : QStringLiteral("disabled")) << '\n';
            if (!descriptor.error.isEmpty())
                out() << "  error:   " << descriptor.error << '\n';
            QSet<QString> targets;
            for (const QJsonValue &detail : descriptor.ipc)
                targets.insert(detail.toObject().value(QStringLiteral("target")).toString());
            if (!targets.isEmpty()) {
                QStringList sorted = targets.values();
                std::sort(sorted.begin(), sorted.end());
                out() << "  ipc:     " << sorted.join(QStringLiteral(", ")) << '\n';
            }
            for (const QJsonValue &detailValue : descriptor.ipc) {
                const QJsonObject detail = detailValue.toObject();
                const QString target = detail.value(QStringLiteral("target")).toString();
                if (kReservedIpc.contains(target)) {
                    ++collisions;
                    out() << QStringLiteral("  ipc collision: target %1 is reserved by the shell (%2:%3)\n")
                                 .arg(target, detail.value(QStringLiteral("file")).toString())
                                 .arg(detail.value(QStringLiteral("line")).toInt());
                }
                QStringList others = owners.value(target);
                others.removeAll(id);
                if (!others.isEmpty()) {
                    ++collisions;
                    std::sort(others.begin(), others.end());
                    others.removeDuplicates();
                    out() << QStringLiteral("  ipc collision: target %1 is also declared by %2\n")
                                 .arg(target, others.join(QStringLiteral(", ")));
                }
            }
        }
        if (collisions)
            out() << "\nipc: " << collisions << " target collision warning(s); Quickshell targets are one global namespace\n";
        else
            out() << "\nipc: no target collisions\n";
        return 0;
    }
    err() << "lerp-plugin: unknown command: " << command << '\n';
    return 2;
}

namespace {

QJsonObject diagnostic(const QString &path, int line, const QString &code,
                       const QString &message, const QJsonObject &extra = {})
{
    QJsonObject item{
        {QStringLiteral("severity"), QStringLiteral("error")},
        {QStringLiteral("file"), path},
        {QStringLiteral("line"), line},
        {QStringLiteral("column"), 1},
        {QStringLiteral("code"), code},
        {QStringLiteral("message"), message},
    };
    for (auto it = extra.begin(); it != extra.end(); ++it)
        item.insert(it.key(), it.value());
    return item;
}

QList<QPair<int, QString>> codeLines(const QString &text)
{
    QList<QPair<int, QString>> result;
    const QStringList lines = maskQml(text).split(QLatin1Char('\n'));
    result.reserve(lines.size());
    for (int i = 0; i < lines.size(); ++i)
        result.append({i + 1, lines.at(i)});
    return result;
}

bool underPath(const QString &path, const QString &root)
{
    const QString absolute = QFileInfo(path).canonicalFilePath();
    const QString base = QFileInfo(root).canonicalFilePath();
    return absolute == base || absolute.startsWith(base + QLatin1Char('/'));
}

QSet<QString> capabilityFor(const QString &ref, QString *display)
{
    static const QHash<QString, QSet<QString>> modules = {
        {QStringLiteral("Quickshell.Io"),
         {QStringLiteral("exec"), QStringLiteral("files"), QStringLiteral("network"),
          QStringLiteral("clipboard"), QStringLiteral("ipc")}},
        {QStringLiteral("Quickshell.Hyprland"), {QStringLiteral("hyprland")}},
        {QStringLiteral("Quickshell.Wayland"), {QStringLiteral("capture")}},
        {QStringLiteral("Quickshell.execDetached"), {QStringLiteral("exec")}},
    };
    static const QHash<QString, QString> services = {
        {QStringLiteral("Audio"), QStringLiteral("audio")},
        {QStringLiteral("Pipewire"), QStringLiteral("audio")},
        {QStringLiteral("Mpris"), QStringLiteral("audio")},
        {QStringLiteral("Media"), QStringLiteral("audio")},
        {QStringLiteral("Bluetooth"), QStringLiteral("bluetooth")},
        {QStringLiteral("Power"), QStringLiteral("power")},
        {QStringLiteral("UPower"), QStringLiteral("power")},
        {QStringLiteral("Battery"), QStringLiteral("power")},
        {QStringLiteral("Idle"), QStringLiteral("power")},
        {QStringLiteral("Logind"), QStringLiteral("power")},
        {QStringLiteral("Notifications"), QStringLiteral("notifications")},
        {QStringLiteral("Network"), QStringLiteral("network")},
        {QStringLiteral("NetworkManager"), QStringLiteral("network")},
        {QStringLiteral("Clipboard"), QStringLiteral("clipboard")},
        {QStringLiteral("Hyprland"), QStringLiteral("hyprland")},
    };
    if (ref == QLatin1String("Quickshell.execDetached")
        || ref.startsWith(QLatin1String("Quickshell.execDetached."))) {
        *display = QStringLiteral("Quickshell.execDetached");
        return modules.value(QStringLiteral("Quickshell.execDetached"));
    }
    const QStringList parts = ref.split(QLatin1Char('.'));
    if (parts.size() >= 3 && parts.at(1) == QLatin1String("Services")) {
        const QString service = parts.at(2);
        *display = QStringLiteral("Quickshell.Services.") + service;
        const QSet<QString> never = {QStringLiteral("Pam"), QStringLiteral("Secret"),
                                     QStringLiteral("Secrets"), QStringLiteral("Polkit"),
                                     QStringLiteral("Keyring")};
        if (never.contains(service))
            return {};
        if (services.contains(service))
            return {services.value(service)};
        QSet<QString> all; for (const QString &c : kCapabilities) all.insert(c); return all;
    }
    for (const QString &module : {QStringLiteral("Quickshell.Io"),
                                  QStringLiteral("Quickshell.Hyprland"),
                                  QStringLiteral("Quickshell.Wayland")}) {
        if (ref == module || ref.startsWith(module + QLatin1Char('.'))) {
            *display = module;
            return modules.value(module);
        }
    }
    if (ref == QLatin1String("Quickshell.Services")) {
        *display = ref;
        QSet<QString> all; for (const QString &c : kCapabilities) all.insert(c); return all;
    }
    display->clear();
    return {};
}

QList<QJsonObject> lintPlugin(const QString &directory, bool builtin, QJsonObject *info)
{
    QList<QJsonObject> diagnostics;
    const QString manifestPath = directory + QStringLiteral("/manifest.json");
    QJsonValue raw;
    QString error;
    readManifest(directory, &raw, &error);
    if (!error.isEmpty()) {
        diagnostics << diagnostic(manifestPath, 1, QStringLiteral("manifest"),
                                  QStringLiteral("cannot read manifest.json: ") + error);
        *info = QJsonObject{{QStringLiteral("dir"), directory},
                            {QStringLiteral("builtin"), builtin},
                            {QStringLiteral("id"), QJsonValue(QJsonValue::Null)},
                            {QStringLiteral("version"), QJsonValue(QJsonValue::Null)},
                            {QStringLiteral("manifestOk"), false},
                            {QStringLiteral("ipc"), QJsonArray()}};
        return diagnostics;
    }
    const QJsonObject manifest = raw.toObject();
    const QStringList errors = validateManifest(raw, builtin);
    for (const QString &item : errors)
        diagnostics << diagnostic(manifestPath, 1, QStringLiteral("manifest"), item);
    const QJsonObject entryPoints = manifest.value(QStringLiteral("entryPoints")).toObject();
    for (auto it = entryPoints.begin(); it != entryPoints.end(); ++it) {
        const QString relative = it.value().toString();
        if (relative.isEmpty() || !safeRelative(relative))
            continue;
        const QString target = directory + QLatin1Char('/') + relative;
        const QString label = QStringLiteral("entryPoints.%1=%2").arg(it.key(), relative);
        QString current = directory;
        bool symlink = false;
        for (const QString &part : relative.split(QLatin1Char('/'))) {
            current += QLatin1Char('/') + part;
            if (QFileInfo(current).isSymLink())
                symlink = true;
        }
        if (!QFileInfo::exists(target))
            diagnostics << diagnostic(manifestPath, 1, QStringLiteral("entry-missing"),
                                      QStringLiteral("entry point not found: ") + label);
        else if (symlink)
            diagnostics << diagnostic(manifestPath, 1, QStringLiteral("entry-symlink"),
                                      QStringLiteral("entry point path contains a symlink: ") + label);
        else if (!QFileInfo(target).isFile())
            diagnostics << diagnostic(manifestPath, 1, QStringLiteral("entry-not-file"),
                                      QStringLiteral("entry point is not a regular file: ") + label);
        else if (!underPath(target, directory))
            diagnostics << diagnostic(manifestPath, 1, QStringLiteral("entry-escape"),
                                      QStringLiteral("entry point escapes the plugin folder: ") + label);
    }
    for (const QString &link : folderSymlinks(directory))
        diagnostics << diagnostic(link, 1, QStringLiteral("symlink"),
                                  QStringLiteral("symlink in plugin folder: ")
                                      + QDir(directory).relativeFilePath(link));

    QStringList capabilities;
    for (const QJsonValue &value : manifest.value(QStringLiteral("capabilities")).toArray())
        if (value.isString())
            capabilities << value.toString();
    static const QRegularExpression refRe(
        QStringLiteral("\\bQuickshell(?:\\.[A-Za-z_][A-Za-z0-9_]*)+"));
    QStringList paths;
    QDirIterator it(directory, {QStringLiteral("*.qml"), QStringLiteral("*.js")},
                    QDir::Files | QDir::Hidden, QDirIterator::Subdirectories);
    while (it.hasNext()) {
        const QString path = it.next();
        if (path.contains(QStringLiteral("/.git/"))
            || path.contains(QStringLiteral("/node_modules/"))
            || path.contains(QStringLiteral("/__pycache__/")))
            continue;
        paths << path;
    }
    std::sort(paths.begin(), paths.end());
    for (const QString &path : paths) {
        QFile file(path);
        if (!file.open(QIODevice::ReadOnly)) {
            diagnostics << diagnostic(path, 1, QStringLiteral("read-error"),
                                      QStringLiteral("cannot read file: ") + file.errorString());
            continue;
        }
        const QString text = QString::fromUtf8(file.readAll());
        for (const auto &line : codeLines(text)) {
            QSet<QString> refs;
            auto matches = refRe.globalMatch(line.second);
            while (matches.hasNext())
                refs.insert(matches.next().captured(0));
            QStringList sorted = refs.values();
            std::sort(sorted.begin(), sorted.end());
            for (const QString &ref : sorted) {
                QString display;
                const QSet<QString> required = capabilityFor(ref, &display);
                if (display.isEmpty())
                    continue;
                if (required.isEmpty()) {
                    diagnostics << diagnostic(path, line.first, QStringLiteral("capability"),
                        QStringLiteral("imports %1; authentication/secret services are not "
                                       "exposed to plugins; remove this import").arg(display),
                        QJsonObject{{QStringLiteral("ref"), display},
                                    {QStringLiteral("required"), QJsonArray()},
                                    {QStringLiteral("declared"), QJsonArray::fromStringList(capabilities)}});
                    continue;
                }
                bool satisfied = false;
                for (const QString &capability : required)
                    if (capabilities.contains(capability))
                        satisfied = true;
                if (satisfied)
                    continue;
                QStringList assistants;
                for (const QString &candidate : kCapabilities)
                    if (required.contains(candidate))
                        assistants << candidate;
                const QString hint = assistants.isEmpty()
                    ? required.values().first() : assistants.first();
                QString message = QStringLiteral("imports %1; add capability %2 or avoid this import")
                                      .arg(display, hint);
                if (assistants.size() > 1)
                    message += QStringLiteral(" (alternatives: ")
                        + assistants.mid(1).join(QStringLiteral(", ")) + QLatin1Char(')');
                diagnostics << diagnostic(path, line.first, QStringLiteral("capability"), message,
                    QJsonObject{{QStringLiteral("ref"), display},
                                {QStringLiteral("capability"), hint},
                                {QStringLiteral("required"), QJsonArray::fromStringList(required.values())},
                                {QStringLiteral("declared"), QJsonArray::fromStringList(capabilities)}});
            }
        }
    }
    const QJsonArray ipc = ipcTargetDetails(directory, manifest);
    *info = QJsonObject{
        {QStringLiteral("dir"), directory},
        {QStringLiteral("builtin"), builtin},
        {QStringLiteral("id"), manifest.value(QStringLiteral("id")).isString()
             ? manifest.value(QStringLiteral("id")) : QJsonValue(QJsonValue::Null)},
        {QStringLiteral("version"), manifest.value(QStringLiteral("version")).isString()
             ? manifest.value(QStringLiteral("version")) : QJsonValue(QJsonValue::Null)},
        {QStringLiteral("manifestOk"), errors.isEmpty()},
        {QStringLiteral("ipc"), ipc},
    };
    return diagnostics;
}

} // namespace

int pluginLintMain(const QStringList &arguments)
{
    QString builtinRoot = shellDir() + QStringLiteral("/plugins/builtin");
    QString userRoot = userDir();
    bool json = false;
    QStringList dirs;
    for (int i = 0; i < arguments.size(); ++i) {
        const QString &argument = arguments.at(i);
        if (argument == QLatin1String("--json")) json = true;
        else if (i + 1 < arguments.size() && argument == QLatin1String("--builtin-dir"))
            builtinRoot = arguments.at(++i);
        else if (i + 1 < arguments.size() && argument == QLatin1String("--user-dir"))
            userRoot = arguments.at(++i);
        else if (!argument.startsWith(QLatin1Char('-')))
            dirs << argument;
    }
    QList<QPair<QString, bool>> targets;
    if (!dirs.isEmpty()) {
        for (const QString &dir : dirs)
            targets.append({QFileInfo(dir).absoluteFilePath(), underPath(dir, builtinRoot)});
    } else {
        for (const auto &root : {qMakePair(builtinRoot, true), qMakePair(userRoot, false)}) {
            const QDir dir(root.first);
            if (!dir.exists())
                continue;
            for (const QString &name : dir.entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name)) {
                if (name.startsWith(QLatin1Char('.')) || name == QLatin1String("builtin")
                    || name == QLatin1String("node_modules"))
                    continue;
                const QString path = dir.filePath(name);
                if (QFileInfo(path + QStringLiteral("/manifest.json")).isFile())
                    targets.append({path, root.second});
            }
        }
    }
    QList<QJsonObject> diagnostics;
    QJsonArray plugins;
    for (const auto &target : targets) {
        QJsonObject info;
        diagnostics += lintPlugin(target.first, target.second, &info);
        plugins.append(info);
    }
    QHash<QString, QList<QPair<QJsonObject, QJsonObject>>> owners;
    for (const QJsonValue &infoValue : plugins) {
        const QJsonObject info = infoValue.toObject();
        for (const QJsonValue &detail : info.value(QStringLiteral("ipc")).toArray())
            owners[detail.toObject().value(QStringLiteral("target")).toString()]
                << qMakePair(info, detail.toObject());
    }
    QStringList targetsSorted = owners.keys();
    std::sort(targetsSorted.begin(), targetsSorted.end());
    for (const QString &target : targetsSorted) {
        const auto entries = owners.value(target);
        QStringList ids;
        for (const auto &entry : entries) {
            const QString id = entry.first.value(QStringLiteral("id")).toString();
            ids << (id.isEmpty() ? entry.first.value(QStringLiteral("dir")).toString() : id);
        }
        ids.removeDuplicates();
        std::sort(ids.begin(), ids.end());
        if (kReservedIpc.contains(target)) {
            for (const auto &entry : entries) {
                const QJsonObject detail = entry.second;
                diagnostics << diagnostic(
                    entry.first.value(QStringLiteral("dir")).toString() + QLatin1Char('/')
                        + detail.value(QStringLiteral("file")).toString(),
                    detail.value(QStringLiteral("line")).toInt(),
                    QStringLiteral("ipc-reserved"),
                    QStringLiteral("ipc target %1 is reserved by the shell; choose a "
                                   "plugin-specific target").arg(target),
                    QJsonObject{{QStringLiteral("target"), target}});
            }
        }
        if (ids.size() > 1) {
            for (const auto &entry : entries) {
                const QJsonObject detail = entry.second;
                const QString owner = entry.first.value(QStringLiteral("id")).toString().isEmpty()
                    ? entry.first.value(QStringLiteral("dir")).toString()
                    : entry.first.value(QStringLiteral("id")).toString();
                QStringList others;
                for (const QString &id : ids)
                    if (id != owner) others << id;
                diagnostics << diagnostic(
                    entry.first.value(QStringLiteral("dir")).toString() + QLatin1Char('/')
                        + detail.value(QStringLiteral("file")).toString(),
                    detail.value(QStringLiteral("line")).toInt(),
                    QStringLiteral("ipc-collision"),
                    QStringLiteral("ipc target %1 is also declared by %2; Quickshell targets "
                                   "share one global namespace").arg(target, others.join(QStringLiteral(", "))),
                    QJsonObject{{QStringLiteral("target"), target},
                                {QStringLiteral("owners"), QJsonArray::fromStringList(ids)}});
            }
        }
    }
    int errors = 0;
    for (const QJsonObject &item : diagnostics)
        if (item.value(QStringLiteral("severity")).toString() == QLatin1String("error"))
            ++errors;
    QJsonObject result{
        {QStringLiteral("ok"), errors == 0},
        {QStringLiteral("roots"), QJsonObject{
             {QStringLiteral("builtin"), builtinRoot},
             {QStringLiteral("user"), dirs.isEmpty() ? QJsonValue(userRoot)
                                                        : QJsonValue(QJsonValue::Null)}}},
        {QStringLiteral("plugins"), plugins},
        {QStringLiteral("diagnostics"), QJsonArray::fromVariantList(
             [&diagnostics]() { QVariantList list; for (const QJsonObject &d : diagnostics) list << d.toVariantMap(); return list; }())},
        {QStringLiteral("summary"), QJsonObject{
             {QStringLiteral("plugins"), plugins.size()},
             {QStringLiteral("errors"), errors},
             {QStringLiteral("warnings"), diagnostics.size() - errors}}},
    };
    if (json) {
        out() << jsonPretty(result) << '\n';
    } else {
        for (const QJsonObject &item : diagnostics)
            out() << item.value(QStringLiteral("file")).toString() << ':'
                  << item.value(QStringLiteral("line")).toInt() << ": "
                  << item.value(QStringLiteral("message")).toString() << '\n';
        if (!diagnostics.isEmpty())
            out() << "plugin-lint: " << errors << " error(s) in " << plugins.size()
                  << " plugin(s)\n";
        else
            out() << "plugin-lint: ok (" << plugins.size() << " plugin(s))\n";
    }
    return errors == 0 ? 0 : 1;
}


