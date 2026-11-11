#include "rice.h"

#include "io.h"
#include "manifest.h"
#include "util.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QSet>
#include <QJsonObject>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QTextStream>

#include <unistd.h>

namespace {

QString root;
QString read(const QString &path)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    return QString::fromUtf8(file.readAll()).trimmed();
}

bool commandExists(const QString &name)
{
    return !QStandardPaths::findExecutable(name).isEmpty();
}

int run(const QStringList &arguments)
{
    QProcess process;
    process.setWorkingDirectory(root);
    process.setProcessChannelMode(QProcess::ForwardedChannels);
    process.start(arguments.first(), arguments.mid(1));
    process.waitForFinished(-1);
    return process.exitCode();
}

int execScript(const QString &path, const QStringList &arguments)
{
    if (!QFileInfo::exists(path)) {
        out() << "error: missing " << path << '\n';
        return 1;
    }
    return run(QStringList{path} + arguments);
}

bool pgrep(const QString &pattern)
{
    if (!commandExists(QStringLiteral("pgrep")))
        return false;
    QProcess process;
    process.start(QStringLiteral("pgrep"),
                  {QStringLiteral("-u"),
                   QString::number(static_cast<qlonglong>(getuid())),
                   QStringLiteral("-f"), pattern});
    process.waitForFinished(-1);
    return process.exitCode() == 0;
}

QString hyprVersion()
{
    if (!commandExists(QStringLiteral("pkg-config")))
        return {};
    QProcess process;
    process.start(QStringLiteral("pkg-config"),
                  {QStringLiteral("--modversion"), QStringLiteral("hyprland")});
    process.waitForFinished(-1);
    return process.exitCode() == 0
        ? QString::fromUtf8(process.readAllStandardOutput()).trimmed()
        : QString();
}

bool pluginLoaded()
{
    if (!commandExists(QStringLiteral("hyprctl")))
        return false;
    QProcess process;
    process.start(QStringLiteral("hyprctl"),
                  {QStringLiteral("plugin"), QStringLiteral("list")});
    if (!process.waitForFinished(5000)) {
        process.kill();
        return false;
    }
    for (const QString &line : QString::fromUtf8(process.readAllStandardOutput())
                                   .split(QLatin1Char('\n'))) {
        if (line.startsWith(QLatin1String("Plugin hyprdecor ")))
            return true;
    }
    return false;
}

QString manifestVersion()
{
    QString error;
    Manifest manifest = Manifest::locate(&error);
    if (!manifest.load(&error))
        return QStringLiteral("unknown");
    const QJsonObject rice = manifest.data().value(QStringLiteral("rice")).toObject();
    const QString version = rice.value(QStringLiteral("version")).toString();
    return version.isEmpty() ? QStringLiteral("?") : version;
}

int cmdStatus()
{
    const QString config = configHome();
    const QString dataDir = dataHome();
    const QString state = stateHome();
    const QString pluginStamp = read(dataDir + QStringLiteral("/hyprdecor/built-for"));
    QProcess git;
    git.setWorkingDirectory(root);
    git.start(QStringLiteral("git"), {QStringLiteral("-C"), root, QStringLiteral("rev-parse"),
                                      QStringLiteral("--short"), QStringLiteral("HEAD")});
    git.waitForFinished(-1);
    const QString head = QString::fromUtf8(git.readAllStandardOutput()).trimmed();

    out() << "lerp-rice " << manifestVersion() << " (" << (head.isEmpty() ? QStringLiteral("no git") : head) << ")\n";
    out() << "root:        " << root << '\n';
    out() << "manifest:    " << root << "/manifest.toml\n";
    out() << "config:      " << config << '\n';
    out() << "data:        " << dataDir << '\n';
    out() << "state:       " << state << '\n';
    const auto present = [](const QString &path) {
        return QFileInfo::exists(path) ? QStringLiteral("present") : QStringLiteral("missing");
    };
    out() << "shell dir:   " << config << "/quickshell/Lerp " << present(config + QStringLiteral("/quickshell/Lerp")) << '\n';
    out() << "lock dir:    " << config << "/quickshell/LerpLock " << present(config + QStringLiteral("/quickshell/LerpLock")) << '\n';
    out() << "hypr entry:  " << config << "/hypr/hyprland.lua " << present(config + QStringLiteral("/hypr/hyprland.lua")) << '\n';
    out() << "plugin so:   " << dataDir << "/hyprdecor/hyprdecor.so " << present(dataDir + QStringLiteral("/hyprdecor/hyprdecor.so")) << '\n';
    const QString settingsDir = dataDir + QStringLiteral("/lerp/qml/SettingsCore");
    out() << "settings so: " << settingsDir << ' ' << present(settingsDir + QStringLiteral("/qmldir")) << '\n';
    const QString schema = findSchemaDefaults(root);
    QString stamp = settingsDir + QStringLiteral("/libsettingscore.so");
    if (!QFileInfo::exists(stamp))
        stamp = settingsDir + QStringLiteral("/qmldir");
    if (QFileInfo::exists(stamp) && QFileInfo::exists(schema)) {
        const bool stale = QFileInfo(schema).lastModified() > QFileInfo(stamp).lastModified();
        out() << "settings schema: " << (stale ? QStringLiteral("STALE (rebuild settings-core)")
                                              : QStringLiteral("current")) << '\n';
    }
    out() << "built-for:   " << (pluginStamp.isEmpty() ? QStringLiteral("(none)") : pluginStamp) << '\n';
    out() << "hyprland:    " << (hyprVersion().isEmpty() ? QStringLiteral("(pkg-config unavailable)")
                                                        : hyprVersion()) << '\n';
    out() << "shell pid:   " << (pgrep(QStringLiteral("(^|/)(qs|quickshell)( .*)? (-c|--config) Lerp( |$)"))
                                    ? QStringLiteral("running") : QStringLiteral("not running")) << '\n';
    out() << "plugin:      " << (pluginLoaded() ? QStringLiteral("loaded") : QStringLiteral("not loaded")) << '\n';
    return 0;
}

