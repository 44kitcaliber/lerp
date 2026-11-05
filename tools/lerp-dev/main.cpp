#include "bench.h"
#include "catalog.h"
#include "checks.h"
#include "imageops.h"
#include "io.h"
#include "keybinds.h"
#include "manifest.h"
#include "sanitize.h"
#include "plugin.h"
#include "rice.h"
#include "sounds.h"
#include "socket.h"
#include "theme.h"
#include "tone.h"
#include "uivisual.h"

#include <QCoreApplication>
#include <QStringList>
#include <QTextStream>

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    QCoreApplication::setApplicationName(QStringLiteral("lerp-dev"));

    QStringList arguments = app.arguments();
    if (!arguments.isEmpty())
        arguments.takeFirst();
    int code = 2;
    if (arguments.isEmpty() || arguments.first() == QLatin1String("--help")
        || arguments.first() == QLatin1String("-h")) {
        err() << "usage: lerp-dev <command> [args]\n"
                 "commands: bench, manifest, lua-check, timer-check, naming-check, license-check, "
                 "motion-literal-check, export-scan, sanitize-config, sanitize-env, strip-user-block, merge-user-block, remove-hypridle-hook, enable-sleep-lock, rice, tone, keybinds, theme, sounds, ui-visual, plugin, plugin-lint, catalog\n";
    } else {
        const QString command = arguments.takeFirst();
        if (command == QLatin1String("bench"))
            code = benchMain(arguments);
        else if (command == QLatin1String("manifest"))
            code = manifestMain(arguments);
        else if (command == QLatin1String("lua-check"))
            code = luaCheckMain(arguments);
        else if (command == QLatin1String("timer-check"))
            code = timerCheckMain(arguments);
        else if (command == QLatin1String("naming-check"))
            code = namingCheckMain(arguments);
        else if (command == QLatin1String("license-check"))
            code = licenseCheckMain(arguments);
        else if (command == QLatin1String("motion-literal-check"))
            code = motionCheckMain(arguments);
        else if (command == QLatin1String("export-scan"))
            code = exportScanMain(arguments);
        else if (command == QLatin1String("sanitize-config"))
            code = sanitizeConfigMain(arguments);
        else if (command == QLatin1String("sanitize-env"))
            code = sanitizeEnvMain(arguments);
        else if (command == QLatin1String("strip-user-block"))
            code = stripUserBlockMain(arguments);
        else if (command == QLatin1String("merge-user-block"))
            code = mergeUserBlockMain(arguments);
        else if (command == QLatin1String("remove-hypridle-hook"))
            code = removeHypridleHookMain(arguments);
        else if (command == QLatin1String("enable-sleep-lock"))
            code = enableSleepLockMain(arguments);
        else if (command == QLatin1String("rice"))
            code = riceMain(arguments);
        else if (command == QLatin1String("tone"))
            code = toneMain(arguments);
        else if (command == QLatin1String("keybinds"))
            code = keybindsMain(arguments);
        else if (command == QLatin1String("theme"))
            code = themeMain(arguments);
        else if (command == QLatin1String("sounds"))
            code = soundsMain(arguments);
        else if (command == QLatin1String("ui-visual"))
            code = uiVisualMain(arguments);
        else if (command == QLatin1String("image-compare"))
            code = imageCompareMain(arguments);
        else if (command == QLatin1String("image-crop"))
            code = imageCropMain(arguments);
        else if (command == QLatin1String("plugin"))
            code = pluginMain(arguments);
        else if (command == QLatin1String("plugin-lint"))
            code = pluginLintMain(arguments);
        else if (command == QLatin1String("catalog"))
            code = catalogMain(arguments);
        else if (command == QLatin1String("socket-hold"))
            code = socketHoldMain(arguments);
        else
            err() << "lerp-dev: unknown command: " << command << "\n";
    }
    err().flush();
    out().flush();
    return code;
}
