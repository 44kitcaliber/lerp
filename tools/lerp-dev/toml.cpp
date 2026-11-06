#include "io.h"
#include "toml.h"

#include <QJsonArray>
#include <QJsonValue>

#include <memory>

namespace {

struct Table;

struct Node {
    enum Kind { String, Integer, Boolean, Array, TableValue };
    Kind kind = String;
    QString string;
    qlonglong integer = 0;
    bool boolean = false;
    QList<Node> array;
    std::shared_ptr<Table> table;

    static Node makeString(const QString &value)
    {
        Node node;
        node.kind = String;
        node.string = value;
        return node;
    }
    static Node makeInteger(qlonglong value)
    {
        Node node;
        node.kind = Integer;
        node.integer = value;
        return node;
    }
    static Node makeBoolean(bool value)
    {
        Node node;
        node.kind = Boolean;
        node.boolean = value;
        return node;
    }
    static Node makeArray()
    {
        Node node;
        node.kind = Array;
        return node;
    }
    static Node makeTable()
    {
        Node node;
        node.kind = TableValue;
        node.table = std::make_shared<Table>();
        return node;
    }
};

struct Table {
    QList<QPair<QString, Node>> items;

    Node *find(const QString &key)
    {
        for (auto &item : items)
            if (item.first == key)
                return &item.second;
        return nullptr;
    }
    const Node *find(const QString &key) const
    {
        for (const auto &item : items)
            if (item.first == key)
                return &item.second;
        return nullptr;
    }
    void insert(const QString &key, const Node &node) { items.append({key, node}); }
};

QJsonValue toJson(const Node &node)
{
    switch (node.kind) {
    case Node::String:
        return QJsonValue(node.string);
    case Node::Integer:
        return QJsonValue(double(node.integer));
    case Node::Boolean:
        return QJsonValue(node.boolean);
    case Node::Array: {
        QJsonArray array;
        for (const Node &item : node.array)
            array.append(toJson(item));
        return array;
    }
    case Node::TableValue: {
        QJsonObject object;
        if (node.table) {
            for (const auto &item : node.table->items)
                object.insert(item.first, toJson(item.second));
        }
        return object;
    }
    }
    return QJsonValue();
}

class Parser
{
public:
    Parser(const QString &text, QString fileName)
        : m_text(text)
        , m_file(std::move(fileName))
    {
    }

    bool parse(QJsonObject *out, TomlError *error)
    {
        try {
            run();
            *out = toJson(Node{Node::TableValue, {}, 0, false, {}, m_root}).toObject();
            return true;
        } catch (const Failure &failure) {
            error->line = failure.line;
            error->message = failure.message;
            return false;
        }
    }

private:
    struct Failure {
        int line;
        QString message;
    };

    [[noreturn]] void fail(const QString &message) const
    {
        throw Failure{line(), message};
    }

    int line() const
    {
        int number = 1;
        for (int i = 0; i < m_pos && i < m_text.size(); ++i)
            if (m_text.at(i) == QLatin1Char('\n'))
                ++number;
        return number;
    }

    QChar peek(int offset = 0) const
    {
        const int at = m_pos + offset;
        return at >= 0 && at < m_text.size() ? m_text.at(at) : QChar();
    }

    bool atEnd() const { return m_pos >= m_text.size(); }

    // Horizontal whitespace only: a newline ends a key/value line.
    void skipHorizontal()
    {
        while (!atEnd() && (peek() == QLatin1Char(' ') || peek() == QLatin1Char('\t')))
            ++m_pos;
    }

    void skipComment()
    {
        while (!atEnd() && peek() != QLatin1Char('\n'))
            ++m_pos;
    }

    // Whitespace and comments, including newlines: for the inside of arrays.
    void skipMultiline()
    {
        for (;;) {
            if (!atEnd() && (peek() == QLatin1Char(' ') || peek() == QLatin1Char('\t')
                             || peek() == QLatin1Char('\r') || peek() == QLatin1Char('\n'))) {
                ++m_pos;
                continue;
            }
            if (peek() == QLatin1Char('#')) {
                skipComment();
                continue;
            }
            return;
        }
    }

    void expectLineEnd()
    {
        skipHorizontal();
        if (peek() == QLatin1Char('#'))
            skipComment();
        if (atEnd())
            return;
        if (peek() == QLatin1Char('\r') && peek(1) == QLatin1Char('\n')) {
            m_pos += 2;
            return;
        }
        if (peek() == QLatin1Char('\n')) {
            ++m_pos;
            return;
        }
        fail(QStringLiteral("expected a newline after the value"));
    }

