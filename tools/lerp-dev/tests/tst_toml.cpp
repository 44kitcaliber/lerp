#include "manifest.h"
#include "toml.h"

#include <QDir>
#include <QJsonArray>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTest>
#include <QTemporaryDir>

// Strict manifest.toml reader tests: accepted subset, rejected constructs,
// and golden JSON snapshot comparison.
class TestToml : public QObject
{
    Q_OBJECT

private slots:
    void realManifestMatchesGolden();
    void acceptedSubset();
    void rejectedConstructs_data();
    void rejectedConstructs();
    void validateReportsMissingSources();

private:
    static QString fixture(const QString &name);
    bool parse(const QString &text, QJsonObject *object, TomlError *error)
    {
        return parseToml(text, QStringLiteral("test.toml"), object, error);
    }
};

QString TestToml::fixture(const QString &name)
{
    return QStringLiteral(LERPDEV_SOURCE_DIR "/../..") + QLatin1Char('/') + name;
}

void TestToml::realManifestMatchesGolden()
{
    QFile goldenFile(fixture(QStringLiteral("tests/fixtures/manifest-golden.json")));
    QVERIFY(goldenFile.open(QIODevice::ReadOnly));
    QJsonParseError jsonError;
    const QJsonDocument golden = QJsonDocument::fromJson(goldenFile.readAll(), &jsonError);
    QVERIFY2(jsonError.error == QJsonParseError::NoError, qPrintable(jsonError.errorString()));

    QFile manifestFile(fixture(QStringLiteral("manifest.toml")));
    QVERIFY(manifestFile.open(QIODevice::ReadOnly));
    TomlError error;
    QJsonObject parsed;
    QVERIFY2(parseToml(QString::fromUtf8(manifestFile.readAll()),
                       QStringLiteral("manifest.toml"), &parsed, &error),
             qPrintable(QStringLiteral("%1:%2: %3").arg(error.line).arg(error.message)));
    QCOMPARE(parsed, golden.object());
}

void TestToml::acceptedSubset()
{
    const QString text = QStringLiteral(
        "# leading comment\n"
        "manifest_version = 1\n"
        "name = \"Lerp \\\"quoted\\\" \\t tab \\u00e9\"\n"
        "enabled = true\n"
        "disabled = false\n"
        "negative = -42\n"
        "\n"
        "[packages]\n"
        "required = [\n"
        "  \"one\",  # inline comment\n"
        "  \"two\",\n"
        "]\n"
        "empty = []\n"
        "\n"
        "[[components]]\n"
        "id = \"first\"\n"
        "[[components.entries]]\n"
        "source = \"a\"\n"
        "[[components.entries]]\n"
        "source = \"b\"\n"
        "[[components]]\n"
        "id = \"second\"\n"
        "[[components.entries]]\n"
        "source = \"c\"\n");
    TomlError error;
    QJsonObject object;
    QVERIFY2(parse(text, &object, &error),
             qPrintable(QStringLiteral("%1:%2").arg(error.line).arg(error.message)));
    QCOMPARE(object.value(QStringLiteral("manifest_version")).toInt(), 1);
    QCOMPARE(object.value(QStringLiteral("name")).toString(),
             QStringLiteral("Lerp \"quoted\" \t tab \u00e9"));
    QVERIFY(object.value(QStringLiteral("enabled")).toBool());
    QVERIFY(!object.value(QStringLiteral("disabled")).toBool());
    QCOMPARE(object.value(QStringLiteral("negative")).toInt(), -42);
    const QJsonArray required = object.value(QStringLiteral("packages")).toObject()
                                    .value(QStringLiteral("required")).toArray();
    QCOMPARE(required.size(), 2);
    QCOMPARE(required.at(1).toString(), QStringLiteral("two"));
    const QJsonArray components = object.value(QStringLiteral("components")).toArray();
    QCOMPARE(components.size(), 2);
    QCOMPARE(components.at(0).toObject().value(QStringLiteral("entries")).toArray().size(), 2);
    QCOMPARE(components.at(1).toObject().value(QStringLiteral("entries")).toArray()
                 .at(0).toObject().value(QStringLiteral("source")).toString(),
             QStringLiteral("c"));
}

void TestToml::rejectedConstructs_data()
{
    QTest::addColumn<QString>("text");
    QTest::addColumn<QString>("message");
    QTest::addColumn<int>("line");

    QTest::newRow("inline table") << "key = { a = 1 }\n"
                                  << "inline tables are not supported" << 1;
    QTest::newRow("literal string") << "key = 'raw'\n"
                                    << "literal strings are not supported; use a basic \"string\"" << 1;
    QTest::newRow("float") << "key = 1.5\n" << "floats are not supported; only integers" << 1;
    QTest::newRow("date") << "key = 2026-11-21\n" << "dates and times are not supported" << 1;
    QTest::newRow("multi-line string") << "key = \"\"\"a\nb\"\"\"\n"
                                       << "multi-line strings are not supported" << 1;
    QTest::newRow("dotted key") << "a.b = 1\n" << "dotted keys are not supported" << 1;
    QTest::newRow("duplicate key") << "a = 1\na = 2\n"
                                   << "duplicate key 'a' in this table" << 2;
    QTest::newRow("bad escape") << "a = \"\\q\"\n" << "unsupported escape '\\q'" << 1;
    QTest::newRow("leading zero") << "a = 01\n" << "integers may not have leading zeros" << 1;
    QTest::newRow("unterminated array") << "a = [1, 2\n" << "unterminated array" << 2;
    QTest::newRow("unterminated string") << "a = \"x\n" << "multi-line strings are not supported" << 1;
    QTest::newRow("array of values header") << "[[a]]\n[a]\n"
                                            << "table 'a' is an array of tables; use [[...]]" << 2;
    QTest::newRow("unknown word") << "a = yes\n" << "unsupported value 'yes'" << 1;
    QTest::newRow("no equals") << "a 1\n" << "expected '=' after the key" << 1;
}

void TestToml::rejectedConstructs()
{
    QFETCH(QString, text);
    QFETCH(QString, message);
    QFETCH(int, line);
    TomlError error;
    QJsonObject object;
    QVERIFY(!parse(text, &object, &error));
    QCOMPARE(error.message, message);
    QCOMPARE(error.line, line);
}

void TestToml::validateReportsMissingSources()
{
    QTemporaryDir dir;
    QVERIFY(dir.isValid());
    const QString path = dir.filePath(QStringLiteral("manifest.toml"));
    QFile file(path);
    QVERIFY(file.open(QIODevice::WriteOnly));
    file.write(
        "manifest_version = 1\n"
        "[packages]\nrequired = []\nbuild = []\noptional = []\n"
        "[rice]\nversion = \"1\"\n"
        "[assumptions]\nplatform = \"x\"\n"
        "[[components]]\n"
        "id = \"thing\"\n"
        "type = \"tree\"\n"
        "source = \"does-not-exist\"\n"
        "destination = \"@config@/thing\"\n");
    file.close();

    Manifest manifest(dir.path(), path);
    QString error;
    QVERIFY(manifest.load(&error));
    QCOMPARE(manifest.validate(), 1);
    const QList<QStringList> rows = manifest.rows();
    QCOMPARE(rows.size(), 1);
    QCOMPARE(rows.first().at(1), QStringLiteral("tree"));
    QVERIFY(!rows.first().at(3).contains(QStringLiteral("@config@")));
}

QTEST_GUILESS_MAIN(TestToml)
#include "tst_toml.moc"