int cmdDoctor()
{
    int failures = 0, warnings = 0;
    const auto ok = [](const QString &label, const QString &detail = QString()) {
        out() << "[ok]   " << label << (detail.isEmpty() ? QString() : QStringLiteral(": ") + detail) << '\n';
    };
    const auto warn = [&warnings](const QString &label, const QString &detail = QString()) {
        ++warnings;
        out() << "[warn] " << label << (detail.isEmpty() ? QString() : QStringLiteral(": ") + detail) << '\n';
    };
    const auto fail = [&failures](const QString &label, const QString &detail = QString()) {
        ++failures;
        out() << "[fail] " << label << (detail.isEmpty() ? QString() : QStringLiteral(": ") + detail) << '\n';
    };

    out() << "Lerp doctor\n";
    out() << "root: " << root << "\n\n";

    QString error;
    Manifest manifest = Manifest::locate(&error);
    if (manifest.load(&error) && manifest.validate() == 0)
        ok(QStringLiteral("manifest.toml validates"));
    else
        fail(QStringLiteral("manifest.toml validation failed"));

    for (const QString &command : {QStringLiteral("qs"), QStringLiteral("hyprctl"),
                                   QStringLiteral("jq")}) {
        if (commandExists(command))
            ok(QStringLiteral("%1 found").arg(command));
        else
            fail(QStringLiteral("%1 missing").arg(command));
    }

    const QString dataDir = dataHome();
    if (commandExists(QStringLiteral("pkg-config")) && !hyprVersion().isEmpty()) {
        ok(QStringLiteral("Hyprland headers"), hyprVersion());
        const QString stamp = read(dataDir + QStringLiteral("/hyprdecor/built-for"));
        if (stamp.isEmpty())
            warn(QStringLiteral("window plugin has not been built"), QStringLiteral("run build-hyprdecor"));
        else if (stamp.split(QLatin1Char(' ')).first() != hyprVersion())
            warn(QStringLiteral("window plugin stamp differs from Hyprland"),
                 QStringLiteral("%1 != %2").arg(stamp.split(QLatin1Char(' ')).first(), hyprVersion()));
        else
            ok(QStringLiteral("window plugin stamp matches Hyprland"));
    } else {
        warn(QStringLiteral("Hyprland headers not found"), QStringLiteral("the window plugin cannot build"));
    }

    if (commandExists(QStringLiteral("g++")))
        ok(QStringLiteral("g++ found"));
    else
        warn(QStringLiteral("g++ missing"), QStringLiteral("build the plugin on another machine or install base-devel"));
    for (const auto &pair : {qMakePair(QStringLiteral("cmake"), QStringLiteral("the settings core build")),
                             qMakePair(QStringLiteral("ninja"), QStringLiteral("the settings core build"))}) {
        if (commandExists(pair.first))
            ok(QStringLiteral("%1 found").arg(pair.first));
        else
            fail(QStringLiteral("%1 missing").arg(pair.first), pair.second);
    }

    const QString settingscore = dataDir + QStringLiteral("/lerp/qml/SettingsCore/qmldir");
    if (QFileInfo::exists(settingscore)) {
        ok(QStringLiteral("SettingsCore QML module"), QFileInfo(settingscore).absolutePath());
        const QString schema = findSchemaDefaults(root);
        QString stamp = QFileInfo(settingscore).absolutePath() + QStringLiteral("/libsettingscore.so");
        if (!QFileInfo::exists(stamp))
            stamp = settingscore;
        if (QFileInfo::exists(schema) && QFileInfo(schema).lastModified() > QFileInfo(stamp).lastModified())
            warn(QStringLiteral("SettingsCore module is stale"),
                 QStringLiteral("rebuild it: settings-core/build.sh --test --prefix ")
                     + QFileInfo(QFileInfo(settingscore).absolutePath()).absolutePath());
        else
            ok(QStringLiteral("SettingsCore schema is current"));
    } else {
        fail(QStringLiteral("SettingsCore QML module missing"),
             QStringLiteral("run ./install.sh or settings-core/build.sh --prefix ")
                 + dataDir + QStringLiteral("/lerp/qml"));
    }

    const QString qsbPath = findQsb();
    if (!qsbPath.isEmpty())
        ok(QStringLiteral("qsb found"), qsbPath);
    else
        warn(QStringLiteral("qsb missing"), QStringLiteral("the shell falls back to cached shaders or Normal Blur"));

    if (pluginLoaded())
        ok(QStringLiteral("hyprdecor is loaded in the running Hyprland"));
    else if (commandExists(QStringLiteral("hyprctl")))
        warn(QStringLiteral("hyprdecor is not loaded"), QStringLiteral("reload with lerp-reload or log in again"));

    if (pgrep(QStringLiteral("(^|/)(qs|quickshell)( .*)? (-c|--config) Lerp( |$)")))
        ok(QStringLiteral("Lerp process is running"));
    else
        warn(QStringLiteral("Lerp is not running"), QStringLiteral("start it with lerp-start"));

    for (const QString &command : {
             QStringLiteral("grim"), QStringLiteral("slurp"), QStringLiteral("wl-copy"),
             QStringLiteral("cliphist"), QStringLiteral("notify-send"),
             QStringLiteral("brightnessctl"), QStringLiteral("wpctl"), QStringLiteral("hypridle"),
             QStringLiteral("flatpak"), QStringLiteral("powerprofilesctl"),
             QStringLiteral("gsettings"), QStringLiteral("xdg-user-dir"), QStringLiteral("fc-match"),
             QStringLiteral("magick"), QStringLiteral("kitty"), QStringLiteral("nautilus"),
             QStringLiteral("zen-browser"), QStringLiteral("wtype"), QStringLiteral("fcitx5"),
             QStringLiteral("fcitx5-remote"), QStringLiteral("sensors"),
             QStringLiteral("system-config-printer"), QStringLiteral("gnome-keyring-daemon"),
             QStringLiteral("cupsd"), QStringLiteral("orca")}) {
        if (!commandExists(command))
            warn(QStringLiteral("optional tool missing: %1").arg(command));
    }
    if (!commandExists(QStringLiteral("nc")))
        warn(QStringLiteral("optional tool missing: nc"));

    out() << '\n';
    if (failures) {
        out() << failures << " failure(s), " << warnings << " warning(s)\n";
        return 1;
    }
    out() << "no failures, " << warnings << " warning(s)\n";
    return 0;
}

