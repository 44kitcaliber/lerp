#pragma once

#include <QJsonObject>
#include <QString>

// A deliberately small TOML reader for manifest.toml.
//
// Supported: [table] and [[array.of.tables]] headers (dotted names), bare keys,
// basic "strings" with the standard escapes, integers, booleans, and arrays
// (multi-line, trailing commas). Comments are allowed everywhere outside a
// string. Everything else is a hard error naming the file and line; the reader
// never skips or guesses at input it does not understand.
struct TomlError {
    int line = 0;
    QString message;
};

bool parseToml(const QString &text, const QString &fileName, QJsonObject *out, TomlError *error);
