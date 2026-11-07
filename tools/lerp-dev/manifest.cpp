#include "manifest.h"

#include "io.h"
#include "jsonutil.h"
#include "toml.h"
#include "util.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonValue>
#include <QRegularExpression>
#include <QSet>
#include <QTextStream>

#include <algorithm>

namespace {

const QStringList kTokens = {
    QStringLiteral("@home@"), QStringLiteral("@config@"), QStringLiteral("@data@"),
    QStringLiteral("@state@"), QStringLiteral("@bin@"), QStringLiteral("@cache@"),
    QStringLiteral("@core@"), QStringLiteral("@shell@"), QStringLiteral("@plugin@"),
};

bool truthy(const QJsonValue &value)
{
    if (value.isBool())
        return value.toBool();
    if (value.isString())
        return !value.toString().isEmpty();
    if (value.isDouble())
        return value.toDouble() != 0;
    if (value.isArray())
        return !value.toArray().isEmpty();
    if (value.isObject())
        return !value.toObject().isEmpty();
    return false;
}

QString asString(const QJsonValue &value)
{
    if (value.isString())
        return value.toString();
    if (value.isBool())
        return value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    if (value.isDouble()) {
        const double number = value.toDouble();
        if (number == qint64(number))
            return QString::number(qint64(number));
        return QString::number(number);
    }
    return QString();
}

QString pathJoin(const QString &root, const QString &relative)
{
    if (relative.isEmpty())
        return root;
    if (QDir::isAbsolutePath(relative))
        return relative;
    return root + QLatin1Char('/') + relative;
}

bool sameNumber(const QJsonValue &value, int expected)
{
    return value.isDouble() && value.toDouble() == expected;
}

} // namespace

Manifest::Manifest(const QString &root, const QString &file)
    : m_root(root)
    , m_file(file)
{
}

QString Manifest::rootFromExecutable()
{
    const QString env = qEnvironmentVariable("LERP_ROOT");
    if (!env.isEmpty())
        return QDir(env).absolutePath();
    const QString lerpDir = qEnvironmentVariable("LERP_DIR");
    if (!lerpDir.isEmpty()
        && QFileInfo::exists(QDir(lerpDir).filePath(QStringLiteral("manifest.toml")))) {
        return QDir(lerpDir).absolutePath();
    }
    const QDir appDir(QCoreApplication::applicationDirPath());
    const QString twoUp = QDir::cleanPath(appDir.absolutePath() + QStringLiteral("/../.."));
    if (QFileInfo::exists(twoUp + QStringLiteral("/manifest.toml")))
        return twoUp;
    QDir dir = QDir::current();
    for (int i = 0; i < 8; ++i) {
        if (QFileInfo::exists(dir.filePath(QStringLiteral("manifest.toml"))))
            return dir.absolutePath();
        if (!dir.cdUp())
            break;
    }
    return QDir::currentPath();
}

Manifest Manifest::locate(QString *error)
{
    const QString root = rootFromExecutable();
    const QString fromEnv = qEnvironmentVariable("LERP_MANIFEST");
    QString file = fromEnv;
    if (file.isEmpty())
        file = root + QStringLiteral("/manifest.toml");
    else if (!QDir::isAbsolutePath(file))
        file = QDir(root).absoluteFilePath(file);
    if (!QFileInfo::exists(file)) {
        if (error)
            *error = QStringLiteral("manifest: not found at %1").arg(file);
        return Manifest(root, file);
    }
    return Manifest(root, QDir::cleanPath(file));
}

bool Manifest::load(QString *error)
{
    QFile file(m_file);
    if (!file.open(QIODevice::ReadOnly)) {
        if (error)
            *error = QStringLiteral("manifest: cannot read %1: %2").arg(m_file, file.errorString());
        return false;
    }
    const QString text = QString::fromUtf8(file.readAll());
    TomlError tomlError;
    QJsonObject object;
    if (!parseToml(text, QFileInfo(m_file).fileName(), &object, &tomlError)) {
        if (error)
            *error = QStringLiteral("%1:%2: %3")
                         .arg(QFileInfo(m_file).fileName())
                         .arg(tomlError.line)
                         .arg(tomlError.message);
        return false;
    }
    m_data = object;
    return true;
}