    void run()
    {
        m_root = std::make_shared<Table>();
        m_current = m_root.get();
        while (!atEnd()) {
            skipMultiline();
            if (atEnd())
                break;
            if (peek() == QLatin1Char('\n')) {
                ++m_pos;
                continue;
            }
            if (peek() == QLatin1Char('\r') && peek(1) == QLatin1Char('\n')) {
                m_pos += 2;
                continue;
            }
            if (peek() == QLatin1Char('[')) {
                readHeader();
                expectLineEnd();
                continue;
            }
            readAssignment();
            expectLineEnd();
        }
    }

    QString readKey(bool headerPart = false)
    {
        if (!(peek().isLetterOrNumber() || peek() == QLatin1Char('_') || peek() == QLatin1Char('-')))
            fail(QStringLiteral("expected a bare key"));
        const int start = m_pos;
        while (!atEnd()
               && (peek().isLetterOrNumber() || peek() == QLatin1Char('_')
                   || peek() == QLatin1Char('-'))) {
            ++m_pos;
        }
        if (!headerPart && peek() == QLatin1Char('.'))
            fail(QStringLiteral("dotted keys are not supported"));
        return m_text.mid(start, m_pos - start);
    }

    void readHeader()
    {
        ++m_pos;   // '['
        const bool array = peek() == QLatin1Char('[');
        if (array)
            ++m_pos;
        skipHorizontal();
        QStringList path;
        for (;;) {
            path << readKey(true);
            skipHorizontal();
            if (peek() == QLatin1Char('.')) {
                ++m_pos;
                skipHorizontal();
                continue;
            }
            break;
        }
        if (peek() != QLatin1Char(']'))
            fail(QStringLiteral("expected ']' at the end of a table header"));
        ++m_pos;
        if (array) {
            if (peek() != QLatin1Char(']'))
                fail(QStringLiteral("expected ']]' at the end of an array-of-tables header"));
            ++m_pos;
        }

        if (array)
            appendTable(path);
        else
            openTable(path);
    }

    void openTable(const QStringList &path)
    {
        Table *table = m_root.get();
        for (int i = 0; i < path.size(); ++i) {
            const QString &key = path.at(i);
            Node *node = table->find(key);
            const bool last = i == path.size() - 1;
            if (!node) {
                Node created = Node::makeTable();
                table->insert(key, created);
                node = table->find(key);
            }
            if (node->kind == Node::Array) {
                if (node->array.isEmpty() || node->array.last().kind != Node::TableValue)
                    fail(QStringLiteral("table '%1' is an array, not a table").arg(key));
                if (last)
                    fail(QStringLiteral("table '%1' is an array of tables; use [[...]]").arg(key));
                table = node->array.last().table.get();
                continue;
            }
            if (node->kind != Node::TableValue)
                fail(QStringLiteral("table '%1' is already defined as a value").arg(key));
            table = node->table.get();
        }
        m_current = table;
    }

    void appendTable(const QStringList &path)
    {
        Table *table = m_root.get();
        for (int i = 0; i < path.size() - 1; ++i) {
            const QString &key = path.at(i);
            Node *node = table->find(key);
            if (!node) {
                table->insert(key, Node::makeTable());
                node = table->find(key);
            }
            if (node->kind == Node::Array) {
                if (node->array.isEmpty() || node->array.last().kind != Node::TableValue)
                    fail(QStringLiteral("array '%1' has no table").arg(key));
                table = node->array.last().table.get();
                continue;
            }
            if (node->kind != Node::TableValue)
                fail(QStringLiteral("'%1' is not a table").arg(key));
            table = node->table.get();
        }
        const QString &key = path.last();
        Node *node = table->find(key);
        if (!node) {
            table->insert(key, Node::makeArray());
            node = table->find(key);
        }
        if (node->kind != Node::Array)
            fail(QStringLiteral("'%1' is not an array of tables").arg(key));
        node->array.append(Node::makeTable());
        m_current = node->array.last().table.get();
    }

    void readAssignment()
    {
        const QString key = readKey();
        skipHorizontal();
        if (peek() != QLatin1Char('='))
            fail(QStringLiteral("expected '=' after the key"));
        ++m_pos;
        skipHorizontal();
        if (m_current->find(key))
            fail(QStringLiteral("duplicate key '%1' in this table").arg(key));
        m_current->insert(key, readValue());
    }

    Node readValue()
    {
        const QChar c = peek();
        if (c == QLatin1Char('"'))
            return readString();
        if (c == QLatin1Char('['))
            return readArray();
        if (c == QLatin1Char('{'))
            fail(QStringLiteral("inline tables are not supported"));
        if (c == QLatin1Char('\''))
            fail(QStringLiteral("literal strings are not supported; use a basic \"string\""));
        if (c.isDigit() || c == QLatin1Char('+') || c == QLatin1Char('-'))
            return readNumber();
        if (c.isLetter()) {
            const int start = m_pos;
            while (!atEnd() && (peek().isLetterOrNumber() || peek() == QLatin1Char('_')))
                ++m_pos;
            const QString word = m_text.mid(start, m_pos - start);
            if (word == QLatin1String("true"))
                return Node::makeBoolean(true);
            if (word == QLatin1String("false"))
                return Node::makeBoolean(false);
            if (word == QLatin1String("inf") || word == QLatin1String("nan"))
                fail(QStringLiteral("floats are not supported"));
            fail(QStringLiteral("unsupported value '%1'").arg(word));
        }
        fail(QStringLiteral("expected a value"));
    }

