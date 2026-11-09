#pragma once

#include <QStringList>

int sanitizeConfigMain(const QStringList &arguments);
int sanitizeEnvMain(const QStringList &arguments);
int stripUserBlockMain(const QStringList &arguments);
int mergeUserBlockMain(const QStringList &arguments);
int removeHypridleHookMain(const QStringList &arguments);
int enableSleepLockMain(const QStringList &arguments);
