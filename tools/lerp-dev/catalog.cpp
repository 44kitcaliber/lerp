#include "catalog.h"

#include "io.h"
#include "jsonutil.h"
#include "manifest.h"
#include "util.h"

#include <QDateTime>
#include <QDir>
#include <QEventLoop>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkAccessManager>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QProcess>
#include <QRegularExpression>
#include <QSet>
#include <QStandardPaths>
#include <QTextStream>

#include <algorithm>

namespace {

constexpr int kIndexSchema = 1;
constexpr int kCacheSchema = 1;

struct CatalogError {
    QString message;
};
[[noreturn]] void fail(const QString &message) { throw CatalogError{message}; }

QString cacheFile() { return cacheHome() + QStringLiteral("/lerp/catalog.json"); }
QString userPluginDir() { return configHome() + QStringLiteral("/lerp/plugins"); }
QString shellDir() { return findShellDir(Manifest::rootFromExecutable()); }

QByteArray readSource(const QString &source)
{
    const QUrl url(source);
    const QString scheme = url.scheme();
    if (scheme == QLatin1String("http") || scheme == QLatin1String("https")) {
        QNetworkAccessManager manager;
        QNetworkRequest request(url);
        request.setHeader(QNetworkRequest::UserAgentHeader, QStringLiteral("lerp-catalog/1"));
        request.setTransferTimeout(10000);
        QNetworkReply *reply = manager.get(request);
        QEventLoop loop;
        QObject::connect(reply, &QNetworkReply::finished, &loop, &QEventLoop::quit);
        loop.exec();
        const QByteArray body = reply->readAll();
        if (reply->error() != QNetworkReply::NoError) {
            const QString message = reply->errorString();
            reply->deleteLater();
            throw CatalogError{QStringLiteral("cannot fetch %1: %2").arg(source, message)};
        }
        reply->deleteLater();
        return body;
    }
    if (scheme == QLatin1String("file")) {
        if (!url.host().isEmpty() && url.host() != QLatin1String("localhost"))
            throw CatalogError{QStringLiteral("unsupported file URL host: ") + url.host()};
        QFile file(url.toLocalFile());
        if (!file.open(QIODevice::ReadOnly))
            throw CatalogError{QStringLiteral("cannot read %1: %2").arg(url.toLocalFile(), file.errorString())};
        return file.readAll();
    }
    if (!scheme.isEmpty())
        throw CatalogError{QStringLiteral("unsupported catalog URL scheme: ") + scheme};
    QFile file(QDir::cleanPath(QFileInfo(source).absoluteFilePath()));
    if (!file.open(QIODevice::ReadOnly))
        throw CatalogError{QStringLiteral("cannot read %1: %2").arg(source, file.errorString())};
    return file.readAll();
}

bool nonemptyString(const QJsonValue &value)
{
    return value.isString() && !value.toString().trimmed().isEmpty();
}

QStringList validateIndex(const QJsonValue &value)
{
    QStringList errors;
    if (!value.isObject())
        return {QStringLiteral("index is not a JSON object")};
    const QJsonObject data = value.toObject();
    if (data.value(QStringLiteral("schemaVersion")).toInt() != kIndexSchema
        || !data.value(QStringLiteral("schemaVersion")).isDouble())
        errors << QStringLiteral("schemaVersion must be 1");
    if (!data.value(QStringLiteral("plugins")).isArray()) {
        errors << QStringLiteral("plugins must be an array");
        return errors;
    }
    static const QRegularExpression idRe(QStringLiteral("^[a-z0-9]+(\\.[a-z0-9-]+)+$"));
    static const QRegularExpression versionRe(QStringLiteral("^\\d+\\.\\d+\\.\\d+$"));
    static const QRegularExpression shaRe(QStringLiteral("^[0-9a-fA-F]{64}$"));
    const QSet<QString> capabilities = {
        QStringLiteral("exec"), QStringLiteral("network"), QStringLiteral("files"),
        QStringLiteral("clipboard"), QStringLiteral("notifications"),
        QStringLiteral("capture"), QStringLiteral("audio"),
        QStringLiteral("bluetooth"), QStringLiteral("power"),
        QStringLiteral("hyprland"), QStringLiteral("settings-write"),
        QStringLiteral("ipc"), QStringLiteral("keybind"),
    };
    QSet<QString> seen;
    int number = 0;
    for (const QJsonValue &entryValue : data.value(QStringLiteral("plugins")).toArray()) {
        const QString where = QStringLiteral("plugins[%1]").arg(number++);
        if (!entryValue.isObject()) {
            errors << where + QStringLiteral(" is not an object");
            continue;
        }
        const QJsonObject entry = entryValue.toObject();
        const QString id = entry.value(QStringLiteral("id")).toString();
        if (!idRe.match(id).hasMatch())
            errors << where + QStringLiteral(".id must look like org.example.name");
        else if (seen.contains(id))
            errors << where + QStringLiteral(".id is duplicated: ") + id;
        else
            seen.insert(id);
        if (!nonemptyString(entry.value(QStringLiteral("name"))))
            errors << where + QStringLiteral(".name is required");
        if (!versionRe.match(entry.value(QStringLiteral("version")).toString()).hasMatch())
            errors << where + QStringLiteral(".version must be MAJOR.MINOR.PATCH");
        const QJsonValue api = entry.value(QStringLiteral("apiVersion"));
        if (!api.isDouble() || api.toDouble() < 1 || api.toDouble() != qint64(api.toDouble()))
            errors << where + QStringLiteral(".apiVersion must be a positive integer");
        if (!nonemptyString(entry.value(QStringLiteral("repo"))))
            errors << where + QStringLiteral(".repo is required");
        if (!entry.value(QStringLiteral("description")).isString())
            errors << where + QStringLiteral(".description is required");
        if (!entry.value(QStringLiteral("tags")).isArray()) {
            errors << where + QStringLiteral(".tags must be an array of strings");
        } else {
            for (const QJsonValue &tag : entry.value(QStringLiteral("tags")).toArray())
                if (!tag.isString())
                    errors << where + QStringLiteral(".tags must be an array of strings");
        }
        if (entry.contains(QStringLiteral("icon")) && !entry.value(QStringLiteral("icon")).isString())
            errors << where + QStringLiteral(".icon must be a string");
        if (entry.contains(QStringLiteral("sha256"))
            && !shaRe.match(entry.value(QStringLiteral("sha256")).toString()).hasMatch())
            errors << where + QStringLiteral(".sha256 must be 64 hexadecimal characters");
        if (entry.contains(QStringLiteral("minShell"))
            && !versionRe.match(entry.value(QStringLiteral("minShell")).toString()).hasMatch())
            errors << where + QStringLiteral(".minShell must be MAJOR.MINOR.PATCH");
        if (entry.contains(QStringLiteral("revision")) && !entry.value(QStringLiteral("revision")).isString())
            errors << where + QStringLiteral(".revision must be a string");
        if (entry.contains(QStringLiteral("capabilities"))) {
            if (!entry.value(QStringLiteral("capabilities")).isArray()) {
                errors << where + QStringLiteral(".capabilities must be an array of strings");
            } else {
                for (const QJsonValue &cap : entry.value(QStringLiteral("capabilities")).toArray()) {
                    if (!cap.isString())
                        errors << where + QStringLiteral(".capabilities must be an array of strings");
                    else if (!capabilities.contains(cap.toString()))
                        errors << where + QStringLiteral(".capabilities has unknown name: ") + cap.toString();
                }
            }
        }
    }
    return errors;
}

QJsonObject parseIndex(const QByteArray &raw)
{
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(raw, &error);
    if (error.error != QJsonParseError::NoError)
        fail(QStringLiteral("catalog index is not valid JSON: ") + error.errorString());
    const QStringList errors = validateIndex(document.isObject() ? QJsonValue(document.object())
                                                                 : QJsonValue());
    if (!errors.isEmpty())
        fail(QStringLiteral("catalog index is invalid:\n  ") + errors.join(QStringLiteral("\n  ")));
    return document.object();
}

QJsonObject readCache()
{
    QFile file(cacheFile());
    if (!file.open(QIODevice::ReadOnly))
        return {};
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll());
    if (!document.isObject())
        return {};
    const QJsonObject data = document.object();
    if (data.value(QStringLiteral("schemaVersion")).toInt() != kCacheSchema
        || !data.value(QStringLiteral("source")).isString()
        || !data.value(QStringLiteral("fetchedAt")).isDouble()
        || !data.value(QStringLiteral("index")).isObject())
        return {};
    return data;
}