QString helpText()
{
    return QStringLiteral(
        "lerp-rice: small CLI for this dotfiles repository.\n\n"
        "It is not a package manager. It reads manifest.toml, delegates mutating work to\n"
        "install.sh/uninstall.sh/scripts/export.sh, and offers read-only diagnostics.\n\n"
        "    lerp-rice install [install.sh flags]\n"
        "    lerp-rice uninstall [uninstall.sh flags]\n"
        "    lerp-rice update [--dry-run]     sync live machine -> repo (export.sh)\n"
        "    lerp-rice export [--dry-run]     alias for update\n"
        "    lerp-rice doctor                 dependency / install / plugin checks\n"
        "    lerp-rice status                 version, paths, running state\n"
        "    lerp-rice list                   components from manifest.toml\n"
        "    lerp-rice version");
}

} // namespace

int riceMain(const QStringList &arguments)
{
    root = Manifest::rootFromExecutable();
    if (arguments.isEmpty() || arguments.first() == QLatin1String("-h")
        || arguments.first() == QLatin1String("--help")
        || arguments.first() == QLatin1String("help")) {
        out() << helpText() << '\n';
        return 0;
    }
    const QString command = arguments.first();
    const QStringList rest = arguments.mid(1);
    if (command == QLatin1String("install"))
        return execScript(root + QStringLiteral("/install.sh"), rest);
    if (command == QLatin1String("uninstall"))
        return execScript(root + QStringLiteral("/uninstall.sh"), rest);
    if (command == QLatin1String("update") || command == QLatin1String("export")
        || command == QLatin1String("sync"))
        return execScript(root + QStringLiteral("/scripts/export.sh"), rest);
    if (command == QLatin1String("list") || command == QLatin1String("components"))
        return manifestMain({QStringLiteral("list")});
    if (command == QLatin1String("status"))
        return cmdStatus();
    if (command == QLatin1String("doctor"))
        return cmdDoctor();
    if (command == QLatin1String("version") || command == QLatin1String("--version")
        || command == QLatin1String("-v")) {
        out() << manifestVersion() << '\n';
        return 0;
    }
    err() << "error: unknown command: " << command << '\n';
    err() << "try: lerp-rice --help\n";
    return 2;
}
