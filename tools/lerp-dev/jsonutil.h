#pragma once

#include <QJsonValue>
#include <QString>

// Deterministic two-space JSON formatter.
QString jsonPretty(const QJsonValue &value, int depth = 0);