bool writeCache(const QString &source, const QJsonObject &index)
{
    if (!QDir().mkpath(QFileInfo(cacheFile()).absolutePath()))
        return false;
    const double now = double(QDateTime::currentMSecsSinceEpoch()) / 1000.0;
    const QJsonObject payload{
        {QStringLiteral("schemaVersion"), kCacheSchema},
        {QStringLiteral("source"), source},
        {QStringLiteral("fetchedAt"), now},
        {QStringLiteral("index"), index},
    };
    QFile file(cacheFile());
    if (!file.open(QIODevice::WriteOnly))
        return false;
    file.write((jsonPretty(payload) + QLatin1Char('\n')).toUtf8());
    return file.error() == QFileDevice::NoError;
}

struct Loaded {
    QJsonObject index;
    QString source;
    bool fromCache = false;
    QString reason;
    double fetchedAt = 0;
};

Loaded loadIndex()
{
    const QString source = qEnvironmentVariable("LERP_CATALOG_URL").trimmed();
    if (source.isEmpty())
        fail(QStringLiteral("LERP_CATALOG_URL is not set (use a local path, file:// URL or https:// URL)"));
    Loaded loaded;
    loaded.source = source;
    try {
        const QJsonObject index = parseIndex(readSource(source));
        if (!writeCache(source, index))
            err() << "lerp-catalog: warning: cannot write cache " << cacheFile() << '\n';
        loaded.index = index;
        loaded.fetchedAt = double(QDateTime::currentMSecsSinceEpoch()) / 1000.0;
        return loaded;
    } catch (const CatalogError &error) {
        const QJsonObject cached = readCache();
        if (!cached.isEmpty() && cached.value(QStringLiteral("source")).toString() == source) {
            loaded.index = cached.value(QStringLiteral("index")).toObject();
            loaded.fromCache = true;
            loaded.reason = error.message;
            loaded.fetchedAt = cached.value(QStringLiteral("fetchedAt")).toDouble();
            return loaded;
        }
        fail(error.message);
    }
}

