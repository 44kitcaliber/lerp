#pragma once

#include <QJsonValue>
#include <QString>

QString homeDir();
QString xdgDir(const char *envVar, const QString &fallbackRel);
QString configHome();
QString dataHome();
QString stateHome();
QString cacheHome();
QString binHome();

// Find the directory containing plugins/builtin (LerpCore or installed shell).
QString findShellDir(const QString &repoRoot);

// Find the Mac UI root (containing ui/ and tests/).
QString findClassicUiRoot(const QString &repoRoot, QString *shellBase = nullptr);

// Find settings/schema/defaults.json for SettingsCore staleness checks.
QString findSchemaDefaults(const QString &repoRoot);

// Blank QML/JS comments and string bodies while preserving offsets and newlines.
QString maskQml(const QString &text);

// Locate Qt 6's qsb shader compiler.
QString findQsb();

// Lowercase alphanumeric-and-dash identifier with optional max length.
QString slugify(const QString &value, const QString &fallback, int maxLen = 0);

// Human-readable compact representation of a JSON value for diagnostics.
QString quoteValue(const QJsonValue &value);
