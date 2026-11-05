#pragma once

#include <QTextStream>

// One buffered stream per file descriptor for the whole tool, so output from
// different subcommands keeps its logical order when both are redirected.
QTextStream &out();
QTextStream &err();