void warnCache(const Loaded &loaded)
{
    if (loaded.fromCache)
        err() << "lerp-catalog: warning: using cached index: " << loaded.reason << '\n';
}

QStringList entryCapabilities(const QJsonObject &entry)
{
    QStringList caps;
    for (const QJsonValue &value : entry.value(QStringLiteral("capabilities")).toArray())
        if (value.isString())
            caps << value.toString();
    return caps;
}

QJsonObject findEntry(const QJsonObject &index, const QString &id)
{
    for (const QJsonValue &value : index.value(QStringLiteral("plugins")).toArray())
        if (value.toObject().value(QStringLiteral("id")).toString() == id)
            return value.toObject();
    fail(QStringLiteral("no such plugin in the catalog: ") + id);
}

QString shellVersion()
{
    const QString env = qEnvironmentVariable("LERP_VERSION").trimmed();
    if (!env.isEmpty())
        return env;
    const QString repo = Manifest::rootFromExecutable();
    QStringList candidates = {
        shellDir() + QStringLiteral("/VERSION"),
        Manifest::repoRoot(QStringLiteral("core"), repo) + QStringLiteral("/VERSION"),
        Manifest::repoRoot(QStringLiteral("mac"), repo)
            + QStringLiteral("/config/quickshell/Mac/VERSION"),
        dataHome() + QStringLiteral("/lerp/qml/LerpCore/VERSION"),
    };
    const QString envDir = qEnvironmentVariable("LERP_DIR");
    if (!envDir.isEmpty() && QFileInfo::exists(envDir + QStringLiteral("/VERSION")))
        candidates << envDir + QStringLiteral("/VERSION");
    candidates << QStringLiteral("/usr/share/quickshell/Lerp/VERSION");
    candidates << configHome() + QStringLiteral("/quickshell/Lerp/VERSION");
    for (const QString &path : candidates) {
        QFile file(path);
        if (file.open(QIODevice::ReadOnly)) {
            const QString value = QString::fromUtf8(file.readAll()).trimmed();
            if (!value.isEmpty())
                return value;
        }
    }
    return {};
}

