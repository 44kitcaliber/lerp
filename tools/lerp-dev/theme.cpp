#include "theme.h"

#include "io.h"
#include "jsonutil.h"
#include "manifest.h"
#include "util.h"

#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>
#include <QStandardPaths>
#include <QRegularExpression>
#include <QSet>
#include <QTextStream>

#include <unistd.h>

#include <algorithm>
#include <cmath>

namespace {

const QString kProgram = QStringLiteral("lerp-theme");
const QStringList kPaletteKeys = {
    QStringLiteral("accent"), QStringLiteral("background"), QStringLiteral("surface"),
    QStringLiteral("foreground"), QStringLiteral("muted"), QStringLiteral("red"),
    QStringLiteral("green"), QStringLiteral("yellow"), QStringLiteral("blue"),
    QStringLiteral("magenta"), QStringLiteral("cyan"),
};

struct ThemeError {
    QString message;
};

[[noreturn]] void fail(const QString &message)
{
    throw ThemeError{message};
}

void warn(const QString &message)
{
    err() << kProgram << ": warning: " << message << '\n';
}

QString stateFile() { return stateHome() + QStringLiteral("/lerp/theme.json"); }
QString generatedStateDir() { return stateHome() + QStringLiteral("/lerp/theme"); }

QString readText(const QString &path, const QString &kind, bool limit = true)
{
    const QFileInfo info(path);
    if (info.isSymLink())
        fail(QStringLiteral("refusing symlink %1: %2").arg(kind, path));
    if (!info.isFile())
        fail(QStringLiteral("%1 is not a regular file: %2").arg(kind, path));
    if (limit && info.size() > 512 * 1024)
        fail(QStringLiteral("%1 is too large: %2").arg(kind, path));
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        fail(QStringLiteral("cannot read %1 %2: %3").arg(kind, path, file.errorString()));
    return QString::fromUtf8(file.readAll());
}

// colour maths

struct Rgb {
    double r, g, b;
};

bool validHex(const QString &value)
{
    static const QRegularExpression hex(QStringLiteral("^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$"));
    return hex.match(value).hasMatch();
}

QString normalizeHex(const QJsonValue &value, const QString &key, const QString &where)
{
    if (!value.isString())
        fail(QStringLiteral("%1: '%2' must be a hex colour string").arg(where, key));
    QString raw = value.toString().trimmed().toLower();
    if (!validHex(raw))
        fail(QStringLiteral("%1: '%2' is not a valid #rgb/#rrggbb colour: '%3'")
                 .arg(where, key, value.toString()));
    if (raw.size() == 4) {
        raw = QLatin1Char('#') + QString(raw.at(1)) + raw.at(1) + raw.at(2) + raw.at(2)
            + raw.at(3) + raw.at(3);
    }
    return raw;
}

Rgb hexToRgb(const QString &value)
{
    QString text = value;
    if (text.size() == 4) {
        text = QLatin1Char('#') + QString(text.at(1)) + text.at(1) + text.at(2) + text.at(2)
            + text.at(3) + text.at(3);
    }
    Rgb rgb;
    rgb.r = text.mid(1, 2).toInt(nullptr, 16);
    rgb.g = text.mid(3, 2).toInt(nullptr, 16);
    rgb.b = text.mid(5, 2).toInt(nullptr, 16);
    return rgb;
}

QString rgbToHex(const Rgb &rgb)
{
    const auto channel = [](double value) {
        return qBound(0, int(std::nearbyint(value)), 255);
    };
    return QStringLiteral("#%1%2%3")
        .arg(channel(rgb.r), 2, 16, QLatin1Char('0'))
        .arg(channel(rgb.g), 2, 16, QLatin1Char('0'))
        .arg(channel(rgb.b), 2, 16, QLatin1Char('0'));
}

QString mix(const QString &a, const QString &b, double t)
{
    const Rgb left = hexToRgb(a);
    const Rgb right = hexToRgb(b);
    t = qBound(0.0, t, 1.0);
    return rgbToHex({left.r + (right.r - left.r) * t,
                     left.g + (right.g - left.g) * t,
                     left.b + (right.b - left.b) * t});
}

double relativeLuminance(const QString &value)
{
    const auto channel = [](double part) {
        const double c = part / 255.0;
        return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
    };
    const Rgb rgb = hexToRgb(value);
    return 0.2126 * channel(rgb.r) + 0.7152 * channel(rgb.g) + 0.0722 * channel(rgb.b);
}

double contrastRatio(const QString &a, const QString &b)
{
    const double la = relativeLuminance(a);
    const double lb = relativeLuminance(b);
    const double light = qMax(la, lb);
    const double dark = qMin(la, lb);
    return (light + 0.05) / (dark + 0.05);
}

QString readableOn(const QString &background)
{
    return contrastRatio(QStringLiteral("#ffffff"), background)
            >= contrastRatio(QStringLiteral("#000000"), background)
        ? QStringLiteral("#ffffff") : QStringLiteral("#000000");
}

struct Hls {
    double h, l, s;
};

Hls rgbToHls(const Rgb &rgb)
{
    const double r = rgb.r / 255.0, g = rgb.g / 255.0, b = rgb.b / 255.0;
    const double max = qMax(r, qMax(g, b));
    const double min = qMin(r, qMin(g, b));
    const double light = (max + min) / 2.0;
    double hue = 0.0, saturation = 0.0;
    if (max != min) {
        const double delta = max - min;
        saturation = light > 0.5 ? delta / (2.0 - max - min) : delta / (max + min);
        if (max == r)
            hue = (g - b) / delta + (g < b ? 6.0 : 0.0);
        else if (max == g)
            hue = (b - r) / delta + 2.0;
        else
            hue = (r - g) / delta + 4.0;
        hue /= 6.0;
    }
    return {hue, light, saturation};
}

Rgb hlsToRgb(const Hls &hls)
{
    if (hls.s == 0.0) {
        const double value = hls.l * 255.0;
        return {value, value, value};
    }
    const double m2 = hls.l <= 0.5 ? hls.l * (1.0 + hls.s)
                                   : hls.l + hls.s - hls.l * hls.s;
    const double m1 = 2.0 * hls.l - m2;
    const auto hueToRgb = [&](double hue) {
        hue = hue < 0 ? hue + 1 : (hue > 1 ? hue - 1 : hue);
        if (hue < 1.0 / 6.0)
            return m1 + (m2 - m1) * hue * 6.0;
        if (hue < 0.5)
            return m2;
        if (hue < 2.0 / 3.0)
            return m1 + (m2 - m1) * (2.0 / 3.0 - hue) * 6.0;
        return m1;
    };
    return {hueToRgb(hls.h + 1.0 / 3.0) * 255.0,
            hueToRgb(hls.h) * 255.0,
            hueToRgb(hls.h - 1.0 / 3.0) * 255.0};
}

QString ensureContrast(const QString &foreground, const QString &background,
                       double minimum = 4.5)
{
    if (contrastRatio(foreground, background) >= minimum)
        return foreground;
    const Hls hls = rgbToHls(hexToRgb(foreground));
    const int direction = relativeLuminance(background) < 0.5 ? 1 : -1;
    for (int attempt = 1; attempt <= 50; ++attempt) {
        for (int sign : {direction, -direction}) {
            const double lightness = qBound(0.03, hls.l + sign * 0.02 * attempt, 0.97);
            const Rgb rgb = hlsToRgb({hls.h, lightness, hls.s});
            const QString candidate = rgbToHex(rgb);
            if (contrastRatio(candidate, background) >= minimum)
                return candidate;
        }
    }
    return {};
}

QString adjustedAccent(const QString &accent, const QString &background,
                       const QString &fallback)
{
    for (double minimum : {4.5, 3.0}) {
        const QString result = ensureContrast(accent, background, minimum);
        if (!result.isEmpty())
            return result;
    }
    if (!fallback.isEmpty()) {
        for (double minimum : {4.5, 3.0}) {
            const QString result = ensureContrast(fallback, background, minimum);
            if (!result.isEmpty())
                return result;
        }
        return fallback;
    }
    return relativeLuminance(background) < 0.5 ? QStringLiteral("#0a84ff")
                                               : QStringLiteral("#1a73e8");
}

QString hueColor(double hue, double saturation, double lightness, const QString &background)
{
    const QString base = rgbToHex(hlsToRgb({hue, lightness, saturation}));
    const QString checked = ensureContrast(base, background, 3.0);
    return checked.isEmpty() ? base : checked;
}

// themes

QString selfPath()
{
    const QString raw = qEnvironmentVariable("LERP_THEME_SELF");
    if (!raw.isEmpty())
        return QFileInfo(raw).absoluteFilePath();
    return QCoreApplication::applicationFilePath();
}

QString repoRoot()
{
    const QFileInfo self(selfPath());
    const QString candidate = QDir::cleanPath(self.absolutePath() + QStringLiteral("/../.."));
    if (QFileInfo(candidate + QStringLiteral("/config/themes")).isDir())
        return candidate;
    if (QFileInfo(QDir::currentPath() + QStringLiteral("/config/themes")).isDir())
        return QDir::currentPath();
    return {};
}

QStringList themeRoots()
{
    QStringList roots;
    const QString env = qEnvironmentVariable("LERP_THEME_DIR");
    if (!env.isEmpty())
        for (const QString &part : env.split(QLatin1Char(':'), Qt::SkipEmptyParts))
            roots << part;
    roots << configHome() + QStringLiteral("/lerp/themes");
    roots << dataHome() + QStringLiteral("/lerp/themes");
    const QString repo = repoRoot();
    if (!repo.isEmpty())
        roots << repo + QStringLiteral("/config/themes");
    roots << configHome() + QStringLiteral("/quickshell/Lerp/themes");
    QStringList deduped;
    QSet<QString> seen;
    for (const QString &root : roots) {
        const QString absolute = QDir::cleanPath(QFileInfo(root).absoluteFilePath());
        const QString key = absolute.toLower();
        if (!seen.contains(key)) {
            seen.insert(key);
            deduped << absolute;
        }
    }
    return deduped;
}

bool validId(const QString &value)
{
    static const QRegularExpression id(QStringLiteral("^[A-Za-z0-9][A-Za-z0-9._-]*$"));
    return id.match(value).hasMatch();
}

QString validateDisplayName(const QJsonValue &value, const QString &where)
{
    if (!value.isString() || value.toString().trimmed().isEmpty())
        fail(QStringLiteral("%1: 'name' must be a non-empty string").arg(where));
    const QString name = value.toString();
    if (name.size() > 80)
        fail(QStringLiteral("%1: 'name' is too long").arg(where));
    const QString safe = QStringLiteral(" ._+-(),'&");
    for (const QChar c : name) {
        if (c.unicode() < 32 || c.unicode() == 127)
            fail(QStringLiteral("%1: 'name' contains control characters").arg(where));
        if (!c.isLetterOrNumber() && !safe.contains(c))
            fail(QStringLiteral("%1: 'name' contains unsafe characters").arg(where));
    }
    return name;
}

QJsonObject loadThemeFile(const QString &path, const QString &themeId)
{
    const QFileInfo info(path);
    if (info.isSymLink())
        fail(QStringLiteral("refusing symlink theme file: %1").arg(path));
    if (!info.isFile())
        fail(QStringLiteral("theme is not a regular file: %1").arg(path));
    if (info.size() > 512 * 1024)
        fail(QStringLiteral("theme file is too large: %1").arg(path));
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        fail(QStringLiteral("invalid theme JSON in %1: %2").arg(path, file.errorString()));
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll(), &error);
    if (error.error != QJsonParseError::NoError || !document.isObject())
        fail(QStringLiteral("invalid theme JSON in %1: %2").arg(path, error.errorString()));
    const QJsonObject data = document.object();
    QStringList required = {QStringLiteral("name"), QStringLiteral("dark")};
    required += kPaletteKeys;
    QStringList missing;
    for (const QString &key : required)
        if (!data.contains(key))
            missing << key;
    if (!missing.isEmpty())
        fail(QStringLiteral("%1: missing required key(s): %2").arg(path, missing.join(QStringLiteral(", "))));
    if (!data.value(QStringLiteral("dark")).isBool())
        fail(QStringLiteral("%1: 'dark' must be true or false").arg(path));
    QJsonObject theme;
    theme.insert(QStringLiteral("id"), themeId);
    theme.insert(QStringLiteral("name"), validateDisplayName(data.value(QStringLiteral("name")), path));
    theme.insert(QStringLiteral("dark"), data.value(QStringLiteral("dark")).toBool());
    for (const QString &key : kPaletteKeys)
        theme.insert(key, normalizeHex(data.value(key), key, path));
    return theme;
}