QJsonArray Manifest::components() const
{
    const QJsonValue value = m_data.value(QStringLiteral("components"));
    return value.isArray() ? value.toArray() : QJsonArray();
}

QJsonObject Manifest::roots()
{
    QJsonObject object;
    object.insert(QStringLiteral("@home@"), homeDir());
    object.insert(QStringLiteral("@config@"), configHome());
    object.insert(QStringLiteral("@data@"), dataHome());
    object.insert(QStringLiteral("@state@"), stateHome());
    object.insert(QStringLiteral("@bin@"), binHome());
    object.insert(QStringLiteral("@cache@"), cacheHome());
    return object;
}

QString Manifest::repoRoot(const QString &repoName, const QString &sessionRoot)
{
    if (repoName.isEmpty() || repoName == QLatin1String("lerp"))
        return QDir::cleanPath(sessionRoot);

    QString env;
    if (repoName == QLatin1String("core")) {
        env = qEnvironmentVariable("LERP_CORE_DIR");
    } else if (repoName == QLatin1String("mac")) {
        env = qEnvironmentVariable("LERP_MAC_DIR");
    } else if (repoName == QLatin1String("hyprdecor")) {
        env = qEnvironmentVariable("HYPRDECOR_DIR");
    } else if (repoName == QLatin1String("hyprlerp")) {
        env = qEnvironmentVariable("HYPRLERP_DIR");
        if (env.isEmpty())
            env = qEnvironmentVariable("HYPRLERP_SRC");
    }
    if (!env.isEmpty()) {
        return QDir::isAbsolutePath(env)
            ? QDir::cleanPath(env)
            : QDir::cleanPath(QDir::current().absoluteFilePath(env));
    }
    return QDir::cleanPath(sessionRoot + QStringLiteral("/../") + repoName);
}

QString Manifest::repoRoot(const QString &repoName) const
{
    return repoRoot(repoName, m_root);
}

QString Manifest::expand(const QString &value) const
{
    QString expanded = value;
    const QJsonObject map = roots();
    for (auto it = map.begin(); it != map.end(); ++it)
        expanded.replace(it.key(), it.value().toString());
    expanded.replace(QStringLiteral("@core@"), repoRoot(QStringLiteral("core")));
    expanded.replace(QStringLiteral("@shell@"), repoRoot(QStringLiteral("mac")));
    expanded.replace(QStringLiteral("@plugin@"), repoRoot(QStringLiteral("hyprdecor")));
    return expanded;
}