    Node readNumber()
    {
        const int start = m_pos;
        if (peek() == QLatin1Char('+') || peek() == QLatin1Char('-'))
            ++m_pos;
        while (peek().isDigit())
            ++m_pos;
        if (peek() == QLatin1Char('.') || peek() == QLatin1Char('e') || peek() == QLatin1Char('E'))
            fail(QStringLiteral("floats are not supported; only integers"));
        if (peek() == QLatin1Char('-') || peek() == QLatin1Char(':'))
            fail(QStringLiteral("dates and times are not supported"));
        const QString raw = m_text.mid(start, m_pos - start);
        bool ok = false;
        const qlonglong value = raw.toLongLong(&ok, 10);
        if (!ok)
            fail(QStringLiteral("invalid integer '%1'").arg(raw));
        const QString digits = (raw.startsWith(QLatin1Char('-')) || raw.startsWith(QLatin1Char('+')))
            ? raw.mid(1) : raw;
        if (digits.size() > 1 && digits.startsWith(QLatin1Char('0')))
            fail(QStringLiteral("integers may not have leading zeros"));
        return Node::makeInteger(value);
    }

    Node readString()
    {
        if (peek(1) == QLatin1Char('"') && peek(2) == QLatin1Char('"'))
            fail(QStringLiteral("multi-line strings are not supported"));
        ++m_pos;   // opening quote
        QString out;
        for (;;) {
            if (atEnd())
                fail(QStringLiteral("unterminated string"));
            const QChar c = peek();
            if (c == QLatin1Char('"')) {
                ++m_pos;
                return Node::makeString(out);
            }
            if (c == QLatin1Char('\n'))
                fail(QStringLiteral("multi-line strings are not supported"));
            if (c != QLatin1Char('\\')) {
                out += c;
                ++m_pos;
                continue;
            }
            ++m_pos;
            if (atEnd())
                fail(QStringLiteral("unterminated escape"));
            const QChar escape = peek();
            ++m_pos;
            switch (escape.unicode()) {
            case '"': out += QLatin1Char('"'); break;
            case '\\': out += QLatin1Char('\\'); break;
            case 'b': out += QLatin1Char('\b'); break;
            case 't': out += QLatin1Char('\t'); break;
            case 'n': out += QLatin1Char('\n'); break;
            case 'f': out += QLatin1Char('\f'); break;
            case 'r': out += QLatin1Char('\r'); break;
            case 'u':
            case 'U': {
                const int count = escape == QLatin1Char('u') ? 4 : 8;
                if (m_pos + count > m_text.size())
                    fail(QStringLiteral("truncated unicode escape"));
                bool ok = false;
                const uint code = m_text.mid(m_pos, count).toUInt(&ok, 16);
                if (!ok || code > 0x10ffff || (code >= 0xd800 && code <= 0xdfff))
                    fail(QStringLiteral("invalid unicode escape"));
                const char32_t ucs4[] = {char32_t(code)};
                out += QString::fromUcs4(ucs4, 1);
                m_pos += count;
                break;
            }
            default:
                fail(QStringLiteral("unsupported escape '\\%1'").arg(escape));
            }
        }
    }

    Node readArray()
    {
        ++m_pos;   // '['
        Node array = Node::makeArray();
        for (;;) {
            skipMultiline();
            if (atEnd())
                fail(QStringLiteral("unterminated array"));
            if (peek() == QLatin1Char(']')) {
                ++m_pos;
                return array;
            }
            array.array.append(readValue());
            skipMultiline();
            if (atEnd())
                fail(QStringLiteral("unterminated array"));
            if (peek() == QLatin1Char(',')) {
                ++m_pos;
                continue;
            }
            if (peek() == QLatin1Char(']')) {
                ++m_pos;
                return array;
            }
            fail(QStringLiteral("expected ',' or ']' in an array"));
        }
    }

    QString m_text;
    QString m_file;
    int m_pos = 0;
    std::shared_ptr<Table> m_root;
    Table *m_current = nullptr;
};

} // namespace

bool parseToml(const QString &text, const QString &fileName, QJsonObject *out, TomlError *error)
{
    Parser parser(text, fileName);
    return parser.parse(out, error);
}