struct ThemeEntry {
    QString id;
    QString path;
};

QList<ThemeEntry> themeEntries()
{
    QList<ThemeEntry> entries;
    QSet<QString> seen;
    for (const QString &root : themeRoots()) {
        if (QFileInfo(root).isSymLink()) {
            warn(QStringLiteral("ignoring symlinked theme directory: %1").arg(root));
            continue;
        }
        for (const QString &sub : {QString(), QStringLiteral("palettes")}) {
            const QString directory = sub.isEmpty() ? root : root + QLatin1Char('/') + sub;
            const QFileInfo dirInfo(directory);
            if (!dirInfo.isDir() || dirInfo.isSymLink())
                continue;
            QStringList names = QDir(directory).entryList({QStringLiteral("*.json")},
                                                          QDir::Files, QDir::Name);
            for (const QString &name : names) {
                const QString stem = QFileInfo(name).completeBaseName();
                if (!validId(stem)) {
                    warn(QStringLiteral("ignoring theme with unsafe file name: %1").arg(name));
                    continue;
                }
                if (seen.contains(stem))
                    continue;
                seen.insert(stem);
                entries.append({stem, directory + QLatin1Char('/') + name});
            }
        }
    }
    return entries;
}

QJsonObject findTheme(const QString &rawName)
{
    QString name = rawName;
    if (!validId(name) || name == QLatin1String(".") || name == QLatin1String(".."))
        fail(QStringLiteral("invalid theme name: '%1'").arg(rawName));
    for (const ThemeEntry &entry : themeEntries())
        if (entry.id == name)
            return loadThemeFile(entry.path, entry.id);
    QStringList searched;
    for (const QString &root : themeRoots())
        searched << root;
    fail(QStringLiteral("theme not found: %1 (searched: %2)")
             .arg(name, searched.join(QStringLiteral(", "))));
}