QList<int> versionTuple(const QString &value)
{
    QList<int> result;
    static const QRegularExpression number(QStringLiteral("\\d+"));
    auto it = number.globalMatch(value);
    while (it.hasNext() && result.size() < 3)
        result << it.next().captured(0).toInt();
    return result;
}

QString findPluginCli()
{
    const QString override = qEnvironmentVariable("LERP_PLUGIN").trimmed();
    if (!override.isEmpty() && QFileInfo(override).isFile())
        return override;
    const QString repo = Manifest::rootFromExecutable();
    const QStringList repoCandidates = {
        Manifest::repoRoot(QStringLiteral("core"), repo) + QStringLiteral("/bin/lerp-plugin"),
        shellDir() + QStringLiteral("/bin/lerp-plugin"),
        Manifest::repoRoot(QStringLiteral("mac"), repo)
            + QStringLiteral("/config/quickshell/Mac/bin/lerp-plugin"),
    };
    for (const QString &candidate : repoCandidates)
        if (QFileInfo(candidate).isFile())
            return candidate;
    const QString onPath = QStandardPaths::findExecutable(QStringLiteral("lerp-plugin"));
    if (!onPath.isEmpty())
        return onPath;
    fail(QStringLiteral("lerp-plugin not found (looked at LERP_PLUGIN, <repo>/bin/lerp-plugin and PATH)"));
}

QString findLint()
{
    const QString override = qEnvironmentVariable("LERP_PLUGIN_LINT").trimmed();
    if (!override.isEmpty() && QFileInfo(override).isFile())
        return override;
    const QString repo = Manifest::rootFromExecutable();
    const QStringList candidates = {
        Manifest::repoRoot(QStringLiteral("mac"), repo)
            + QStringLiteral("/config/quickshell/Mac/tools/plugin-lint"),
        shellDir() + QStringLiteral("/tools/plugin-lint"),
        configHome() + QStringLiteral("/quickshell/Lerp/tools/plugin-lint"),
        configHome() + QStringLiteral("/quickshell/Mac/tools/plugin-lint"),
        QStringLiteral("/usr/share/quickshell/Lerp/tools/plugin-lint"),
    };
    for (const QString &candidate : candidates)
        if (QFileInfo(candidate).isFile())
            return candidate;
    return QStandardPaths::findExecutable(QStringLiteral("plugin-lint"));
}

QString shQuote(const QString &value)
{
    if (value.isEmpty())
        return QStringLiteral("''");
    if (value.contains(QRegularExpression(QStringLiteral("[^A-Za-z0-9_@%+=:,./-]"))))
        return QLatin1Char('\'') + QString(value).replace(QLatin1Char('\''), QStringLiteral("'\\''"))
            + QLatin1Char('\'');
    return value;
}

QStringList splitCommand(const QStringList &arguments)
{
    QStringList result;
    for (const QString &argument : arguments)
        result << shQuote(argument);
    return result;
}

void printPlugins(const QJsonArray &plugins, const QString &heading)
{
    out() << heading << '\n';
    if (plugins.isEmpty()) {
        out() << "  (no matching plugins)\n";
        return;
    }
    out() << QStringLiteral("ID").leftJustified(30, QLatin1Char(' ')) << ' '
          << QStringLiteral("VERSION").leftJustified(9, QLatin1Char(' ')) << ' '
          << QStringLiteral("API").leftJustified(6, QLatin1Char(' ')) << ' '
          << QStringLiteral("CAPABILITIES").leftJustified(24, QLatin1Char(' ')) << ' '
          << QStringLiteral("NAME") << '\n';
    for (const QJsonValue &value : plugins) {
        const QJsonObject entry = value.toObject();
        const QStringList caps = entryCapabilities(entry);
        out() << entry.value(QStringLiteral("id")).toString().leftJustified(30, QLatin1Char(' ')) << ' '
              << entry.value(QStringLiteral("version")).toString().leftJustified(9, QLatin1Char(' ')) << ' '
              << (QStringLiteral("api") + QString::number(entry.value(QStringLiteral("apiVersion")).toInt()))
                     .leftJustified(6, QLatin1Char(' ')) << ' '
              << (caps.isEmpty() ? QStringLiteral("-") : caps.join(QStringLiteral(", ")))
                     .leftJustified(24, QLatin1Char(' ')) << ' '
              << entry.value(QStringLiteral("name")).toString() << '\n';
        QStringList tags;
        for (const QJsonValue &tag : entry.value(QStringLiteral("tags")).toArray())
            tags << tag.toString();
        out() << "  " << entry.value(QStringLiteral("description")).toString()
              << "  [" << (tags.isEmpty() ? QStringLiteral("-") : tags.join(QStringLiteral(", "))) << "]\n";
    }
}

} // namespace

