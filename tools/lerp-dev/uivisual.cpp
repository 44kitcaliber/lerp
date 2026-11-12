#include "uivisual.h"

#include "imageops.h"
#include "io.h"
#include "manifest.h"
#include "util.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QProcess>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QTextStream>

namespace {

QString findQml()
{
    for (const QString &name : {QStringLiteral("qml6"), QStringLiteral("/usr/lib/qt6/bin/qml6"),
                                QStringLiteral("/usr/lib/x86_64-linux-gnu/qt6/bin/qml6"),
                                QStringLiteral("qml"), QStringLiteral("/usr/lib/qt6/bin/qml"),
                                QStringLiteral("/usr/lib/x86_64-linux-gnu/qt6/bin/qml")}) {
        if (name.contains(QLatin1Char('/'))) {
            if (QFileInfo(name).isExecutable())
                return name;
            continue;
        }
        const QString found = QStandardPaths::findExecutable(name);
        if (!found.isEmpty())
            return found;
    }
    return {};
}

QString qtVersion(const QString &qml)
{
    QProcess process;
    process.start(qml, {QStringLiteral("--version")});
    process.waitForFinished(20000);
    const QString text = QString::fromUtf8(process.readAllStandardOutput()
                                           + process.readAllStandardError()).trimmed();
    return text.split(QLatin1Char('\n')).value(0);
}

bool fontAvailable(const QString &family)
{
    const QString fcMatch = QStandardPaths::findExecutable(QStringLiteral("fc-match"));
    if (fcMatch.isEmpty())
        return true;   // cannot answer: do not skip
    QProcess process;
    process.start(fcMatch, {QStringLiteral("-f"), QStringLiteral("%{family}"), family});
    process.waitForFinished(10000);
    if (process.exitCode() != 0)
        return true;
    return QString::fromUtf8(process.readAllStandardOutput()).toLower()
        .contains(family.toLower());
}

bool render(const QString &qml, const QString &uiRoot, const QString &destination,
            const QString &qmlPath, const QString &backend, const QStringList &extraArguments)
{
    QTemporaryDir importRoot;
    if (!importRoot.isValid())
        return false;
    if (!QFile::link(uiRoot + QStringLiteral("/ui"), importRoot.filePath(QStringLiteral("UI"))))
        return false;
    QProcessEnvironment environment = QProcessEnvironment::systemEnvironment();
    environment.insert(QStringLiteral("QT_QPA_PLATFORM"), QStringLiteral("offscreen"));
    environment.insert(QStringLiteral("QT_QUICK_BACKEND"), backend);
    environment.insert(QStringLiteral("QSG_RHI_BACKEND"), backend);
    if (backend == QStringLiteral("opengl"))
        environment.insert(QStringLiteral("LIBGL_ALWAYS_SOFTWARE"), QStringLiteral("1"));
    environment.insert(QStringLiteral("QT_ASSUME_STDERR_HAS_CONSOLE"), QStringLiteral("1"));
    environment.insert(QStringLiteral("QML_IMPORT_PATH"), importRoot.path());

    QStringList processArguments = {QStringLiteral("-I"), importRoot.path(), qmlPath, QStringLiteral("--"),
                                    QStringLiteral("--out"), destination};
    processArguments += extraArguments;

    QProcess process;
    process.setProcessEnvironment(environment);
    process.start(qml, processArguments);
    if (!process.waitForFinished(90000)) {
        process.kill();
        err() << "ui-visual: render timed out\n";
        return false;
    }
    if (process.exitCode() != 0 || !QFileInfo::exists(destination)) {
        const QString stdoutText = QString::fromUtf8(process.readAllStandardOutput()).trimmed();
        const QString stderrText = QString::fromUtf8(process.readAllStandardError()).trimmed();
        if (!stdoutText.isEmpty())
            err() << stdoutText << '\n';
        if (!stderrText.isEmpty())
            err() << stderrText << '\n';
        err() << QStringLiteral("ui-visual: render failed (exit %1, output %2)\n")
                     .arg(process.exitCode())
                     .arg(QFileInfo::exists(destination) ? QStringLiteral("present")
                                                         : QStringLiteral("missing"));
        return false;
    }
    return true;
}

} // namespace