// values and templates

QString qtColors(const QJsonObject &theme, const QString &variant)
{
    QString background = theme.value(QStringLiteral("background")).toString();
    QString surface = theme.value(QStringLiteral("surface")).toString();
    QString foreground = theme.value(QStringLiteral("foreground")).toString();
    const QString accent = theme.value(QStringLiteral("accent")).toString();
    QString high = accent;
    QString highText = readableOn(accent);
    QString text = foreground;
    if (variant == QLatin1String("inactive")) {
        high = mix(accent, background, 0.35);
        highText = foreground;
        text = mix(foreground, background, 0.15);
    } else if (variant == QLatin1String("disabled")) {
        background = mix(background, surface, 0.5);
        surface = mix(surface, background, 0.5);
        text = mix(foreground, background, 0.55);
        high = mix(accent, background, 0.7);
        highText = mix(foreground, background, 0.6);
    }
    const QStringList roles = {
        foreground, surface, mix(surface, QStringLiteral("#ffffff"), 0.25),
        mix(surface, QStringLiteral("#ffffff"), 0.12),
        mix(background, QStringLiteral("#000000"), 0.25),
        mix(background, surface, 0.5), text, readableOn(background), text, surface,
        background, mix(background, QStringLiteral("#000000"), 0.5), high, highText,
        theme.value(QStringLiteral("blue")).toString(),
        theme.value(QStringLiteral("magenta")).toString(), surface, surface, surface,
        foreground, theme.value(QStringLiteral("muted")).toString(), accent,
    };
    QStringList formatted;
    for (const QString &role : roles)
        formatted << QStringLiteral("#ff") + role.mid(1).toLower();
    return formatted.join(QStringLiteral(", "));
}

QHash<QString, QString> buildValues(const QJsonObject &theme)
{
    QHash<QString, QString> values;
    for (const QString &key : kPaletteKeys)
        values.insert(key, theme.value(key).toString());
    values.insert(QStringLiteral("name"), theme.value(QStringLiteral("name")).toString());
    values.insert(QStringLiteral("id"), theme.value(QStringLiteral("id")).toString());
    const bool dark = theme.value(QStringLiteral("dark")).toBool();
    values.insert(QStringLiteral("mode"), dark ? QStringLiteral("dark") : QStringLiteral("light"));
    values.insert(QStringLiteral("dark"), dark ? QStringLiteral("true") : QStringLiteral("false"));
    values.insert(QStringLiteral("generated_by"), QStringLiteral("lerp-theme"));
    const QString accentForeground = readableOn(theme.value(QStringLiteral("accent")).toString());
    values.insert(QStringLiteral("accent_foreground"), accentForeground);
    values.insert(QStringLiteral("selection_background"), theme.value(QStringLiteral("accent")).toString());
    values.insert(QStringLiteral("selection_foreground"), accentForeground);
    values.insert(QStringLiteral("cursor"), theme.value(QStringLiteral("accent")).toString());
    values.insert(QStringLiteral("cursor_text"), theme.value(QStringLiteral("background")).toString());
    if (dark) {
        values.insert(QStringLiteral("ansi_black"), theme.value(QStringLiteral("background")).toString());
        values.insert(QStringLiteral("ansi_bright_black"), theme.value(QStringLiteral("muted")).toString());
        values.insert(QStringLiteral("ansi_white"), theme.value(QStringLiteral("foreground")).toString());
        values.insert(QStringLiteral("ansi_bright_white"), theme.value(QStringLiteral("foreground")).toString());
    } else {
        values.insert(QStringLiteral("ansi_black"), theme.value(QStringLiteral("foreground")).toString());
        values.insert(QStringLiteral("ansi_bright_black"), theme.value(QStringLiteral("muted")).toString());
        values.insert(QStringLiteral("ansi_white"), theme.value(QStringLiteral("background")).toString());
        values.insert(QStringLiteral("ansi_bright_white"), QStringLiteral("#ffffff"));
    }
    values.insert(QStringLiteral("warning_foreground"), readableOn(theme.value(QStringLiteral("yellow")).toString()));
    values.insert(QStringLiteral("success_foreground"), readableOn(theme.value(QStringLiteral("green")).toString()));
    values.insert(QStringLiteral("error_foreground"), readableOn(theme.value(QStringLiteral("red")).toString()));
    values.insert(QStringLiteral("border"), mix(theme.value(QStringLiteral("surface")).toString(),
                                                theme.value(QStringLiteral("foreground")).toString(), 0.18));
    values.insert(QStringLiteral("border_inactive"), mix(theme.value(QStringLiteral("surface")).toString(),
                                                        theme.value(QStringLiteral("background")).toString(), 0.5));
    values.insert(QStringLiteral("surface_alt"), mix(theme.value(QStringLiteral("surface")).toString(),
                                                    theme.value(QStringLiteral("foreground")).toString(), 0.06));
    values.insert(QStringLiteral("tooltip_background"), theme.value(QStringLiteral("surface")).toString());
    values.insert(QStringLiteral("tooltip_foreground"), theme.value(QStringLiteral("foreground")).toString());
    values.insert(QStringLiteral("qt_active"), qtColors(theme, QStringLiteral("active")));
    values.insert(QStringLiteral("qt_inactive"), qtColors(theme, QStringLiteral("inactive")));
    values.insert(QStringLiteral("qt_disabled"), qtColors(theme, QStringLiteral("disabled")));
    return values;
}

QString renderTemplate(const QString &text, const QHash<QString, QString> &values,
                       const QString &source)
{
    static const QRegularExpression placeholder(
        QStringLiteral("\\{\\{\\s*([A-Za-z0-9_.-]+)\\s*\\}\\}"));
    QString rendered;
    int last = 0;
    auto it = placeholder.globalMatch(text);
    while (it.hasNext()) {
        const QRegularExpressionMatch match = it.next();
        rendered += text.mid(last, match.capturedStart() - last);
        const QString key = match.captured(1);
        if (!values.contains(key))
            fail(QStringLiteral("%1: unknown placeholder {{{{%2}}}}").arg(source, key));
        const QString value = values.value(key);
        if (value.contains(QLatin1Char('\n')) || value.contains(QLatin1Char('\r'))
            || value.contains(QChar(0))) {
            fail(QStringLiteral("%1: value for {{{{%2}}}} spans lines").arg(source, key));
        }
        rendered += value;
        last = match.capturedEnd();
    }
    rendered += text.mid(last);
    if (rendered.contains(QLatin1String("{{")) || rendered.contains(QLatin1String("}}")))
        fail(QStringLiteral("%1: malformed placeholder (unclosed braces)").arg(source));
    return rendered;
}

QStringList templateDirs()
{
    const QString override = qEnvironmentVariable("LERP_THEME_TEMPLATE_DIR");
    if (!override.isEmpty()) {
        const QString path = QDir::cleanPath(QFileInfo(override).absoluteFilePath());
        if (QFileInfo(path).isSymLink() || !QFileInfo(path).isDir())
            fail(QStringLiteral("LERP_THEME_TEMPLATE_DIR is not a real directory: %1").arg(path));
        return {path};
    }
    QStringList dirs;
    dirs << dataHome() + QStringLiteral("/lerp/themes/templates");
    const QString repo = repoRoot();
    if (!repo.isEmpty())
        dirs << repo + QStringLiteral("/config/themes/templates");
    dirs << configHome() + QStringLiteral("/quickshell/Lerp/themes/templates");
    QStringList deduped;
    QSet<QString> seen;
    for (const QString &dir : dirs) {
        const QString key = QDir::cleanPath(dir).toLower();
        if (!seen.contains(key)) {
            seen.insert(key);
            deduped << dir;
        }
    }
    return deduped;
}