int catalogMain(const QStringList &arguments)
{
    try {
        if (arguments.isEmpty()) {
            err() << "usage: lerp-catalog list|search|show|install|update|doctor\n";
            return 2;
        }
        const QString command = arguments.first();
        const QStringList rest = arguments.mid(1);
        const bool json = rest.contains(QStringLiteral("--json"));
        if (command == QLatin1String("list")) {
            const Loaded loaded = loadIndex();
            warnCache(loaded);
            if (json) {
                out() << jsonPretty(QJsonObject{
                             {QStringLiteral("schemaVersion"), kIndexSchema},
                             {QStringLiteral("source"), loaded.source},
                             {QStringLiteral("cached"), loaded.fromCache},
                             {QStringLiteral("plugins"), loaded.index.value(QStringLiteral("plugins"))}})
                      << '\n';
                return 0;
            }
            printPlugins(loaded.index.value(QStringLiteral("plugins")).toArray(),
                         QStringLiteral("Catalog: ") + loaded.source
                             + (loaded.fromCache ? QStringLiteral(" (cached)") : QString()));
            return 0;
        }
        if (command == QLatin1String("search")) {
            if (rest.isEmpty()) {
                err() << "usage: lerp-catalog search <query>\n";
                return 2;
            }
            const Loaded loaded = loadIndex();
            warnCache(loaded);
            const QString query = rest.first().toLower();
            QJsonArray found;
            for (const QJsonValue &value : loaded.index.value(QStringLiteral("plugins")).toArray()) {
                const QJsonObject entry = value.toObject();
                QStringList tags;
                for (const QJsonValue &tag : entry.value(QStringLiteral("tags")).toArray())
                    tags << tag.toString();
                const QString haystack = (entry.value(QStringLiteral("id")).toString() + QLatin1Char(' ')
                                          + entry.value(QStringLiteral("name")).toString()
                                          + QLatin1Char(' ')
                                          + entry.value(QStringLiteral("description")).toString()
                                          + QLatin1Char(' ') + tags.join(QLatin1Char(' '))
                                          + QLatin1Char(' ')
                                          + entryCapabilities(entry).join(QLatin1Char(' ')))
                                             .toLower();
                if (haystack.contains(query))
                    found.append(entry);
            }
            if (json) {
                out() << jsonPretty(QJsonObject{
                             {QStringLiteral("schemaVersion"), kIndexSchema},
                             {QStringLiteral("source"), loaded.source},
                             {QStringLiteral("cached"), loaded.fromCache},
                             {QStringLiteral("query"), rest.first()},
                             {QStringLiteral("plugins"), found}}) << '\n';
                return 0;
            }
            printPlugins(found, QStringLiteral("Search '") + rest.first() + QStringLiteral("' in ")
                                + loaded.source);
            return 0;
        }
        if (command == QLatin1String("show")) {
            if (rest.isEmpty()) {
                err() << "usage: lerp-catalog show <id>\n";
                return 2;
            }
            const Loaded loaded = loadIndex();
            warnCache(loaded);
            const QJsonObject entry = findEntry(loaded.index, rest.first());
            if (json) {
                out() << jsonPretty(entry) << '\n';
                return 0;
            }
            const QStringList caps = entryCapabilities(entry);
            QStringList tags;
            for (const QJsonValue &tag : entry.value(QStringLiteral("tags")).toArray())
                tags << tag.toString();
            out() << "id:           " << entry.value(QStringLiteral("id")).toString() << '\n';
            out() << "name:         " << entry.value(QStringLiteral("name")).toString() << '\n';
            out() << "version:      " << entry.value(QStringLiteral("version")).toString() << '\n';
            out() << "apiVersion:   " << entry.value(QStringLiteral("apiVersion")).toInt() << '\n';
            out() << "repo:         " << entry.value(QStringLiteral("repo")).toString() << '\n';
            out() << "description:  " << entry.value(QStringLiteral("description")).toString() << '\n';
            out() << "tags:         " << (tags.isEmpty() ? QStringLiteral("none") : tags.join(QStringLiteral(", "))) << '\n';
            out() << "icon:         " << (entry.value(QStringLiteral("icon")).toString().isEmpty()
                                                ? QStringLiteral("none")
                                                : entry.value(QStringLiteral("icon")).toString()) << '\n';
            out() << "capabilities: " << (caps.isEmpty() ? QStringLiteral("none") : caps.join(QStringLiteral(", "))) << '\n';
            if (!entry.value(QStringLiteral("minShell")).toString().isEmpty())
                out() << "minShell:     " << entry.value(QStringLiteral("minShell")).toString() << '\n';
            if (!entry.value(QStringLiteral("sha256")).toString().isEmpty()) {
                out() << "sha256:       " << entry.value(QStringLiteral("sha256")).toString() << '\n';
                out() << "              catalog value only: git checkouts cannot be hash-verified\n";
            }
            out() << '\n';
            out() << "Requested capabilities are declarations, not a sandbox. "
                     "The plugin's QML still runs in-process with your user rights.\n";
            if (!entry.value(QStringLiteral("sha256")).toString().isEmpty())
                out() << "sha256 is not a signature. install requires --require-sha "
                      << entry.value(QStringLiteral("sha256")).toString()
                      << " to acknowledge the catalog value; no content is hashed.\n";
            return 0;
        }
        if (command == QLatin1String("install")) {
            QString id;
            QString rev;
            QString requireSha;
            bool dryRun = false;
            bool yes = false;
            for (int i = 0; i < rest.size(); ++i) {
                const QString &argument = rest.at(i);
                if (argument == QLatin1String("--dry-run")) dryRun = true;
                else if (argument == QLatin1String("--yes")) yes = true;
                else if (i + 1 < rest.size() && argument == QLatin1String("--rev")) rev = rest.at(++i);
                else if (i + 1 < rest.size() && argument == QLatin1String("--require-sha")) requireSha = rest.at(++i);
                else if (!argument.startsWith(QLatin1Char('-'))) id = argument;
            }
            if (id.isEmpty()) {
                err() << "usage: lerp-catalog install <id> [--dry-run] [--yes]\n";
                return 2;
            }
            const Loaded loaded = loadIndex();
            warnCache(loaded);
            const QJsonObject entry = findEntry(loaded.index, id);
            const QStringList caps = entryCapabilities(entry);
            const QString advertised = entry.value(QStringLiteral("sha256")).toString();
            static const QRegularExpression shaRe(QStringLiteral("^[0-9a-fA-F]{64}$"));
            if (!requireSha.isEmpty()) {
                if (!shaRe.match(requireSha.trimmed()).hasMatch())
                    fail(QStringLiteral("--require-sha must be 64 hexadecimal characters"));
                if (advertised.isEmpty())
                    fail(QStringLiteral("%1 has no sha256 in the catalog; --require-sha cannot match it").arg(id));
                if (requireSha.trimmed().toLower() != advertised.toLower())
                    fail(QStringLiteral("sha256 mismatch for %1: catalog has %2, --require-sha is %3")
                             .arg(id, advertised, requireSha));
                out() << "sha256: catalog value matches " << advertised
                      << " (not content verification; git checkouts cannot be hash-verified)\n";
            } else if (!advertised.isEmpty()) {
                fail(QStringLiteral("%1 advertises sha256 %2; pass --require-sha %2 to acknowledge the "
                                    "catalog value (this is not verification: git checkouts cannot be "
                                    "hash-verified)").arg(id, advertised));
            }
            out() << "Plugins are unsandboxed QML that runs inside the shell with your user rights.\n";
            out() << "Catalog: " << loaded.source << '\n';
            out() << "Source:  " << entry.value(QStringLiteral("repo")).toString() << '\n';
            out() << "Plugin:  " << id << " v" << entry.value(QStringLiteral("version")).toString() << '\n';
            out() << "Requested capabilities: " << (caps.isEmpty() ? QStringLiteral("none") : caps.join(QStringLiteral(", "))) << '\n';
            out() << "Capabilities are declarations, not a sandbox; review the repository before installing.\n";
            out() << "Install does not enable the plugin; enabling is a separate action.\n";
            if (!advertised.isEmpty())
                out() << "sha256: catalog value acknowledged; git checkouts cannot be hash-verified and this is not a signature.\n";
            const QString minimum = entry.value(QStringLiteral("minShell")).toString();
            if (!minimum.isEmpty()) {
                const QString current = shellVersion();
                if (current.isEmpty())
                    err() << "lerp-catalog: warning: cannot determine the shell version; the entry asks for >= "
                          << minimum << '\n';
                else if (versionTuple(current) < versionTuple(minimum))
                    fail(QStringLiteral("%1 needs Lerp >= %2 (found %3)").arg(id, minimum, current));
            }
            const QString cli = findPluginCli();
            QStringList pluginCommand = {cli, QStringLiteral("add"),
                                         entry.value(QStringLiteral("repo")).toString(),
                                         QStringLiteral("--expect-id"), id};
            if (!rev.isEmpty())
                pluginCommand << QStringLiteral("--rev") << rev;
            else if (!entry.value(QStringLiteral("revision")).toString().isEmpty())
                pluginCommand << QStringLiteral("--rev") << entry.value(QStringLiteral("revision")).toString();
            if (yes)
                pluginCommand << QStringLiteral("--yes");
            const QString printable = splitCommand(pluginCommand).join(QLatin1Char(' '));
            if (dryRun) {
                out() << "Would run: " << printable << '\n';
                return 0;
            }
            out() << "Running: " << printable << '\n';
            QProcess process;
            process.setProcessChannelMode(QProcess::ForwardedChannels);
            process.start(pluginCommand.first(), pluginCommand.mid(1));
            process.waitForFinished(-1);
            if (process.exitCode() != 0)
                return process.exitCode();
            const QString destination = userPluginDir() + QLatin1Char('/') + id;
            if (!QFileInfo(destination).isDir())
                fail(QStringLiteral("install reported success but %1 is missing").arg(destination));
            const QString lint = findLint();
            if (!lint.isEmpty()) {
                out() << "Linting " << destination << " ...\n";
                QProcess check;
                check.start(lint, {destination});
                check.waitForFinished(-1);
                const QString stdoutText = QString::fromUtf8(check.readAllStandardOutput()).trimmed();
                const QString stderrText = QString::fromUtf8(check.readAllStandardError()).trimmed();
                if (!stdoutText.isEmpty())
                    out() << stdoutText << '\n';
                if (!stderrText.isEmpty())
                    err() << stderrText << '\n';
                if (check.exitCode() != 0) {
                    err() << "lerp-catalog: installed but plugin-lint failed; "
                             "the plugin remains disabled. Review it before enabling.\n";
                    return 1;
                }
            }
            out() << "installed (not enabled): " << id << '\n';
            return 0;
        }
        if (command == QLatin1String("update")) {
            QString id;
            QString rev;
            QString requireSha;
            bool dryRun = false;
            for (int i = 0; i < rest.size(); ++i) {
                const QString &argument = rest.at(i);
                if (argument == QLatin1String("--dry-run")) dryRun = true;
                else if (i + 1 < rest.size() && argument == QLatin1String("--rev")) rev = rest.at(++i);
                else if (i + 1 < rest.size() && argument == QLatin1String("--require-sha")) requireSha = rest.at(++i);
                else if (!argument.startsWith(QLatin1Char('-'))) id = argument;
            }
            if (!requireSha.isEmpty()) {
                if (id.isEmpty())
                    fail(QStringLiteral("--require-sha on update needs an explicit plugin id; one digest cannot "
                                        "acknowledge every entry"));
                const Loaded loaded = loadIndex();
                warnCache(loaded);
                const QJsonObject entry = findEntry(loaded.index, id);
                const QString advertised = entry.value(QStringLiteral("sha256")).toString();
                if (advertised.isEmpty())
                    fail(QStringLiteral("%1 has no sha256 in the catalog; --require-sha cannot match it").arg(id));
                if (requireSha.trimmed().toLower() != advertised.toLower())
                    fail(QStringLiteral("sha256 mismatch for %1: catalog has %2, --require-sha is %3")
                             .arg(id, advertised, requireSha));
                out() << "sha256: index value acknowledged; update still pulls a git checkout, so no content hash is verified.\n";
            }
            const QString cli = findPluginCli();
            QStringList pluginCommand = {cli, QStringLiteral("update")};
            if (!rev.isEmpty())
                pluginCommand << QStringLiteral("--rev") << rev;
            if (!id.isEmpty())
                pluginCommand << id;
            if (dryRun) {
                out() << "Would run: " << splitCommand(pluginCommand).join(QLatin1Char(' ')) << '\n';
                return 0;
            }
            out() << "Running: " << splitCommand(pluginCommand).join(QLatin1Char(' ')) << '\n';
            QProcess process;
            process.setProcessChannelMode(QProcess::ForwardedChannels);
            process.start(pluginCommand.first(), pluginCommand.mid(1));
            process.waitForFinished(-1);
            return process.exitCode();
        }
        if (command == QLatin1String("doctor")) {
            int status = 0;
            const QString source = qEnvironmentVariable("LERP_CATALOG_URL").trimmed();
            out() << "shell version:  " << (shellVersion().isEmpty() ? QStringLiteral("unknown") : shellVersion()) << '\n';
            out() << "catalog source: " << (source.isEmpty() ? QStringLiteral("(unset; export LERP_CATALOG_URL)") : source) << '\n';
            if (!source.isEmpty()) {
                try {
                    const Loaded loaded = loadIndex();
                    out() << "index: ok (" << loaded.index.value(QStringLiteral("plugins")).toArray().size()
                          << " plugin(s), " << (loaded.fromCache ? QStringLiteral("cached") : QStringLiteral("fetched")) << ")\n";
                    int withSha = 0;
                    for (const QJsonValue &value : loaded.index.value(QStringLiteral("plugins")).toArray())
                        if (!value.toObject().value(QStringLiteral("sha256")).toString().isEmpty())
                            ++withSha;
                    out() << "sha256: " << withSha << "/"
                          << loaded.index.value(QStringLiteral("plugins")).toArray().size()
                          << " entries advertise a value; not verified for git checkouts (install needs --require-sha)\n";
                    if (loaded.fromCache) {
                        out() << "index warning: " << loaded.reason << '\n';
                        status = 1;
                    }
                } catch (const CatalogError &error) {
                    out() << "index: FAILED: " << error.message << '\n';
                    status = 1;
                }
            } else {
                status = 1;
            }
            const QJsonObject cached = readCache();
            out() << "cache: " << cacheFile() << '\n';
            if (cached.isEmpty()) {
                out() << "cache age: no cache\n";
            } else {
                const double age = double(QDateTime::currentMSecsSinceEpoch()) / 1000.0
                    - cached.value(QStringLiteral("fetchedAt")).toDouble();
                const int seconds = qMax(0, int(age));
                QString human;
                if (seconds < 60) human = QString::number(seconds) + QStringLiteral("s");
                else if (seconds < 3600) human = QString::number(seconds / 60) + QStringLiteral("m");
                else if (seconds < 86400) human = QString::number(seconds / 3600) + QStringLiteral("h");
                else human = QString::number(seconds / 86400) + QStringLiteral("d");
                out() << "cache age: " << human << " ("
                      << cached.value(QStringLiteral("index")).toObject()
                             .value(QStringLiteral("plugins")).toArray().size()
                      << " plugin(s), source " << cached.value(QStringLiteral("source")).toString() << ")\n";
            }
            const QString lint = findLint();
            if (lint.isEmpty()) {
                out() << "plugin-lint: not found (expected tools/plugin-lint in the source tree)\n";
                status = 1;
            } else {
                QProcess check;
                check.start(lint, {QStringLiteral("--json")});
                check.waitForFinished(-1);
                const QJsonObject report = QJsonDocument::fromJson(check.readAllStandardOutput()).object();
                const QJsonObject summary = report.value(QStringLiteral("summary")).toObject();
                out() << "plugin-lint: " << (report.value(QStringLiteral("ok")).toBool() ? QStringLiteral("ok") : QStringLiteral("FAILED"))
                      << " (" << summary.value(QStringLiteral("plugins")).toInt() << " plugin(s), "
                      << summary.value(QStringLiteral("errors")).toInt() << " error(s))\n";
                if (check.exitCode() != 0)
                    status = 1;
            }
            return status;
        }
        err() << "lerp-catalog: unknown command: " << command << '\n';
        return 2;
    } catch (const CatalogError &error) {
        err() << "lerp-catalog: " << error.message << '\n';
        return 1;
    }
}