int uiVisualMain(const QStringList &arguments)
{
    QString golden;
    QString outputPath;
    double tolerance = 0.6;
    int pixelThreshold = 16;
    bool update = false;
    bool check = false;
    QString qmlArgument;
    QString backend = QStringLiteral("software");
    QString shaderPath;
    QString backdropPath;
    const QString root = Manifest::rootFromExecutable();
    QString shellBase;
    const QString uiRoot = findClassicUiRoot(root, &shellBase);

    for (int i = 0; i < arguments.size(); ++i) {
        const QString &argument = arguments.at(i);
        if (argument == QLatin1String("--check")) check = true;
        else if (argument == QLatin1String("--update")) update = true;
        else if (i + 1 < arguments.size() && argument == QLatin1String("--out"))
            outputPath = arguments.at(++i);
        else if (i + 1 < arguments.size() && argument == QLatin1String("--qml"))
            qmlArgument = arguments.at(++i);
        else if (i + 1 < arguments.size() && argument == QLatin1String("--backend"))
            backend = arguments.at(++i);
        else if (i + 1 < arguments.size() && argument == QLatin1String("--shader"))
            shaderPath = arguments.at(++i);
        else if (i + 1 < arguments.size() && argument == QLatin1String("--backdrop"))
            backdropPath = arguments.at(++i);
        else if (i + 1 < arguments.size() && argument == QLatin1String("--golden"))
            golden = arguments.at(++i);
        else if (i + 1 < arguments.size() && argument == QLatin1String("--tolerance"))
            tolerance = arguments.at(++i).toDouble();
        else if (i + 1 < arguments.size() && argument == QLatin1String("--pixel-threshold"))
            pixelThreshold = arguments.at(++i).toInt();
        else {
            err() << "ui-visual: unknown argument: " << argument << '\n';
            return 2;
        }
    }
    if (tolerance < 0 || tolerance > 100) {
        err() << "ui-visual: --tolerance must be between 0 and 100\n";
        return 2;
    }
    if (pixelThreshold < 0 || pixelThreshold > 255) {
        err() << "ui-visual: --pixel-threshold must be between 0 and 255\n";
        return 2;
    }
    if (update && check) {
        err() << "ui-visual: --check and --update are mutually exclusive\n";
        return 2;
    }
    if (backend != QStringLiteral("software") && backend != QStringLiteral("opengl")) {
        err() << "ui-visual: --backend must be software or opengl\n";
        return 2;
    }

    QString qmlPath = qmlArgument.isEmpty() ? uiRoot + QStringLiteral("/tests/ui-visual.qml") : qmlArgument;
    if (!QFileInfo(qmlPath).isAbsolute())
        qmlPath = uiRoot + QStringLiteral("/") + qmlPath;

    if (golden.isEmpty()) {
        const QString BASE = QFileInfo(qmlPath).completeBaseName();
        golden = uiRoot + QStringLiteral("/tools/goldens/")
            + (BASE == QStringLiteral("ui-visual") ? QStringLiteral("ui.png") : BASE + QStringLiteral(".png"));
    }

    const auto resolveAsset = [&shellBase, &root, &uiRoot](const QString &input) {
        if (QFileInfo(input).isAbsolute())
            return input;
        for (const QString &base : {QDir::currentPath(), shellBase, root, uiRoot}) {
            const QString candidate = QDir(base).filePath(input);
            if (QFileInfo::exists(candidate))
                return candidate;
        }
        return QDir(uiRoot).filePath(input);
    };

    QString resolvedShader;
    if (!shaderPath.isEmpty())
        resolvedShader = resolveAsset(shaderPath);
    QString resolvedBackdrop;
    if (!backdropPath.isEmpty())
        resolvedBackdrop = resolveAsset(backdropPath);

    const QString qml = findQml();
    if (qml.isEmpty()) {
        out() << "ui-visual: no Qt Quick runtime (skipped)\n";
        return 0;
    }
    const QString version = qtVersion(qml);
    if (!version.contains(QLatin1String("6."))) {
        out() << "ui-visual: no Qt6 runtime at " << qml << " (skipped)\n";
        return 0;
    }
    if (!fontAvailable(QStringLiteral("DejaVu Sans"))) {
        out() << "ui-visual: font 'DejaVu Sans' unavailable (skipped)\n";
        return 0;
    }

    QTemporaryDir ownedTemp;
    QString destination = outputPath;
    if (destination.isEmpty()) {
        if (!ownedTemp.isValid())
            return 1;
        destination = ownedTemp.filePath(QStringLiteral("ui.png"));
    } else {
        QDir().mkpath(QFileInfo(destination).absolutePath());
    }
    QString compiledShader;
    QTemporaryDir shaderDir;
    if (!resolvedShader.isEmpty()) {
        if (QFileInfo(resolvedShader).suffix() == QStringLiteral("qsb"))
            compiledShader = resolvedShader;
        else {
            const QString qsb = findQsb();
            if (qsb.isEmpty()) {
                out() << "ui-visual: no qsb (skipped)\n";
                return 0;
            }
            if (!shaderDir.isValid())
                return 1;
            compiledShader = shaderDir.filePath(QStringLiteral("shader.frag.qsb"));
            QProcess shaderProcess;
            shaderProcess.start(qsb, {QStringLiteral("--qt6"), QStringLiteral("-o"), compiledShader, resolvedShader});
            if (!shaderProcess.waitForFinished(30000) || shaderProcess.exitCode() != 0) {
                err() << "ui-visual: shader compile failed: "
                      << QString::fromUtf8(shaderProcess.readAllStandardError()).trimmed() << '\n';
                return 1;
            }
        }
    }

    QStringList extraArguments;
    if (!compiledShader.isEmpty())
        extraArguments << QStringLiteral("--shader") << compiledShader;
    if (!resolvedBackdrop.isEmpty())
        extraArguments << QStringLiteral("--backdrop") << resolvedBackdrop;

    if (!render(qml, uiRoot, destination, qmlPath, backend, extraArguments))
        return 1;
    out() << "ui-visual: rendered " << QFileInfo(destination).fileName() << " with "
          << version << " (font DejaVu Sans)\n";
    if (update) {
        QDir().mkpath(QFileInfo(golden).absolutePath());
        QFile::remove(golden);
        if (!QFile::copy(destination, golden)) {
            err() << "ui-visual: cannot update " << golden << '\n';
            return 1;
        }
        out() << "ui-visual: golden updated: " << golden << '\n';
        return 0;
    }
    if (!QFileInfo::exists(golden)) {
        err() << "ui-visual: no golden at " << golden << "\n"
              << "  Generate one deliberately on the reference Qt/font stack:\n"
              << "    ui-visual --update\n";
        return 1;
    }
    return compareImages(golden, destination, QStringLiteral("ui-visual"), tolerance,
                         pixelThreshold,
                         QStringLiteral("layout, theme, font or rendering changed"), 1);
}