QString findTemplatesDir()
{
    for (const QString &directory : templateDirs()) {
        if (QFileInfo(directory).isSymLink() || !QFileInfo(directory).isDir())
            continue;
        if (QFileInfo(directory + QStringLiteral("/gtk-3.0.css.tpl")).isFile())
            return directory;
    }
    QStringList searched;
    for (const QString &path : templateDirs())
        searched << path;
    fail(QStringLiteral("no template directory found (looked in: %1)")
             .arg(searched.join(QStringLiteral(", "))));
}

// apply

struct Target {
    QString path;
    QString content;
    QString relative;
    QString root;
};

void assertInside(const QString &root, const QString &target)
{
    const QString rootAbs = QDir::cleanPath(QFileInfo(root).absoluteFilePath());
    const QString targetAbs = QDir::cleanPath(QFileInfo(target).absoluteFilePath());
    if (targetAbs != rootAbs && !targetAbs.startsWith(rootAbs + QLatin1Char('/')))
        fail(QStringLiteral("refusing path outside %1: %2").arg(root, target));
}

void assertNoSymlinks(const QString &root, const QString &target)
{
    assertInside(root, target);
    const QString rootAbs = QDir::cleanPath(QFileInfo(root).absoluteFilePath());
    const QString relative = QDir(rootAbs).relativeFilePath(QFileInfo(target).absoluteFilePath());
    QString current = rootAbs;
    for (const QString &part : relative.split(QLatin1Char('/'))) {
        if (part.isEmpty())
            continue;
        current += QLatin1Char('/') + part;
        if (QFileInfo(current).isSymLink())
            fail(QStringLiteral("refusing symlinked generated path: %1").arg(current));
    }
}

QByteArray readExisting(const QString &path)
{
    if (QFileInfo(path).isSymLink())
        fail(QStringLiteral("refusing symlinked target: %1").arg(path));
    if (!QFileInfo::exists(path))
        return QByteArray();
    if (!QFileInfo(path).isFile())
        fail(QStringLiteral("target exists but is not a regular file: %1").arg(path));
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        fail(QStringLiteral("cannot read target %1: %2").arg(path, file.errorString()));
    return file.readAll();
}

QString backupPath(const QString &path) { return path + QStringLiteral(".lerp-backup"); }

void backupOnce(const QString &path)
{
    const QString backup = backupPath(path);
    if (QFileInfo(backup).isSymLink())
        fail(QStringLiteral("refusing symlinked backup path: %1").arg(backup));
    if (QFileInfo::exists(backup)) {
        if (!QFileInfo(backup).isFile())
            fail(QStringLiteral("backup path is not a regular file: %1").arg(backup));
        return;
    }
    QFile::copy(path, backup);
}

QString writeAtomic(const QString &path, const QString &content, const QString &root,
                    bool backup = true)
{
    const QByteArray data = content.toUtf8();
    assertNoSymlinks(root, path);
    const bool exists = QFileInfo::exists(path);
    const QByteArray existing = readExisting(path);
    if (exists && existing == data)
        return QStringLiteral("unchanged");
    if (exists && backup)
        backupOnce(path);
    QDir().mkpath(QFileInfo(path).absolutePath());
    assertNoSymlinks(root, path);
    const QString temp = QFileInfo(path).absolutePath() + QLatin1Char('/')
        + QStringLiteral(".") + QFileInfo(path).fileName() + QLatin1Char('.')
        + QString::number(QCoreApplication::applicationPid()) + QStringLiteral(".tmp");
    QFile file(temp);
    if (!file.open(QIODevice::WriteOnly))
        fail(QStringLiteral("cannot write %1: %2").arg(path, file.errorString()));
    file.write(data);
    file.close();
    QFile::setPermissions(temp, QFileDevice::ReadOwner | QFileDevice::WriteOwner
                                    | QFileDevice::ReadGroup | QFileDevice::ReadOther);
    QFile::remove(path);
    if (!QFile::rename(temp, path)) {
        QFile::remove(temp);
        fail(QStringLiteral("cannot write %1").arg(path));
    }
    return QStringLiteral("changed");
}

struct Plan {
    QString status;
    bool wouldBackup = false;
};

Plan planStatus(const QString &path, const QString &content, const QString &root)
{
    assertNoSymlinks(root, path);
    const bool exists = QFileInfo::exists(path);
    const QByteArray existing = readExisting(path);
    if (!exists)
        return {QStringLiteral("changed"), false};
    if (existing == content.toUtf8())
        return {QStringLiteral("unchanged"), false};
    const QString backup = backupPath(path);
    if (QFileInfo(backup).isSymLink())
        fail(QStringLiteral("refusing symlinked backup path: %1").arg(backup));
    if (QFileInfo::exists(backup) && !QFileInfo(backup).isFile())
        fail(QStringLiteral("backup path is not a regular file: %1").arg(backup));
    return {QStringLiteral("changed"), !QFileInfo::exists(backup)};
}

QList<QPair<QString, QString>> appTargets()
{
    return {
        {QStringLiteral("gtk-3.0/gtk.css"), QStringLiteral("gtk-3.0.css.tpl")},
        {QStringLiteral("gtk-4.0/gtk.css"), QStringLiteral("gtk-4.0.css.tpl")},
        {QStringLiteral("kitty/lerp-theme.conf"), QStringLiteral("kitty.conf.tpl")},
        {QStringLiteral("foot/lerp-theme.ini"), QStringLiteral("foot.ini.tpl")},
        {QStringLiteral("alacritty/lerp-theme.toml"), QStringLiteral("alacritty.toml.tpl")},
        {QStringLiteral("btop/themes/lerp.theme"), QStringLiteral("btop.theme.tpl")},
        {QStringLiteral("qt6ct/colors/lerp.conf"), QStringLiteral("qt6ct.conf.tpl")},
    };
}

QList<QPair<QString, QString>> infoTargets()
{
    return {{QStringLiteral("lerp/theme/colors.json"), QStringLiteral("colors.json.tpl")},
            {QStringLiteral("lerp/theme/README.md"), QStringLiteral("README.md.tpl")}};
}

QList<Target> userTemplateTargets(const QHash<QString, QString> &values)
{
    const QString directory = configHome() + QStringLiteral("/lerp/templates");
    QList<Target> targets;
    if (!QFileInfo::exists(directory))
        return targets;
    if (QFileInfo(directory).isSymLink())
        fail(QStringLiteral("refusing symlinked template directory: %1").arg(directory));
    if (!QFileInfo(directory).isDir())
        fail(QStringLiteral("template path is not a directory: %1").arg(directory));
    QStringList names = QDir(directory).entryList(QDir::Files | QDir::NoDotAndDotDot, QDir::Name);
    for (const QString &name : names) {
        if (!name.endsWith(QLatin1String(".tpl")))
            continue;
        const QString path = directory + QLatin1Char('/') + name;
        if (QFileInfo(path).isSymLink())
            fail(QStringLiteral("refusing symlink template: %1").arg(path));
        if (!QFileInfo(path).isFile())
            fail(QStringLiteral("template is not a regular file: %1").arg(path));
        QString output = name;
        output.chop(4);
        if (output.isEmpty() || !validId(output))
            fail(QStringLiteral("unsafe template output name: %1").arg(name));
        const QString text = readText(path, QStringLiteral("template"));
        targets.append({generatedStateDir() + QLatin1Char('/') + output,
                        renderTemplate(text, values, path), QStringLiteral("state:") + output,
                        stateHome()});
    }
    return targets;
}

