#include "sanitize.h"
#include "io.h"
#include "util.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QSet>
#include <QRegularExpression>
#include <QTextStream>

namespace {

QString readText(const QString &path, bool *ok)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        *ok = false;
        return {};
    }
    *ok = true;
    return QString::fromUtf8(file.readAll());
}

bool writeText(const QString &path, const QString &text)
{
    if (!QDir().mkpath(QFileInfo(path).absolutePath()))
        return false;
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    file.write(text.toUtf8());
    return file.error() == QFileDevice::NoError;
}

// ordered JSON
// Qt's QJsonObject sorts keys; the sanitized example must keep the live file's
// key order, so this small reader/writer keeps the order and the literal number
// spelling of the input.

struct JsonValue {
    enum Kind { Null, Bool, Number, String, Array, Object } kind = Null;
    bool boolean = false;
    QString number;
    QString string;
    QList<JsonValue> array;
    QList<QPair<QString, JsonValue>> object;

    JsonValue *find(const QString &key)
    {
        for (auto &item : object)
            if (item.first == key)
                return &item.second;
        return nullptr;
    }
};

class JsonReader
{
public:
    explicit JsonReader(const QString &text)
        : m_text(text)
    {
    }

    bool parse(JsonValue *value, QString *message)
    {
        skipSpace();
        if (!readValue(value, 0)) {
            *message = m_error;
            return false;
        }
        skipSpace();
        if (m_pos != m_text.size()) {
            *message = QStringLiteral("unexpected trailing data");
            return false;
        }
        return true;
    }

private:
    void skipSpace()
    {
        while (m_pos < m_text.size() && m_text.at(m_pos).isSpace())
            ++m_pos;
    }

    bool fail(const QString &message)
    {
        const int line = m_text.left(m_pos).count(QLatin1Char('\n')) + 1;
        m_error = QStringLiteral("line %1: %2").arg(line).arg(message);
        return false;
    }

    bool readValue(JsonValue *value, int depth)
    {
        if (depth > 512)
            return fail(QStringLiteral("nesting too deep"));
        skipSpace();
        if (m_pos >= m_text.size())
            return fail(QStringLiteral("expected a value"));
        const QChar c = m_text.at(m_pos);
        if (c == QLatin1Char('{'))
            return readObject(value, depth);
        if (c == QLatin1Char('['))
            return readArray(value, depth);
        if (c == QLatin1Char('"')) {
            value->kind = JsonValue::String;
            return readString(&value->string);
        }
        if (c.isDigit() || c == QLatin1Char('-')) {
            value->kind = JsonValue::Number;
            const int start = m_pos;
            if (m_text.at(m_pos) == QLatin1Char('-'))
                ++m_pos;
            while (m_pos < m_text.size()
                   && (m_text.at(m_pos).isDigit() || m_text.at(m_pos) == QLatin1Char('.')
                       || m_text.at(m_pos) == QLatin1Char('e')
                       || m_text.at(m_pos) == QLatin1Char('E')
                       || m_text.at(m_pos) == QLatin1Char('+')
                       || m_text.at(m_pos) == QLatin1Char('-')))
                ++m_pos;
            value->number = m_text.mid(start, m_pos - start);
            return !value->number.isEmpty() || fail(QStringLiteral("bad number"));
        }
        if (m_text.mid(m_pos, 4) == QLatin1String("true")) {
            m_pos += 4;
            value->kind = JsonValue::Bool;
            value->boolean = true;
            return true;
        }
        if (m_text.mid(m_pos, 5) == QLatin1String("false")) {
            m_pos += 5;
            value->kind = JsonValue::Bool;
            value->boolean = false;
            return true;
        }
        if (m_text.mid(m_pos, 4) == QLatin1String("null")) {
            m_pos += 4;
            value->kind = JsonValue::Null;
            return true;
        }
        return fail(QStringLiteral("unexpected character '%1'").arg(c));
    }

