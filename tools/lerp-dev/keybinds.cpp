#include "keybinds.h"

#include "io.h"

#include <QFile>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QSet>
#include <QTextStream>

#include <algorithm>

namespace {

QString label(const QJsonObject &bind)
{
    QString raw = bind.value(QStringLiteral("dispatcher")).toString();
    if (raw.startsWith(QLatin1String("HL.Dispatcher(")) && raw.endsWith(QLatin1Char(')')))
        raw = raw.mid(14, raw.size() - 15);
    static const QHash<QString, QString> dispatchers = {
        {QStringLiteral("close"), QStringLiteral("Close window")},
        {QStringLiteral("exec_cmd"), QStringLiteral("Run command")},
        {QStringLiteral("float"), QStringLiteral("Toggle floating")},
        {QStringLiteral("fullscreen"), QStringLiteral("Full screen")},
        {QStringLiteral("fullscreen_state"), QStringLiteral("Full-screen state")},
        {QStringLiteral("focus"), QStringLiteral("Focus")},
        {QStringLiteral("move"), QStringLiteral("Move window")},
        {QStringLiteral("resize"), QStringLiteral("Resize window")},
        {QStringLiteral("pin"), QStringLiteral("Pin window")},
        {QStringLiteral("swap"), QStringLiteral("Swap window")},
        {QStringLiteral("workspace"), QStringLiteral("Workspace")},
        {QStringLiteral("toggle_special"), QStringLiteral("Toggle special workspace")},
        {QStringLiteral("layout"), QStringLiteral("Layout")},
        {QStringLiteral("global"), QStringLiteral("Global shortcut")},
    };
    QString name = dispatchers.value(raw);
    if (name.isEmpty()) {
        name = raw;
        name.replace(QLatin1Char('_'), QLatin1Char(' '));
        name = name.trimmed();
    }
    if (!name.isEmpty() && name.at(0).isLower())
        name[0] = name.at(0).toUpper();
    return name.isEmpty() ? QStringLiteral("Binding") : name;
}

QString chord(const QJsonObject &bind)
{
    static const QHash<int, QString> mods = {
        {0, QString()},
        {1, QStringLiteral("SHIFT")},
        {4, QStringLiteral("CTRL")},
        {5, QStringLiteral("SHIFT CTRL")},
        {8, QStringLiteral("ALT")},
        {9, QStringLiteral("SHIFT ALT")},
        {12, QStringLiteral("CTRL ALT")},
        {13, QStringLiteral("SHIFT CTRL ALT")},
        {64, QStringLiteral("SUPER")},
        {65, QStringLiteral("SUPER SHIFT")},
        {68, QStringLiteral("SUPER CTRL")},
        {69, QStringLiteral("SUPER SHIFT CTRL")},
        {72, QStringLiteral("SUPER ALT")},
        {73, QStringLiteral("SUPER SHIFT ALT")},
        {76, QStringLiteral("SUPER CTRL ALT")},
        {77, QStringLiteral("SUPER SHIFT CTRL ALT")},
    };
    static const QHash<QString, QString> keys = {
        {QStringLiteral("comma"), QStringLiteral("COMMA")},
        {QStringLiteral("period"), QStringLiteral("PERIOD")},
        {QStringLiteral("minus"), QStringLiteral("MINUS")},
        {QStringLiteral("equal"), QStringLiteral("EQUAL")},
        {QStringLiteral("slash"), QStringLiteral("SLASH")},
        {QStringLiteral("grave"), QStringLiteral("~")},
        {QStringLiteral("Return"), QStringLiteral("RETURN")},
        {QStringLiteral("BackSpace"), QStringLiteral("BACKSPACE")},
        {QStringLiteral("Escape"), QStringLiteral("ESCAPE")},
        {QStringLiteral("Print"), QStringLiteral("PRINT")},
    };
    const QJsonValue maskValue = bind.value(QStringLiteral("modmask"));
    const int mask = maskValue.toInt();
    QString modString = mods.value(mask);
    if (mods.contains(mask) && mask == 0)
        modString = QString();
    else if (!mods.contains(mask))
        modString = QString::number(mask);
    QString key = bind.value(QStringLiteral("key")).toString();
    const QJsonValue keycode = bind.value(QStringLiteral("keycode"));
    if (key.isEmpty() && keycode.toInt() != 0)
        key = QStringLiteral("code:%1").arg(keycode.toInt());
    key = keys.value(key, key);
    if (key.isEmpty())
        return {};
    return modString.isEmpty() ? key : modString + QStringLiteral(" + ") + key;
}

} // namespace

int keybindsMain(const QStringList &arguments)
{
    const bool json = !arguments.isEmpty()
        && (arguments.first() == QLatin1String("--json") || arguments.first() == QLatin1String("-j")
            || arguments.first() == QLatin1String("json"));
    QFile input;
    if (!input.open(stdin, QIODevice::ReadOnly)) {
        err() << "lerp-keybinds: cannot read stdin\n";
        return 1;
    }
    QJsonParseError error;
    const QJsonDocument document = QJsonDocument::fromJson(input.readAll(), &error);
    if (error.error != QJsonParseError::NoError || !document.isArray()) {
        err() << "lerp-keybinds: expected a JSON array of bindings from hyprctl\n";
        return 1;
    }
    struct Row {
        QString chord;
        QString action;
        QString dispatcher;
        QString arg;
    };
    QList<Row> rows;
    QSet<QString> seen;
    for (const QJsonValue &value : document.array()) {
        if (!value.isObject())
            continue;
        const QJsonObject bind = value.toObject();
        const QString combo = chord(bind);
        if (combo.isEmpty())
            continue;
        QString action = bind.value(QStringLiteral("description")).toString().trimmed();
        if (action.isEmpty())
            action = label(bind);
        const QString dispatcher = bind.value(QStringLiteral("dispatcher")).toString();
        const QString arg = bind.value(QStringLiteral("arg")).toString();
        const QString key = combo + QChar(0) + action + QChar(0) + dispatcher + QChar(0) + arg;
        if (seen.contains(key))
            continue;
        seen.insert(key);
        rows.append({combo, action, dispatcher, arg});
    }
    std::sort(rows.begin(), rows.end(), [](const Row &a, const Row &b) {
        return a.chord != b.chord ? a.chord < b.chord : a.action < b.action;
    });
    if (json) {
        QJsonArray array;
        for (const Row &row : rows) {
            array.append(QJsonObject{{QStringLiteral("chord"), row.chord},
                                     {QStringLiteral("action"), row.action},
                                     {QStringLiteral("dispatcher"), row.dispatcher},
                                     {QStringLiteral("arg"), row.arg}});
        }
        out() << QString::fromUtf8(QJsonDocument(array).toJson(QJsonDocument::Compact)) << '\n';
    } else {
        for (const Row &row : rows)
            out() << row.chord.leftJustified(30, QLatin1Char(' ')) << " -> " << row.action << '\n';
    }
    return 0;
}