QList<QStringList> Manifest::rows() const
{
    QList<QStringList> result;
    const auto resolveSource = [this](const QString &repoName, const QString &source, bool *optionalOut) {
        if (repoName.isEmpty() || repoName == QLatin1String("lerp"))
            return source;
        const QString base = repoRoot(repoName);
        if (!QFileInfo(base).isDir())
            *optionalOut = true;
        return QDir::cleanPath(pathJoin(base, source));
    };

    for (const QJsonValue &value : components()) {
        const QJsonObject component = value.toObject();
        const QString type = asString(component.value(QStringLiteral("type")));
        const QString id = asString(component.value(QStringLiteral("id")));
        const QString compRepo = asString(component.value(QStringLiteral("repo")));
        const QString group = component.value(QStringLiteral("group")).toString().isEmpty()
            ? QStringLiteral("-")
            : asString(component.value(QStringLiteral("group")));
        const bool compOptional = truthy(component.value(QStringLiteral("optional")));
        if (type == QLatin1String("reference"))
            continue;
        if (type == QLatin1String("tree")) {
            bool isOptional = compOptional;
            const QString src = resolveSource(compRepo, asString(component.value(QStringLiteral("source"))), &isOptional);
            result << QStringList{id, QStringLiteral("tree"),
                                  src,
                                  expand(asString(component.value(QStringLiteral("destination")))),
                                  QStringLiteral("-"), QStringLiteral("0"),
                                  isOptional ? QStringLiteral("1") : QStringLiteral("0"), group,
                                  QStringLiteral("-")};
            continue;
        }
        if (type == QLatin1String("build")) {
            bool isOptional = compOptional;
            if (!compRepo.isEmpty() && compRepo != QLatin1String("lerp")
                && !QFileInfo(repoRoot(compRepo)).isDir()) {
                isOptional = true;
            }
            result << QStringList{id, QStringLiteral("build"),
                                  expand(asString(component.value(QStringLiteral("command")))),
                                  QStringLiteral("-"), QStringLiteral("-"), QStringLiteral("0"),
                                  isOptional ? QStringLiteral("1") : QStringLiteral("0"), group,
                                  QStringLiteral("-")};
            continue;
        }
        if (type == QLatin1String("files")) {
            const QJsonArray entries = component.value(QStringLiteral("entries")).toArray();
            for (const QJsonValue &entryValue : entries) {
                const QJsonObject entry = entryValue.toObject();
                const QString entryRepo = entry.value(QStringLiteral("repo")).toString().isEmpty()
                    ? compRepo
                    : asString(entry.value(QStringLiteral("repo")));
                bool isOptional = truthy(entry.value(QStringLiteral("optional"))) || compOptional;
                const QString src = resolveSource(entryRepo, asString(entry.value(QStringLiteral("source"))), &isOptional);
                result << QStringList{
                    id, QStringLiteral("file"),
                    src,
                    expand(asString(entry.value(QStringLiteral("destination")))),
                    entry.value(QStringLiteral("mode")).isUndefined()
                        ? QStringLiteral("644")
                        : asString(entry.value(QStringLiteral("mode"))),
                    truthy(entry.value(QStringLiteral("only_if_missing")))
                        ? QStringLiteral("1") : QStringLiteral("0"),
                    isOptional ? QStringLiteral("1") : QStringLiteral("0"),
                    group,
                    entry.value(QStringLiteral("merge")).toString().isEmpty()
                        ? QStringLiteral("-")
                        : asString(entry.value(QStringLiteral("merge")))};
            }
            continue;
        }
        result << QStringList{id, QStringLiteral("unknown"),
                              asString(component.value(QStringLiteral("source"))),
                              QString(), QString(), QStringLiteral("0"),
                              compOptional ? QStringLiteral("1") : QStringLiteral("0"), group, QString()};
    }
    return result;
}