int syncShell(const QJsonObject &theme)
{
    const QString qs = qEnvironmentVariable("LERP_THEME_QS", QStringLiteral("qs"));
    if (QStandardPaths::findExecutable(qs).isEmpty()) {
        warn(QStringLiteral("%1 not found; skipped the Lerp accent update (app themes were written)").arg(qs));
        return 0;
    }
    QProcess probe;
    probe.start(qs, {QStringLiteral("-c"), QStringLiteral("Lerp"), QStringLiteral("ipc"),
                     QStringLiteral("show")});
    if (!probe.waitForFinished(4000)) {
        probe.kill();
        warn(QStringLiteral("could not query Lerp IPC; app themes were written"));
        return 0;
    }
    if (probe.exitCode() != 0) {
        warn(QStringLiteral("Lerp is not running or IPC is unavailable; app themes were written"));
        return 0;
    }
    const QString mode = theme.value(QStringLiteral("dark")).toBool() ? QStringLiteral("dark")
                                                                     : QStringLiteral("light");
    const QString accent = theme.value(QStringLiteral("accent")).toString();
    const QList<QStringList> calls = {
        {QStringLiteral("bar"), QStringLiteral("accent"), accent},
        {QStringLiteral("bar"), QStringLiteral("appearanceMode"), mode},
        {QStringLiteral("bar"), QStringLiteral("darkMode"), theme.value(QStringLiteral("dark")).toBool() ? QStringLiteral("true") : QStringLiteral("false")},
        {QStringLiteral("dock"), QStringLiteral("accent"), accent},
        {QStringLiteral("dock"), QStringLiteral("appearanceMode"), mode},
        {QStringLiteral("dock"), QStringLiteral("darkMode"), theme.value(QStringLiteral("dark")).toBool() ? QStringLiteral("true") : QStringLiteral("false")},
    };
    for (const QStringList &call : calls) {
        QProcess process;
        QStringList arguments = {QStringLiteral("-c"), QStringLiteral("Lerp"),
                                 QStringLiteral("ipc"), QStringLiteral("call"),
                                 QStringLiteral("config"), QStringLiteral("set")};
        arguments += call;
        process.start(qs, arguments);
        if (!process.waitForFinished(4000)) {
            process.kill();
            warn(QStringLiteral("Lerp IPC failed; app themes were written"));
            return 0;
        }
        const QString reply = QString::fromUtf8(process.readAllStandardOutput()).trimmed();
        if (process.exitCode() != 0 || reply.toLower() == QLatin1String("false")) {
            warn(QStringLiteral("Lerp rejected config set %1 %2; app themes were written")
                     .arg(call.at(0), call.at(1)));
            return 0;
        }
    }
    out() << kProgram << ": shell accent synced over IPC (" << accent << ", " << mode << ")\n";
    return 0;
}

int applyPalette(const QString &themeId, const QString &displayName, const QJsonObject &colors,
                 bool dark, const QString &source, const QString &wallpaper, bool dryRun,
                 bool noShell, bool noApps)
{
    QJsonObject theme;
    theme.insert(QStringLiteral("id"), slugify(themeId, QStringLiteral("wallpaper"), 48));
    theme.insert(QStringLiteral("name"), displayName);
    theme.insert(QStringLiteral("dark"), dark);
    validateDisplayName(QJsonValue(displayName), QStringLiteral("generated palette"));
    QStringList missing;
    for (const QString &key : kPaletteKeys)
        if (!colors.contains(key))
            missing << key;
    if (!missing.isEmpty())
        fail(QStringLiteral("generated palette is missing: %1").arg(missing.join(QStringLiteral(", "))));
    for (const QString &key : kPaletteKeys)
        theme.insert(key, normalizeHex(colors.value(key), key, QStringLiteral("generated palette")));
    const QHash<QString, QString> values = buildValues(theme);
    const QString templates = findTemplatesDir();
    const QString configRoot = configHome();
    QList<Target> targets;
    QList<QPair<QString, QString>> selected = infoTargets();
    if (!noApps) {
        selected = appTargets();
        selected += infoTargets();
    }
    for (const auto &entry : selected) {
        const QString content = renderTemplate(
            readText(templates + QLatin1Char('/') + entry.second, QStringLiteral("template")),
            values, QStringLiteral("templates/") + entry.second);
        targets.append({configRoot + QLatin1Char('/') + entry.first, content, entry.first, configRoot});
    }
    if (!noApps)
        targets += userTemplateTargets(values);

    QJsonObject palette;
    for (const QString &key : kPaletteKeys)
        palette.insert(key, theme.value(key));
    QJsonObject state;
    state.insert(QStringLiteral("version"), 1);
    state.insert(QStringLiteral("name"), displayName);
    state.insert(QStringLiteral("source"), source);
    state.insert(QStringLiteral("dark"), dark);
    state.insert(QStringLiteral("accent"), theme.value(QStringLiteral("accent")));
    state.insert(QStringLiteral("palette"), palette);
    state.insert(QStringLiteral("wallpaper"), wallpaper.isEmpty() ? QJsonValue(QJsonValue::Null)
                                                                  : QJsonValue(wallpaper));
    state.insert(QStringLiteral("appliedAt"),
                 QDateTime::currentDateTimeUtc().toString(QStringLiteral("yyyy-MM-dd'T'HH:mm:ss'Z'")));
    QStringList relatives;
    for (const Target &target : targets)
        relatives << target.relative;
    state.insert(QStringLiteral("targets"), QJsonArray::fromStringList(relatives));
    const QString stateText = jsonPretty(state) + QLatin1Char('\n');
    const QString statePath = stateFile();

    if (dryRun) {
        for (const Target &target : targets) {
            const Plan plan = planStatus(target.path, target.content, target.root);
            out() << plan.status.leftJustified(9, QLatin1Char(' ')) << ' ' << target.path << '\n';
            if (plan.wouldBackup)
                out() << QStringLiteral("backup    ") << backupPath(target.path)
                      << QStringLiteral(" (would be created)\n");
        }
        const Plan plan = planStatus(statePath, stateText, stateHome());
        out() << plan.status.leftJustified(9, QLatin1Char(' ')) << ' ' << statePath << '\n';
        out() << "dry-run: no files written\n";
        return 0;
    }
    for (const Target &target : targets)
        planStatus(target.path, target.content, target.root);
    planStatus(statePath, stateText, stateHome());

    int changed = 0;
    for (const Target &target : targets) {
        const QString status = writeAtomic(target.path, target.content, target.root);
        if (status == QLatin1String("changed"))
            ++changed;
        out() << status.leftJustified(9, QLatin1Char(' ')) << ' ' << target.path << '\n';
    }
    assertNoSymlinks(stateHome(), statePath);
    const QString stateStatus = writeAtomic(statePath, stateText, stateHome(), false);
    out() << stateStatus.leftJustified(9, QLatin1Char(' ')) << ' ' << statePath << '\n';
    out() << kProgram << ": applied " << displayName << " ("
          << (dark ? QStringLiteral("dark") : QStringLiteral("light")) << "), "
          << theme.value(QStringLiteral("accent")).toString() << "; " << changed
          << " file(s) changed\n";
    if (!noShell)
        syncShell(theme);
    return 0;
}

