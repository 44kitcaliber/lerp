#pragma once

#include <QJsonObject>
#include <QString>
#include <QStringList>

// The installer manifest (manifest.toml), read through the strict TOML subset.
class Manifest
{
public:
    explicit Manifest(const QString &root, const QString &file);

    // Locates the repository root and manifest, honouring LERP_ROOT and
    // LERP_MANIFEST. Sets *error when the manifest file is missing.
    static Manifest locate(QString *error);

    bool load(QString *error);
    const QJsonObject &data() const { return m_data; }
    const QString &root() const { return m_root; }
    const QString &file() const { return m_file; }

    QJsonArray components() const;
    QList<QStringList> rows() const;
    int validate() const;


    QString expand(const QString &value) const;
    QString repoRoot(const QString &repoName) const;

    static QString rootFromExecutable();
    static QString repoRoot(const QString &repoName, const QString &sessionRoot);
    static QJsonObject roots();

private:
    QString m_root;
    QString m_file;
    QJsonObject m_data;
};

int manifestMain(const QStringList &arguments);