    bool readString(QString *value)
    {
        ++m_pos;   // opening quote
        value->clear();
        for (;;) {
            if (m_pos >= m_text.size())
                return fail(QStringLiteral("unterminated string"));
            const QChar c = m_text.at(m_pos);
            if (c == QLatin1Char('"')) {
                ++m_pos;
                return true;
            }
            if (c == QLatin1Char('\\')) {
                ++m_pos;
                if (m_pos >= m_text.size())
                    return fail(QStringLiteral("unterminated escape"));
                const QChar escape = m_text.at(m_pos++);
                switch (escape.unicode()) {
                case '"': *value += QLatin1Char('"'); break;
                case '\\': *value += QLatin1Char('\\'); break;
                case '/': *value += QLatin1Char('/'); break;
                case 'b': *value += QLatin1Char('\b'); break;
                case 'f': *value += QLatin1Char('\f'); break;
                case 'n': *value += QLatin1Char('\n'); break;
                case 'r': *value += QLatin1Char('\r'); break;
                case 't': *value += QLatin1Char('\t'); break;
                case 'u': {
                    if (m_pos + 4 > m_text.size())
                        return fail(QStringLiteral("truncated unicode escape"));
                    bool ok = false;
                    const uint code = m_text.mid(m_pos, 4).toUInt(&ok, 16);
                    if (!ok)
                        return fail(QStringLiteral("bad unicode escape"));
                    m_pos += 4;
                    const char32_t ucs4[] = {char32_t(code)};
                    *value += QString::fromUcs4(ucs4, 1);
                    break;
                }
                default:
                    return fail(QStringLiteral("unsupported escape"));
                }
                continue;
            }
            *value += c;
            ++m_pos;
        }
    }

    bool readArray(JsonValue *value, int depth)
    {
        value->kind = JsonValue::Array;
        ++m_pos;
        skipSpace();
        if (m_pos < m_text.size() && m_text.at(m_pos) == QLatin1Char(']')) {
            ++m_pos;
            return true;
        }
        for (;;) {
            JsonValue item;
            if (!readValue(&item, depth + 1))
                return false;
            value->array.append(item);
            skipSpace();
            if (m_pos >= m_text.size())
                return fail(QStringLiteral("unterminated array"));
            if (m_text.at(m_pos) == QLatin1Char(',')) {
                ++m_pos;
                continue;
            }
            if (m_text.at(m_pos) == QLatin1Char(']')) {
                ++m_pos;
                return true;
            }
            return fail(QStringLiteral("expected ',' or ']'"));
        }
    }

    bool readObject(JsonValue *value, int depth)
    {
        value->kind = JsonValue::Object;
        ++m_pos;
        skipSpace();
        if (m_pos < m_text.size() && m_text.at(m_pos) == QLatin1Char('}')) {
            ++m_pos;
            return true;
        }
        for (;;) {
            skipSpace();
            if (m_pos >= m_text.size() || m_text.at(m_pos) != QLatin1Char('"'))
                return fail(QStringLiteral("expected a key"));
            QString key;
            if (!readString(&key))
                return false;
            skipSpace();
            if (m_pos >= m_text.size() || m_text.at(m_pos) != QLatin1Char(':'))
                return fail(QStringLiteral("expected ':'"));
            ++m_pos;
            JsonValue item;
            if (!readValue(&item, depth + 1))
                return false;
            value->object.append({key, item});
            skipSpace();
            if (m_pos >= m_text.size())
                return fail(QStringLiteral("unterminated object"));
            if (m_text.at(m_pos) == QLatin1Char(',')) {
                ++m_pos;
                continue;
            }
            if (m_text.at(m_pos) == QLatin1Char('}')) {
                ++m_pos;
                return true;
            }
            return fail(QStringLiteral("expected ',' or '}'"));
        }
    }

    QString m_text;
    int m_pos = 0;
    QString m_error;
};

QString jsonString(const QString &text)
{
    QString escaped;
    escaped += QLatin1Char('"');
    for (const QChar c : text) {
        switch (c.unicode()) {
        case '"': escaped += QStringLiteral("\\\""); break;
        case '\\': escaped += QStringLiteral("\\\\"); break;
        case '\b': escaped += QStringLiteral("\\b"); break;
        case '\f': escaped += QStringLiteral("\\f"); break;
        case '\n': escaped += QStringLiteral("\\n"); break;
        case '\r': escaped += QStringLiteral("\\r"); break;
        case '\t': escaped += QStringLiteral("\\t"); break;
        default:
            if (c.unicode() < 0x20)
                escaped += QStringLiteral("\\u%1").arg(uint(c.unicode()), 4, 16, QLatin1Char('0'));
            else
                escaped += c;
        }
    }
    escaped += QLatin1Char('"');
    return escaped;
}

