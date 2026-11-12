#pragma once

#include <QString>
#include <QStringList>

int compareImages(const QString &goldenPath, const QString &shotPath, const QString &label,
                  double tolerance, int pixelThreshold, const QString &failHint,
                  int readErrorCode);
int imageCompareMain(const QStringList &arguments);
int imageCropMain(const QStringList &arguments);