int Manifest::validate() const
{
    QStringList errors;
    QStringList warnings;

    if (!sameNumber(m_data.value(QStringLiteral("manifest_version")), 1))
        errors << QStringLiteral("manifest_version must be 1");

    QSet<QString> seen;
    QSet<QString> warnedRepos;
    const auto sourceCheck = [this, &errors, &warnings, &warnedRepos](const QString &label,
                                                                      const QString &relative,
                                                                      bool optional,
                                                                      const QString &kind,
                                                                      const QString &repoName) {
        if (relative.isEmpty()) {
            errors << QStringLiteral("%1: source is empty").arg(label);
            return;
        }
        QString base = m_root;
        if (!repoName.isEmpty() && repoName != QLatin1String("lerp")) {
            base = repoRoot(repoName);
            if (!QFileInfo(base).isDir()) {
                const QString warnKey = label + QLatin1Char(':') + repoName;
                if (!warnedRepos.contains(warnKey)) {
                    warnedRepos.insert(warnKey);
                    warnings << QStringLiteral("%1: sibling repo '%2' not found at %3 (skipped)")
                                    .arg(label, repoName, base);
                }
                return;
            }
        }
        const QFileInfo source(pathJoin(base, relative));
        const bool exists = source.exists();
        const bool rightKind = kind == QLatin1String("any")
            || (kind == QLatin1String("file") && source.isFile())
            || (kind == QLatin1String("directory") && source.isDir());
        if (exists && rightKind)
            return;
        const QString message = exists
            ? QStringLiteral("%1: source is not a %2: %3").arg(label, kind, relative)
            : QStringLiteral("%1: source missing: %2").arg(label, relative);
        if (optional)
            warnings << message + QStringLiteral(" (optional, skipped)");
        else
            errors << message;
    };
    const auto tokenCheck = [&errors](const QString &label, const QJsonValue &value) {
        if (!value.isString())
            return;
        static const QRegularExpression token(QStringLiteral("@[A-Za-z0-9_.-]+@"));
        QSet<QString> found;
        auto it = token.globalMatch(value.toString());
        while (it.hasNext())
            found.insert(it.next().captured(0));
        QStringList sorted = found.values();
        std::sort(sorted.begin(), sorted.end());
        for (const QString &name : sorted)
            if (!kTokens.contains(name))
                errors << QStringLiteral("%1: unknown token %2").arg(label, name);
    };

    for (const QJsonValue &value : components()) {
        const QJsonObject component = value.toObject();
        const QString id = asString(component.value(QStringLiteral("id")));
        const QString type = asString(component.value(QStringLiteral("type")));
        const QString compRepo = asString(component.value(QStringLiteral("repo")));
        if (id.isEmpty()) {
            errors << QStringLiteral("component without id");
            continue;
        }
        if (seen.contains(id))
            errors << QStringLiteral("duplicate component id: %1").arg(id);
        seen.insert(id);
        if (type != QLatin1String("tree") && type != QLatin1String("files")
            && type != QLatin1String("build") && type != QLatin1String("reference")) {
            errors << QStringLiteral("%1: unknown type %2").arg(id, quoteValue(QJsonValue(type)));
        }
        const bool optional = truthy(component.value(QStringLiteral("optional")));
        if (type == QLatin1String("tree") || type == QLatin1String("reference")) {
            sourceCheck(id, asString(component.value(QStringLiteral("source"))), optional,
                        type == QLatin1String("tree") ? QStringLiteral("directory")
                                                      : QStringLiteral("any"),
                        compRepo);
            const QString destination = asString(component.value(QStringLiteral("destination")));
            if (type == QLatin1String("tree") && destination.isEmpty())
                errors << QStringLiteral("%1: tree without destination").arg(id);
        }
        if (type == QLatin1String("files")) {
            const QJsonArray entries = component.value(QStringLiteral("entries")).toArray();
            if (entries.isEmpty())
                errors << QStringLiteral("%1: files component without entries").arg(id);
            for (const QJsonValue &entryValue : entries) {
                const QJsonObject entry = entryValue.toObject();
                const bool entryOptional = optional
                    || truthy(entry.value(QStringLiteral("optional")));
                const QString entryRepo = entry.value(QStringLiteral("repo")).toString().isEmpty()
                    ? compRepo
                    : asString(entry.value(QStringLiteral("repo")));
                sourceCheck(id, asString(entry.value(QStringLiteral("source"))), entryOptional,
                            QStringLiteral("file"), entryRepo);
                if (asString(entry.value(QStringLiteral("destination"))).isEmpty())
                    errors << QStringLiteral("%1: entry without destination").arg(id);
                const QJsonValue merge = entry.value(QStringLiteral("merge"));
                if (!merge.isUndefined() && !merge.isNull()
                    && asString(merge) != QLatin1String("user-block")) {
                    errors << QStringLiteral("%1: unknown merge mode %2")
                                  .arg(id, quoteValue(merge));
                }
                tokenCheck(QStringLiteral("%1: entry destination").arg(id),
                           entry.value(QStringLiteral("destination")));
            }
        }
        if (type == QLatin1String("build")) {
            if (!truthy(component.value(QStringLiteral("command"))))
                errors << QStringLiteral("%1: build without command").arg(id);
            if (!compRepo.isEmpty() && compRepo != QLatin1String("lerp")
                && !QFileInfo(repoRoot(compRepo)).isDir()) {
                warnings << QStringLiteral("%1: sibling repo '%2' not found at %3 (skipped)")
                                .arg(id, compRepo, repoRoot(compRepo));
            }
        }
        tokenCheck(QStringLiteral("%1: destination").arg(id),
                   component.value(QStringLiteral("destination")));
        tokenCheck(QStringLiteral("%1: command").arg(id),
                   component.value(QStringLiteral("command")));
    }

    for (const QStringList &row : rows()) {
        for (const QString &field : row) {
            if (field.contains(QLatin1Char('\t')) || field.contains(QLatin1Char('\r'))
                || field.contains(QLatin1Char('\n'))) {
                errors << QStringLiteral("%1: action contains a tab or newline").arg(row.first());
                break;
            }
        }
    }

    for (const QString &section : {QStringLiteral("rice"), QStringLiteral("assumptions"),
                                   QStringLiteral("packages")}) {
        if (!m_data.contains(section))
            warnings << QStringLiteral("missing [%1] section").arg(section);
    }
    for (const QJsonValue &value : components()) {
        const QJsonObject component = value.toObject();
        if (asString(component.value(QStringLiteral("type"))) != QLatin1String("reference"))
            continue;
        const QString compRepo = asString(component.value(QStringLiteral("repo")));
        const QString base = (compRepo.isEmpty() || compRepo == QLatin1String("lerp"))
            ? m_root
            : repoRoot(compRepo);
        if (!QFileInfo(base).isDir())
            continue;
        if (!QFileInfo::exists(pathJoin(base, asString(component.value(QStringLiteral("source"))))))
            warnings << QStringLiteral("%1: reference path missing")
                            .arg(asString(component.value(QStringLiteral("id"))));
    }

    for (const QString &warning : warnings)
        err() << QStringLiteral("warning: ") << warning << QLatin1Char('\n');
    for (const QString &error : errors)
        err() << QStringLiteral("error: ") << error << QLatin1Char('\n');
    if (errors.isEmpty())
        out() << QStringLiteral("manifest ok: ") << components().size()
              << QStringLiteral(" components\n");
    return errors.isEmpty() ? 0 : 1;
}

