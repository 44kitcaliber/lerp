#include "socket.h"

#include "io.h"

#include <QLocalServer>
#include <QTextStream>
#include <QThread>

// Test helper: hold a Unix socket open so launcher tests can simulate a
// compositor that is accepting connections. The process exits after the
// timeout (or when the caller kills it).
int socketHoldMain(const QStringList &arguments)
{
    if (arguments.isEmpty() || arguments.size() > 2) {
        err() << "usage: lerp-dev socket-hold <path> [seconds]\n";
        return 2;
    }
    bool ok = true;
    int seconds = 30;
    if (arguments.size() == 2) {
        seconds = arguments.at(1).toInt(&ok);
        if (!ok || seconds < 1) {
            err() << "lerp-dev socket-hold: seconds must be a positive integer\n";
            return 2;
        }
    }
    const QString path = arguments.first();
    QLocalServer::removeServer(path);
    QLocalServer server;
    if (!server.listen(path)) {
        err() << "lerp-dev socket-hold: cannot listen on " << path << ": "
              << server.errorString() << "\n";
        return 1;
    }
    out() << path << "\n";
    out().flush();
    QThread::sleep(static_cast<unsigned long>(seconds));
    return 0;
}