QString writeJson(const JsonValue &value, int depth)
{
    const QString pad(depth * 2, QLatin1Char(' '));
    const QString inner((depth + 1) * 2, QLatin1Char(' '));
    if (value.kind == JsonValue::Object) {
        if (value.object.isEmpty())
            return QStringLiteral("{}");
        QString text = QStringLiteral("{\n");
        for (int i = 0; i < value.object.size(); ++i) {
            if (i)
                text += QStringLiteral(",\n");
            text += inner + jsonString(value.object.at(i).first) + QStringLiteral(": ")
                + writeJson(value.object.at(i).second, depth + 1);
        }
        return text + QLatin1Char('\n') + pad + QLatin1Char('}');
    }
    if (value.kind == JsonValue::Array) {
        if (value.array.isEmpty())
            return QStringLiteral("[]");
        QString text = QStringLiteral("[\n");
        for (int i = 0; i < value.array.size(); ++i) {
            if (i)
                text += QStringLiteral(",\n");
            text += inner + writeJson(value.array.at(i), depth + 1);
        }
        return text + QLatin1Char('\n') + pad + QLatin1Char(']');
    }
    if (value.kind == JsonValue::String)
        return jsonString(value.string);
    if (value.kind == JsonValue::Bool)
        return value.boolean ? QStringLiteral("true") : QStringLiteral("false");
    if (value.kind == JsonValue::Number)
        return value.number;
    return QStringLiteral("null");
}

QString scrub(const QString &value)
{
    const QString root = homeDir();
    if (value == root)
        return QStringLiteral("$HOME");
    if (value.startsWith(root + QLatin1Char('/')))
        return QStringLiteral("$HOME/") + value.mid(root.size() + 1);
    return value;
}

const QSet<QString> &dropKeys()
{
    static const QSet<QString> keys = {
        QStringLiteral("appUsage"), QStringLiteral("emojiRecent"),
    };
    return keys;
}

const QSet<QString> &clearKeys()
{
    static const QSet<QString> keys = {
        QStringLiteral("wallpaperPath"), QStringLiteral("wallpaperDir"),
        QStringLiteral("wallpaperFavs"), QStringLiteral("wallpaperCmd"),
        QStringLiteral("wallpaperVideo"), QStringLiteral("wpRestorePath"),
        QStringLiteral("wpPairLight"), QStringLiteral("wpPairDark"),
        QStringLiteral("barCustomLogoPath"), QStringLiteral("screenshotDir"),
        QStringLiteral("monitor"), QStringLiteral("cityName"),
    };
    return keys;
}

void sanitize(JsonValue *value)
{
    if (value->kind == JsonValue::Object) {
        QList<QPair<QString, JsonValue>> kept;
        for (auto &item : value->object) {
            if (dropKeys().contains(item.first)) {
                JsonValue replacement;
                if (item.first == QLatin1String("appUsage"))
                    replacement.kind = JsonValue::Object;
                else
                    replacement.kind = JsonValue::Array;
                kept.append({item.first, replacement});
                continue;
            }
            if (clearKeys().contains(item.first)) {
                JsonValue replacement;
                replacement.kind = item.first == QLatin1String("wallpaperFavs")
                    ? JsonValue::Array : JsonValue::String;
                kept.append({item.first, replacement});
                continue;
            }
            sanitize(&item.second);
            kept.append(item);
        }
        value->object = kept;
    } else if (value->kind == JsonValue::Array) {
        for (JsonValue &item : value->array)
            sanitize(&item);
    } else if (value->kind == JsonValue::String) {
        value->string = scrub(value->string);
    }
}

} // namespace