int manifestMain(const QStringList &arguments)
{
    QString error;
    Manifest manifest = Manifest::locate(&error);
    if (!manifest.file().isEmpty() && !QFileInfo::exists(manifest.file())) {
        err() << error << QLatin1Char('\n');
        return 1;
    }
    if (!manifest.load(&error)) {
        err() << error << QLatin1Char('\n');
        return 1;
    }
    const QString command = arguments.isEmpty() ? QStringLiteral("list") : arguments.first();
    if (command == QLatin1String("actions")) {
        for (const QStringList &row : manifest.rows())
            out() << row.join(QLatin1Char('\t')) << QLatin1Char('\n');
        return 0;
    }
    if (command == QLatin1String("packages")) {
        const QJsonObject packages = manifest.data().value(QStringLiteral("packages")).toObject();
        for (const QString &section : {QStringLiteral("required"), QStringLiteral("build"),
                                       QStringLiteral("optional")}) {
            for (const QJsonValue &value : packages.value(section).toArray())
                out() << section << QLatin1Char('\t') << value.toString() << QLatin1Char('\n');
        }
        return 0;
    }
    if (command == QLatin1String("json")) {
        out() << jsonPretty(manifest.data()) << QLatin1Char('\n');
        return 0;
    }
    if (command == QLatin1String("validate"))
        return manifest.validate();
    if (command == QLatin1String("list")) {
        out() << QStringLiteral("ID").leftJustified(28, QLatin1Char(' ')) << QLatin1Char(' ')
              << QStringLiteral("TYPE").leftJustified(10, QLatin1Char(' ')) << QLatin1Char(' ')
              << QStringLiteral("GROUP").leftJustified(10, QLatin1Char(' ')) << QLatin1Char(' ')
              << QStringLiteral("DESTINATION\n");
        for (const QJsonValue &value : manifest.components()) {
            const QJsonObject component = value.toObject();
            QString destination = component.value(QStringLiteral("destination")).toString();
            const QString type = component.value(QStringLiteral("type")).toString();
            if (destination.isEmpty() && type == QLatin1String("files"))
                destination = QStringLiteral("%1 file(s)")
                                  .arg(component.value(QStringLiteral("entries")).toArray().size());
            if (destination.isEmpty() && type == QLatin1String("build"))
                destination = component.value(QStringLiteral("command")).toString();
            out() << component.value(QStringLiteral("id")).toString()
                         .leftJustified(28, QLatin1Char(' ')) << QLatin1Char(' ')
                  << type.leftJustified(10, QLatin1Char(' ')) << QLatin1Char(' ')
                  << component.value(QStringLiteral("group")).toString()
                         .leftJustified(10, QLatin1Char(' ')) << QLatin1Char(' ')
                  << destination << QLatin1Char('\n');
        }
        return 0;
    }
    err() << QStringLiteral("usage: lerp-dev manifest [list|actions|packages|validate|json]")
          << QLatin1Char('\n');
    return 2;
}