// wallpaper palette

struct WeightedColor {
    int count;
    Rgb rgb;
};

QList<WeightedColor> ffmpegWeighted(const QString &path)
{
    const QString ffmpeg = qEnvironmentVariable("LERP_THEME_FFMPEG", QStringLiteral("ffmpeg"));
    const QString executable = QStandardPaths::findExecutable(ffmpeg);
    if (executable.isEmpty())
        return {};
    constexpr int size = 64;
    QProcess process;
    process.start(executable, {QStringLiteral("-v"), QStringLiteral("error"),
                               QStringLiteral("-nostdin"), QStringLiteral("-y"),
                               QStringLiteral("-i"), path, QStringLiteral("-frames:v"),
                               QStringLiteral("1"), QStringLiteral("-vf"),
                               QStringLiteral("scale=64:64:flags=area"),
                               QStringLiteral("-f"), QStringLiteral("rawvideo"),
                               QStringLiteral("-pix_fmt"), QStringLiteral("rgb24"),
                               QStringLiteral("-")});
    if (!process.waitForFinished(25000)) {
        process.kill();
        return {};
    }
    const QByteArray data = process.readAllStandardOutput();
    if (process.exitCode() != 0 || data.size() < size * size * 3)
        return {};
    QHash<QString, WeightedColor> counts;
    for (int offset = 0; offset + 2 < size * size * 3; offset += 3) {
        const auto quantize = [&](int at) {
            const int value = static_cast<unsigned char>(data.at(at));
            return qMin(255, (value >> 5) * 32 + 16);
        };
        const Rgb rgb{double(quantize(offset)), double(quantize(offset + 1)),
                      double(quantize(offset + 2))};
        const QString key = rgbToHex(rgb);
        counts[key].count++;
        counts[key].rgb = rgb;
    }
    QList<WeightedColor> result = counts.values();
    std::sort(result.begin(), result.end(), [](const WeightedColor &a, const WeightedColor &b) {
        if (a.count != b.count)
            return a.count > b.count;
        if (a.rgb.r != b.rgb.r) return a.rgb.r < b.rgb.r;
        if (a.rgb.g != b.rgb.g) return a.rgb.g < b.rgb.g;
        return a.rgb.b < b.rgb.b;
    });
    return result;
}

struct DerivedPalette {
    QJsonObject colors;
    bool dark = true;
    QString accent;
};

DerivedPalette derivePalette(const QList<WeightedColor> &raw, const QString &fallbackAccent)
{
    QList<WeightedColor> weighted;
    qint64 total = 0;
    for (const WeightedColor &item : raw) {
        if (item.count > 0) {
            weighted << item;
            total += item.count;
        }
    }
    if (weighted.isEmpty())
        fail(QStringLiteral("wallpaper has no usable colours"));
    if (total <= 0)
        total = 1;
    int dominantIndex = 0;
    double averageLuminance = 0.0;
    for (int i = 0; i < weighted.size(); ++i) {
        const WeightedColor &item = weighted.at(i);
        averageLuminance += item.count * relativeLuminance(rgbToHex(item.rgb));
        if (item.count > weighted.at(dominantIndex).count
            || (item.count == weighted.at(dominantIndex).count
                && (item.rgb.r > weighted.at(dominantIndex).rgb.r
                    || (item.rgb.r == weighted.at(dominantIndex).rgb.r
                        && (item.rgb.g > weighted.at(dominantIndex).rgb.g
                            || (item.rgb.g == weighted.at(dominantIndex).rgb.g
                                && item.rgb.b > weighted.at(dominantIndex).rgb.b))))))
            dominantIndex = i;
    }
    averageLuminance /= total;
    const bool dark = averageLuminance < 0.5;
    const Hls dominant = rgbToHls(weighted.at(dominantIndex).rgb);
    QString background;
    if (dark) {
        background = rgbToHex(hlsToRgb({dominant.h, qMin(0.12, qMax(0.035, dominant.l * 0.30)),
                                       qMin(dominant.s, 0.30)}));
    } else {
        background = rgbToHex(hlsToRgb({dominant.h, qMax(0.92, qMin(0.98, 0.90 + dominant.l * 0.06)),
                                       qMin(dominant.s, 0.18)}));
    }
    const QString surface = mix(background, dark ? QStringLiteral("#ffffff")
                                                 : QStringLiteral("#000000"), 0.075);
    const QString foreground = dark ? QStringLiteral("#f4f4f4") : QStringLiteral("#1b1b1b");
    const QString muted = mix(foreground, background, 0.55);

    QList<WeightedColor> sorted = weighted;
    std::sort(sorted.begin(), sorted.end(), [](const WeightedColor &a, const WeightedColor &b) {
        if (a.rgb.r != b.rgb.r) return a.rgb.r < b.rgb.r;
        if (a.rgb.g != b.rgb.g) return a.rgb.g < b.rgb.g;
        if (a.rgb.b != b.rgb.b) return a.rgb.b < b.rgb.b;
        return a.count > b.count;
    });
    bool haveAccent = false;
    Rgb accentCandidate{};
    double bestScore = -1.0;
    for (const WeightedColor &item : sorted) {
        const Hls hls = rgbToHls(item.rgb);
        if (hls.s < 0.22 || hls.l < 0.15 || hls.l > 0.92)
            continue;
        const double score = hls.s * 0.75 + (1.0 - qAbs(hls.l - 0.55)) * 0.15
            + qMin(double(item.count) / total, 0.10) * 0.10;
        if (score > bestScore) {
            bestScore = score;
            accentCandidate = item.rgb;
            haveAccent = true;
        }
    }
    if (!haveAccent) {
        accentCandidate = weighted.at(dominantIndex).rgb;
        const Hls hls = rgbToHls(accentCandidate);
        accentCandidate = hlsToRgb({hls.h, qMax(0.42, qMin(0.68, hls.l)),
                                    qMax(0.55, hls.s)});
    }
    const QString rawAccent = rgbToHex(accentCandidate);
    const QString accent = adjustedAccent(rawAccent, background, fallbackAccent);
    const Hls accentHls = rgbToHls(hexToRgb(accent));
    const double saturation = qMax(0.45, qMin(0.85, accentHls.s));
    const double lightness = qMax(0.38, qMin(0.72, accentHls.l));
    DerivedPalette result;
    result.dark = dark;
    result.accent = accent;
    result.colors.insert(QStringLiteral("accent"), accent);
    result.colors.insert(QStringLiteral("background"), background);
    result.colors.insert(QStringLiteral("surface"), surface);
    result.colors.insert(QStringLiteral("foreground"), foreground);
    result.colors.insert(QStringLiteral("muted"), muted);
    const QHash<QString, double> hues = {
        {QStringLiteral("red"), 0.0}, {QStringLiteral("green"), 1.0 / 3.0},
        {QStringLiteral("yellow"), 1.0 / 6.0}, {QStringLiteral("blue"), 0.60},
        {QStringLiteral("magenta"), 0.83}, {QStringLiteral("cyan"), 0.50},
    };
    for (auto it = hues.begin(); it != hues.end(); ++it)
        result.colors.insert(it.key(), hueColor(it.value(), saturation, lightness, background));
    return result;
}

