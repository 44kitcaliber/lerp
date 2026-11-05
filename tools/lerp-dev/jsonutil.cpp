#include "jsonutil.h"

#include <QJsonArray>
#include <QJsonObject>
#include <QStringList>

QString jsonPretty(const QJsonValue &value, int depth)
{
    const QString pad(depth * 2, QLatin1Char(' '));
    const QString inner((depth + 1) * 2, QLatin1Char(' '));
    if (value.isObject()) {
        const QJsonObject object = value.toObject();
        if (object.isEmpty())
            return QStringLiteral("{}");
        QString text = QStringLiteral("{\n");
        bool first = true;
        for (auto it = object.begin(); it != object.end(); ++it) {
            if (!first)
                text += QStringLiteral(",\n");
            first = false;
            QString key = it.key();
            key.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
            key.replace(QLatin1Char('"'), QStringLiteral("\\\""));
            key.replace(QLatin1Char('\n'), QStringLiteral("\\n"));
            text += inner + QLatin1Char('"') + key + QStringLiteral("\": ")
                + jsonPretty(it.value(), depth + 1);
        }
        return text + QLatin1Char('\n') + pad + QLatin1Char('}');
    }
    if (value.isArray()) {
        const QJsonArray array = value.toArray();
        if (array.isEmpty())
            return QStringLiteral("[]");
        QString text = QStringLiteral("[\n");
        for (int i = 0; i < array.size(); ++i) {
            if (i)
                text += QStringLiteral(",\n");
            text += inner + jsonPretty(array.at(i), depth + 1);
        }
        return text + QLatin1Char('\n') + pad + QLatin1Char(']');
    }
    if (value.isString()) {
        QString text = value.toString();
        text.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
        text.replace(QLatin1Char('"'), QStringLiteral("\\\""));
        text.replace(QLatin1Char('\n'), QStringLiteral("\\n"));
        text.replace(QLatin1Char('\r'), QStringLiteral("\\r"));
        text.replace(QLatin1Char('\t'), QStringLiteral("\\t"));
        return QLatin1Char('"') + text + QLatin1Char('"');
    }
    if (value.isBool())
        return value.toBool() ? QStringLiteral("true") : QStringLiteral("false");
    if (value.isDouble()) {
        const double number = value.toDouble();
        if (number == qint64(number))
            return QString::number(qint64(number));
        return QString::number(number, 'g', 17);
    }
    return QStringLiteral("null");
}