int sanitizeConfigMain(const QStringList &arguments)
{
    if (arguments.size() != 2) {
        err() << "usage: lerp-dev sanitize-config <input.json> <output.json>\n";
        return 2;
    }
    const QString source = arguments.at(0);
    const QString target = arguments.at(1);
    bool ok = false;
    const QString text = readText(source, &ok);
    if (!ok) {
        err() << "sanitize-config: cannot read " << source << '\n';
        return 1;
    }
    JsonReader reader(text);
    JsonValue data;
    QString message;
    if (!reader.parse(&data, &message)) {
        err() << "sanitize-config: " << source << ": " << message << '\n';
        return 1;
    }
    sanitize(&data);
    if (data.kind == JsonValue::Object) {
        JsonValue *plugins = data.find(QStringLiteral("plugins"));
        if (!plugins) {
            JsonValue value;
            value.kind = JsonValue::Object;
            data.object.append({QStringLiteral("plugins"), value});
            plugins = data.find(QStringLiteral("plugins"));
        }
        if (plugins->kind != JsonValue::Object) {
            plugins->kind = JsonValue::Object;
            plugins->object.clear();
        }
        if (!plugins->find(QStringLiteral("enabled"))) {
            JsonValue value;
            value.kind = JsonValue::Array;
            plugins->object.append({QStringLiteral("enabled"), value});
        }
    }
    if (!writeText(target, writeJson(data, 0) + QLatin1Char('\n'))) {
        err() << "sanitize-config: cannot write " << target << '\n';
        return 1;
    }
    out() << "sanitized " << source << " -> " << target << '\n';
    return 0;
}

int sanitizeEnvMain(const QStringList &arguments)
{
    if (arguments.size() != 2) {
        err() << "usage: lerp-dev sanitize-env SOURCE DESTINATION\n";
        return 2;
    }
    const QString source = arguments.at(0);
    const QString destination = arguments.at(1);
    bool ok = false;
    const QString text = readText(source, &ok);
    if (!ok) {
        err() << "sanitize-env: cannot read " << source << '\n';
        return 1;
    }
    static const QRegularExpression assignment(
        QStringLiteral("^(\\s*(?:export\\s+)?)([A-Za-z_][A-Za-z0-9_]*)=(.*)$"));
    static const QRegularExpression secret(
        QStringLiteral("(token|secret|password|passwd|api[_-]?key|auth|proxy|credential)"),
        QRegularExpression::CaseInsensitiveOption);
    QStringList result;
    for (const QString &line : text.split(QLatin1Char('\n'))) {
        const QRegularExpressionMatch match = assignment.match(line);
        if (!match.hasMatch()) {
            QString replaced = line;
            replaced.replace(homeDir(), QStringLiteral("$HOME"));
            result << replaced;
            continue;
        }
        const QString key = match.captured(2);
        QString value = match.captured(3);
        value.replace(homeDir(), QStringLiteral("$HOME"));
        if (secret.match(key).hasMatch())
            value = QStringLiteral("\"\"");
        result << match.captured(1) + key + QLatin1Char('=') + value;
    }
    QString output = result.join(QLatin1Char('\n'));
    while (output.endsWith(QLatin1Char('\n')) || output.endsWith(QLatin1Char('\r'))
           || output.endsWith(QLatin1Char(' ')) || output.endsWith(QLatin1Char('\t'))) {
        output.chop(1);
    }
    if (!writeText(destination, output + QLatin1Char('\n'))) {
        err() << "sanitize-env: cannot write " << destination << '\n';
        return 1;
    }
    return 0;
}

int stripUserBlockMain(const QStringList &arguments)
{
    if (arguments.size() != 2) {
        err() << "usage: lerp-dev strip-user-block SOURCE DESTINATION\n";
        return 2;
    }
    const QString source = arguments.at(0);
    const QString destination = arguments.at(1);
    bool ok = false;
    QString text = readText(source, &ok);
    if (!ok) {
        err() << "strip-user-block: cannot read " << source << '\n';
        return 1;
    }
    const QString start = QStringLiteral("-- >>> Lerp user block >>>");
    const QString end = QStringLiteral("-- <<< Lerp user block <<<");
    const QString placeholder = QStringLiteral(
        "-- >>> Lerp user block >>>\n"
        "-- Machine-specific settings belong here. install.sh replaces everything\n"
        "-- outside these markers and preserves this block byte-for-byte. The same\n"
        "-- applies to conf.d/99-local.lua, which is created once and loaded last.\n"
        "--\n"
        "-- Examples:\n"
        "--   hl.monitor({ output = \"desc:...\", mode = \"2560x1440@165\", position = \"0x0\", scale = 1 })\n"
        "--   hl.bind(\"SUPER + F1\", hl.dsp.exec_cmd(\"your-command\"))\n"
        "-- <<< Lerp user block <<<");
    const int from = text.indexOf(start);
    const int to = text.indexOf(end);
    if (from >= 0 && to >= 0 && from < to) {
        text = text.left(from) + placeholder + text.mid(to + end.size());
    }
    if (!writeText(destination, text)) {
        err() << "strip-user-block: cannot write " << destination << '\n';
        return 1;
    }
    return 0;
}

