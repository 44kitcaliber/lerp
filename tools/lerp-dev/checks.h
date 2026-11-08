#pragma once

#include <QStringList>

// Repo checks shared by lerp-dev. Each returns a process exit code.
int luaCheckMain(const QStringList &arguments);
int timerCheckMain(const QStringList &arguments);
int namingCheckMain(const QStringList &arguments);
int licenseCheckMain(const QStringList &arguments);
int motionCheckMain(const QStringList &arguments);
int exportScanMain(const QStringList &arguments);