DerivedPalette extractPalette(const QString &path, const QString &fallbackAccent)
{
    if (!QFileInfo::exists(path))
        fail(QStringLiteral("wallpaper not found: %1").arg(path));
    if (!QFileInfo(path).isFile())
        fail(QStringLiteral("wallpaper is not a regular file: %1").arg(path));
    const QList<WeightedColor> weighted = ffmpegWeighted(path);
    if (weighted.isEmpty())
        fail(QStringLiteral("could not extract colours from %1 (install ffmpeg)").arg(path));
    return derivePalette(weighted, fallbackAccent);
}

// commands

QString swatch(const QString &value)
{
    if (!isatty(STDOUT_FILENO) || !qEnvironmentVariableIsEmpty("NO_COLOR"))
        return {};
    const Rgb rgb = hexToRgb(value);
    return QStringLiteral("  \033[48;2;%1;%2;%3m    \033[0m")
        .arg(int(rgb.r)).arg(int(rgb.g)).arg(int(rgb.b));
}

QString configWallpaper()
{
    const QString path = configHome() + QStringLiteral("/lerp/config.json");
    if (!QFileInfo(path).isFile() || QFileInfo(path).size() > 4 * 1024 * 1024)
        return {};
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly))
        return {};
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll());
    if (!document.isObject())
        return {};
    for (const QString &section : {QStringLiteral("bar"), QStringLiteral("dock")}) {
        const QJsonObject block = document.object().value(section).toObject();
        const QString value = block.value(QStringLiteral("wallpaperPath")).toString().trimmed();
        if (!value.isEmpty())
            return value;
    }
    return {};
}

struct CurrentPalette {
    QString id;
    QString name;
    QJsonObject colors;
    bool dark = true;
};

CurrentPalette currentPalette()
{
    const QString path = stateFile();
    if (QFileInfo(path).isFile() && !QFileInfo(path).isSymLink()) {
        QFile file(path);
        if (file.open(QIODevice::ReadOnly)) {
            const QJsonDocument document = QJsonDocument::fromJson(file.readAll());
            const QJsonObject state = document.object();
            const QJsonObject palette = state.value(QStringLiteral("palette")).toObject();
            QJsonObject colors;
            for (const QString &key : kPaletteKeys)
                if (palette.contains(key))
                    colors.insert(key, normalizeHex(palette.value(key), key, path));
            if (colors.size() == kPaletteKeys.size()) {
                const QString name = state.value(QStringLiteral("name")).isString()
                    ? state.value(QStringLiteral("name")).toString() : QStringLiteral("current");
                bool dark = state.value(QStringLiteral("dark")).isBool()
                    ? state.value(QStringLiteral("dark")).toBool()
                    : relativeLuminance(colors.value(QStringLiteral("background")).toString()) < 0.5;
                return {slugify(name, QStringLiteral("wallpaper"), 48), name, colors, dark};
            }
        }
    }
    const QJsonObject theme = findTheme(QStringLiteral("lerp"));
    QJsonObject colors;
    for (const QString &key : kPaletteKeys)
        colors.insert(key, theme.value(key));
    return {theme.value(QStringLiteral("id")).toString(),
            theme.value(QStringLiteral("name")).toString(), colors,
            theme.value(QStringLiteral("dark")).toBool()};
}

int cmdList()
{
    QList<ThemeEntry> entries = themeEntries();
    QList<QPair<QString, QJsonObject>> themes;
    for (const ThemeEntry &entry : entries) {
        try {
            themes.append({entry.id, loadThemeFile(entry.path, entry.id)});
        } catch (const ThemeError &error) {
            warn(error.message);
        }
    }
    std::sort(themes.begin(), themes.end(), [](const auto &a, const auto &b) {
        return a.first < b.first;
    });
    if (themes.isEmpty()) {
        QStringList roots;
        for (const QString &root : themeRoots())
            roots << root;
        err() << kProgram << ": no themes found (searched: "
              << roots.join(QStringLiteral(", ")) << ")\n";
        return 1;
    }
    for (const auto &item : themes) {
        const QJsonObject theme = item.second;
        const QString name = theme.value(QStringLiteral("name")).toString();
        const QString suffix = name == item.first ? QString() : QStringLiteral("  ") + name;
        const QString mode = theme.value(QStringLiteral("dark")).toBool()
            ? QStringLiteral("dark") : QStringLiteral("light");
        out() << item.first.leftJustified(12, QLatin1Char(' ')) << ' '
              << mode.leftJustified(5, QLatin1Char(' ')) << ' '
              << theme.value(QStringLiteral("accent")).toString() << suffix << '\n';
    }
    return 0;
}

int cmdCurrent(bool json)
{
    const QString path = stateFile();
    if (!QFileInfo(path).isFile()) {
        err() << kProgram << ": no theme applied (" << path << " does not exist)\n";
        return 1;
    }
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        err() << kProgram << ": cannot read " << path << '\n';
        return 1;
    }
    const QJsonDocument document = QJsonDocument::fromJson(file.readAll());
    if (!document.isObject()) {
        err() << kProgram << ": invalid state in " << path << '\n';
        return 1;
    }
    if (json) {
        out() << jsonPretty(document.object()) << '\n';
        return 0;
    }
    const QJsonObject state = document.object();
    out() << "name: " << state.value(QStringLiteral("name")).toString(QStringLiteral("?")) << '\n';
    out() << "mode: " << (state.value(QStringLiteral("dark")).toBool() ? QStringLiteral("dark") : QStringLiteral("light")) << '\n';
    out() << "accent: " << state.value(QStringLiteral("accent")).toString(QStringLiteral("?")) << '\n';
    out() << "source: " << state.value(QStringLiteral("source")).toString(QStringLiteral("?")) << '\n';
    out() << "applied: " << state.value(QStringLiteral("appliedAt")).toString(QStringLiteral("?")) << '\n';
    return 0;
}

int cmdShow(const QString &name, bool json)
{
    const QJsonObject theme = findTheme(name);
    if (json) {
        out() << jsonPretty(theme) << '\n';
        return 0;
    }
    out() << theme.value(QStringLiteral("id")).toString() << " ("
          << theme.value(QStringLiteral("name")).toString() << ")\n";
    out() << "mode: " << (theme.value(QStringLiteral("dark")).toBool() ? QStringLiteral("dark") : QStringLiteral("light")) << '\n';
    for (const QString &key : kPaletteKeys) {
        const QString value = theme.value(key).toString();
        out() << key.leftJustified(11, QLatin1Char(' ')) << ' ' << value << swatch(value) << '\n';
    }
    return 0;
}