int mergeUserBlockMain(const QStringList &arguments)
{
    if (arguments.size() != 2) {
        err() << "usage: merge-user-block SOURCE DESTINATION\n";
        return 2;
    }
    const QString sourcePath = arguments.at(0);
    const QString destinationPath = arguments.at(1);
    bool ok = false;
    const QString source = readText(sourcePath, &ok);
    if (!ok) {
        err() << "cannot read source " << sourcePath << '\n';
        return 1;
    }
    const QString start = QStringLiteral("-- >>> Lerp user block >>>");
    const QString end = QStringLiteral("-- <<< Lerp user block <<<");
    const int sourceStart = source.indexOf(start);
    const int sourceEnd = source.indexOf(end);
    if (sourceStart < 0 || sourceEnd < 0 || sourceStart >= sourceEnd) {
        err() << "source is missing the user-block markers: " << sourcePath << '\n';
        return 1;
    }
    if (!QFileInfo::exists(destinationPath))
        return 10;
    const QString destination = readText(destinationPath, &ok);
    if (!ok) {
        err() << "cannot read destination " << destinationPath << '\n';
        return 1;
    }
    const int destStart = destination.indexOf(start);
    const int destEnd = destination.indexOf(end);
    if (destStart < 0 || destEnd < 0 || destStart >= destEnd)
        return 11;
    const QString block = destination.mid(destStart + start.size(), destEnd - destStart - start.size());
    out() << source.left(sourceStart) << start << block << source.mid(sourceEnd);
    return 0;
}

int removeHypridleHookMain(const QStringList &arguments)
{
    if (arguments.size() != 2) {
        err() << "usage: remove-hypridle-hook FILE HOOK\n";
        return 2;
    }
    const QString path = arguments.at(0);
    const QString hook = arguments.at(1);
    bool ok = false;
    const QString text = readText(path, &ok);
    if (!ok)
        return 0;
    auto matchesHook = [](const QString &trimmed, const QString &candidate) {
        if (candidate.isEmpty())
            return false;
        if (trimmed == candidate)
            return true;
        if (!trimmed.startsWith(candidate) || trimmed.size() <= candidate.size())
            return false;
        const QChar next = trimmed.at(candidate.size());
        return next == QLatin1Char(' ') || next == QLatin1Char('\t');
    };
    static const QRegularExpression beforeSleep(
        QStringLiteral("^(\\s*before_sleep_cmd\\s*=\\s*)(.*)$"));
    QStringList input = text.split(QLatin1Char('\n'));
    if (!input.isEmpty() && input.last().isEmpty())
        input.removeLast();
    QStringList output;
    for (const QString &line : input) {
        const QRegularExpressionMatch match = beforeSleep.match(line);
        if (!match.hasMatch()) {
            output << line;
            continue;
        }
        QStringList kept;
        for (const QString &part : match.captured(2).split(QLatin1Char(';'))) {
            const QString trimmed = part.trimmed();
            if (trimmed.isEmpty() || matchesHook(trimmed, hook))
                continue;
            kept << trimmed;
        }
        if (!kept.isEmpty())
            output << match.captured(1) + kept.join(QStringLiteral("; "));
    }
    if (output == input)
        return 0;
    QString result = output.join(QLatin1Char('\n'));
    while (result.endsWith(QLatin1Char('\n')) || result.endsWith(QLatin1Char('\r')))
        result.chop(1);
    if (!writeText(path, result + QLatin1Char('\n'))) {
        err() << "cannot write " << path << '\n';
        return 1;
    }
    return 0;
}

int enableSleepLockMain(const QStringList &arguments)
{
    if (arguments.size() != 2) {
        err() << "usage: enable-sleep-lock HYPRIDLE_CONF LOCK_COMMAND\n";
        return 2;
    }
    const QString path = arguments.at(0);
    const QString lockCommand = arguments.at(1);
    bool readable = false;
    QString current = readText(path, &readable);
    if (!readable)
        current.clear();
    const QString original = current;
    // Repair hooks mangled by an earlier regex inserting --wait inside quotes.
    static const QRegularExpression mangledWait(
        QStringLiteral("(lock-via-ipc\\.sh)\\s+--wait([\"'])(?:\\s+--wait)?"));
    current.replace(mangledWait, QStringLiteral("\\1\\2 --wait"));

    static const QRegularExpression missingWait(
        QStringLiteral("(lock-via-ipc\\.sh[\"']?+)(?!\\s+--wait)"));
    current.replace(missingWait, QStringLiteral("\\1 --wait"));

    static const QRegularExpression hasWait(
        QStringLiteral("lock-via-ipc\\.sh[\"']?+\\s+--wait"));
    QString changed;
    if (hasWait.match(current).hasMatch()) {
        changed = current;
    } else {
        QStringList lines = current.split(QLatin1Char('\n'));
        if (!lines.isEmpty() && lines.last().isEmpty())
            lines.removeLast();
        static const QRegularExpression generalStart(
            QStringLiteral("^\\s*general\\s*\\{\\s*(?:#.*)?$"));
        static const QRegularExpression hookLine(
            QStringLiteral("^\\s*before_sleep_cmd\\s*="));
        static const QRegularExpression hookValue(
            QStringLiteral("^(\\s*before_sleep_cmd\\s*=\\s*)(.*?)(\\s+#.*)?$"));
        int start = -1, end = -1, depth = 0;
        for (int i = 0; i < lines.size(); ++i) {
            if (start < 0 && generalStart.match(lines.at(i)).hasMatch()) {
                start = i;
                depth = 1;
                continue;
            }
            if (start >= 0) {
                QString code = lines.at(i);
                const int comment = code.indexOf(QLatin1Char('#'));
                if (comment >= 0)
                    code = code.left(comment);
                depth += code.count(QLatin1Char('{')) - code.count(QLatin1Char('}'));
                if (depth <= 0) {
                    end = i;
                    break;
                }
            }
        }
        if (start < 0) {
            if (!current.isEmpty() && !current.endsWith(QLatin1Char('\n')))
                lines.append(QString());
            lines << QStringLiteral("general {")
                  << QStringLiteral("    before_sleep_cmd = ") + lockCommand
                  << QStringLiteral("}");
        } else {
            if (end < 0) {
                lines.append(QStringLiteral("}"));
                end = lines.size() - 1;
            }
            int hook = -1;
            for (int i = start + 1; i < end; ++i) {
                if (hookLine.match(lines.at(i)).hasMatch()) {
                    hook = i;
                    break;
                }
            }
            if (hook < 0) {
                lines.insert(end, QStringLiteral("    before_sleep_cmd = ") + lockCommand);
            } else {
                const QRegularExpressionMatch match = hookValue.match(lines.at(hook));
                if (match.hasMatch()) {
                    const QString existing = match.captured(2).trimmed();
                    const QString suffix = match.captured(3);
                    const QString combined = existing.isEmpty()
                        ? lockCommand : existing + QStringLiteral("; ") + lockCommand;
                    lines[hook] = match.captured(1) + combined + suffix;
                } else {
                    lines[hook] = QStringLiteral("    before_sleep_cmd = ") + lockCommand;
                }
            }
        }
        changed = lines.join(QLatin1Char('\n'));
        while (changed.endsWith(QLatin1Char('\n')) || changed.endsWith(QLatin1Char('\r')))
            changed.chop(1);
        changed += QLatin1Char('\n');
    }

    if (changed == original)
        return 0;
    if (QFileInfo::exists(path) && !QFileInfo::exists(path + QStringLiteral(".lerp-backup"))) {
        QFile backup(path + QStringLiteral(".lerp-backup"));
        if (backup.open(QIODevice::WriteOnly))
            backup.write(original.toUtf8());
    }
    const QString temp = QFileInfo(path).absolutePath() + QStringLiteral("/.hypridle.")
        + QString::number(QCoreApplication::applicationPid());
    if (!writeText(temp, changed)) {
        err() << "cannot write " << path << '\n';
        return 1;
    }
    QFile::remove(path);
    if (!QFile::rename(temp, path)) {
        QFile::remove(temp);
        err() << "cannot write " << path << '\n';
        return 1;
    }
    return 0;
}