int cmdValidate(const QString &name)
{
    QStringList names;
    if (!name.isEmpty()) {
        names << name;
    } else {
        for (const ThemeEntry &entry : themeEntries())
            names << entry.id;
    }
    if (names.isEmpty()) {
        err() << kProgram << ": no themes found\n";
        return 1;
    }
    QString templates;
    QString templatesError;
    try {
        templates = findTemplatesDir();
    } catch (const ThemeError &error) {
        templatesError = error.message;
    }
    int failed = 0;
    for (const QString &themeName : names) {
        try {
            const QJsonObject theme = findTheme(themeName);
            if (templates.isEmpty())
                fail(templatesError.isEmpty() ? QStringLiteral("no templates") : templatesError);
            const QHash<QString, QString> values = buildValues(theme);
            for (const auto &entry : appTargets() + infoTargets()) {
                renderTemplate(readText(templates + QLatin1Char('/') + entry.second,
                                        QStringLiteral("template")),
                               values, QStringLiteral("templates/") + entry.second);
            }
        } catch (const ThemeError &error) {
            out() << "FAIL " << themeName << ": " << error.message << '\n';
            ++failed;
            continue;
        }
        const QJsonObject theme = findTheme(themeName);
        out() << "OK   " << themeName << " (" << theme.value(QStringLiteral("name")).toString()
              << ", " << (theme.value(QStringLiteral("dark")).toBool() ? QStringLiteral("dark") : QStringLiteral("light")) << ")\n";
    }
    return failed ? 1 : 0;
}

int cmdApply(const QString &name, bool dryRun, bool noShell, bool noApps,
             const QString &wallpaperPath)
{
    const QJsonObject theme = findTheme(name);
    QJsonObject colors;
    for (const QString &key : kPaletteKeys)
        colors.insert(key, theme.value(key));
    QString wallpaper;
    if (!wallpaperPath.isEmpty()) {
        const QString path = QFileInfo(wallpaperPath).absoluteFilePath();
        try {
            const DerivedPalette derived = extractPalette(path, theme.value(QStringLiteral("accent")).toString());
            colors.insert(QStringLiteral("accent"), derived.accent);
            wallpaper = path;
        } catch (const ThemeError &error) {
            warn(QStringLiteral("%1; keeping the %2 palette").arg(error.message, theme.value(QStringLiteral("name")).toString()));
        }
    }
    return applyPalette(theme.value(QStringLiteral("id")).toString(),
                        theme.value(QStringLiteral("name")).toString(), colors,
                        theme.value(QStringLiteral("dark")).toBool(), QStringLiteral("theme"),
                        wallpaper, dryRun, noShell, noApps);
}

int cmdFromWallpaper(const QString &explicitPath, const QString &displayName, bool dryRun,
                     bool noShell, bool noApps)
{
    const CurrentPalette fallback = currentPalette();
    QString wallpaper = explicitPath.isEmpty() ? configWallpaper() : explicitPath;
    const QString name = displayName.isEmpty() ? QStringLiteral("Wallpaper") : displayName;
    validateDisplayName(QJsonValue(name), QStringLiteral("from-wallpaper"));
    if (!explicitPath.isEmpty() && !QFileInfo::exists(explicitPath))
        fail(QStringLiteral("wallpaper not found: %1").arg(explicitPath));
    if (wallpaper.isEmpty()) {
        warn(QStringLiteral("no wallpaper given and bar.wallpaperPath is empty; using the current palette"));
        return applyPalette(fallback.id, name, fallback.colors, fallback.dark,
                            QStringLiteral("wallpaper-fallback"), QString(),
                            dryRun, noShell, noApps);
    }
    const QString path = QFileInfo(wallpaper).absoluteFilePath();
    try {
        const DerivedPalette derived = extractPalette(path, fallback.colors.value(QStringLiteral("accent")).toString());
        return applyPalette(slugify(name, QStringLiteral("wallpaper"), 48), name, derived.colors, derived.dark,
                            QStringLiteral("wallpaper"), path, dryRun, noShell, noApps);
    } catch (const ThemeError &error) {
        warn(QStringLiteral("%1; using the current palette (%2)").arg(error.message, fallback.name));
        return applyPalette(slugify(name, QStringLiteral("wallpaper"), 48), name, fallback.colors, fallback.dark,
                            QStringLiteral("wallpaper-fallback"), path, dryRun, noShell, noApps);
    }
}

QString usage()
{
    return QStringLiteral(
        "usage: lerp-theme <command>\n"
        "  list\n"
        "  current [--json]\n"
        "  show <name> [--json]\n"
        "  validate [<name>]\n"
        "  apply <name> [--dry-run] [--no-shell] [--no-apps] [--wallpaper PATH]\n"
        "  from-wallpaper [PATH] [--dry-run] [--name NAME] [--no-shell] [--no-apps]");
}

} // namespace

int themeMain(const QStringList &arguments)
{
    try {
        if (arguments.isEmpty()) {
            err() << usage() << '\n';
            return 2;
        }
        if (arguments.first() == QLatin1String("-h") || arguments.first() == QLatin1String("--help")) {
            out() << usage() << '\n';
            return 0;
        }
        const QString command = arguments.first();
        const QStringList rest = arguments.mid(1);
        if (command == QLatin1String("list"))
            return cmdList();
        if (command == QLatin1String("current"))
            return cmdCurrent(rest.contains(QStringLiteral("--json")));
        if (command == QLatin1String("show")) {
            const QStringList filenames = rest.filter(QRegularExpression(QStringLiteral("^[^-]")));
            if (filenames.isEmpty()) {
                err() << kProgram << ": error: show needs a theme name\n";
                return 2;
            }
            return cmdShow(filenames.first(), rest.contains(QStringLiteral("--json")));
        }
        if (command == QLatin1String("validate")) {
            const QStringList names = rest.filter(QRegularExpression(QStringLiteral("^[^-]")));
            return cmdValidate(names.isEmpty() ? QString() : names.first());
        }
        if (command == QLatin1String("apply")) {
            const QStringList names = rest.filter(QRegularExpression(QStringLiteral("^[^-]")));
            if (names.isEmpty()) {
                err() << kProgram << ": error: apply needs a theme name\n";
                return 2;
            }
            QString wallpaper;
            for (int i = 0; i < rest.size(); ++i)
                if (rest.at(i) == QLatin1String("--wallpaper") && i + 1 < rest.size())
                    wallpaper = rest.at(++i);
            return cmdApply(names.first(), rest.contains(QStringLiteral("--dry-run")),
                            rest.contains(QStringLiteral("--no-shell")),
                            rest.contains(QStringLiteral("--no-apps")), wallpaper);
        }
        if (command == QLatin1String("from-wallpaper")) {
            QString path;
            QString name;
            const QStringList positional = rest.filter(QRegularExpression(QStringLiteral("^[^-]")));
            if (!positional.isEmpty())
                path = positional.first();
            for (int i = 0; i < rest.size(); ++i)
                if (rest.at(i) == QLatin1String("--name") && i + 1 < rest.size())
                    name = rest.at(++i);
            return cmdFromWallpaper(path, name, rest.contains(QStringLiteral("--dry-run")),
                                    rest.contains(QStringLiteral("--no-shell")),
                                    rest.contains(QStringLiteral("--no-apps")));
        }
        err() << kProgram << ": error: unknown command: " << command << '\n';
        err() << usage() << '\n';
        return 2;
    } catch (const ThemeError &error) {
        err() << kProgram << ": error: " << error.message << '\n';
        return 2;
    }
}
