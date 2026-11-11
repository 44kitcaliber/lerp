#include "tone.h"

#include "io.h"

#include <QFile>
#include <QTextStream>

#include <cmath>

namespace {

struct Image {
    int width = 0;
    int height = 0;
    QByteArray rgb;
};

bool readPpm(const QString &path, Image *image, QString *error)
{
    QFile file(path);
    if (!file.open(QIODevice::ReadOnly)) {
        *error = QStringLiteral("cannot read %1").arg(path);
        return false;
    }
    const QByteArray data = file.readAll();
    if (!data.startsWith("P6")) {
        *error = QStringLiteral("the capture is not a PPM image");
        return false;
    }
    int position = 2;
    QList<int> tokens;
    while (tokens.size() < 3) {
        while (position < data.size()
               && (data.at(position) == ' ' || data.at(position) == '\t'
                   || data.at(position) == '\r' || data.at(position) == '\n'))
            ++position;
        if (position < data.size() && data.at(position) == '#') {
            while (position < data.size() && data.at(position) != '\r'
                   && data.at(position) != '\n')
                ++position;
            continue;
        }
        const int start = position;
        while (position < data.size()
               && !(data.at(position) == ' ' || data.at(position) == '\t'
                    || data.at(position) == '\r' || data.at(position) == '\n'))
            ++position;
        bool ok = false;
        const int value = data.mid(start, position - start).toInt(&ok);
        if (!ok) {
            *error = QStringLiteral("invalid PPM header");
            return false;
        }
        tokens << value;
    }
    while (position < data.size()
           && (data.at(position) == ' ' || data.at(position) == '\t'
               || data.at(position) == '\r' || data.at(position) == '\n'))
        ++position;
    image->width = tokens.at(0);
    image->height = tokens.at(1);
    image->rgb = data.mid(position);
    if (image->width <= 0 || image->height <= 0 || image->rgb.size() < 3) {
        *error = QStringLiteral("the capture is not a PPM image");
        return false;
    }
    return true;
}

double luminance(int r, int g, int b)
{
    return (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
}

void regionStats(const Image &image, int x0, int y0, int x1, int y1, double *mean,
                 double *spread)
{
    double total = 0.0, totalSquared = 0.0;
    int count = 0;
    for (int y = y0; y < y1; ++y) {
        const int row = (y * image.width + x0) * 3;
        for (int x = x0; x < x1; ++x) {
            const int index = row + (x - x0) * 3;
            if (index + 2 >= image.rgb.size())
                break;
            const double value = luminance(static_cast<unsigned char>(image.rgb.at(index)),
                                           static_cast<unsigned char>(image.rgb.at(index + 1)),
                                           static_cast<unsigned char>(image.rgb.at(index + 2)));
            total += value;
            totalSquared += value * value;
            ++count;
        }
    }
    if (count == 0) {
        *mean = 0.0;
        *spread = 0.0;
        return;
    }
    *mean = total / count;
    const double variance = qMax(0.0, totalSquared / count - (*mean) * (*mean));
    *spread = std::sqrt(variance);
}

} // namespace

int toneMain(const QStringList &arguments)
{
    // Accept IMAGE X Y W H [IX IY IW IH]; also tolerate legacy leading SCALE from tone.sh.
    const int n = arguments.size();
    if (n != 5 && n != 6 && n != 9 && n != 10) {
        err() << "usage: lerp-dev tone IMAGE X Y W H [IX IY IW IH]\n";
        return 2;
    }
    const int base = (n == 6 || n == 10) ? 2 : 1;
    const QString path = arguments.at(0);
    const double x = arguments.at(base).toDouble();
    const double y = arguments.at(base + 1).toDouble();
    const double width = arguments.at(base + 2).toDouble();
    const double height = arguments.at(base + 3).toDouble();
    QList<double> inner;
    if (n >= base + 8) {
        for (int i = base + 4; i < base + 8; ++i)
            inner << arguments.at(i).toDouble();
    }
    Image image;
    QString error;
    if (!readPpm(path, &image, &error)) {
        err() << "tone: " << error << '\n';
        return 1;
    }
    double mean = 0.0, spread = 0.0;
    regionStats(image, 0, 0, image.width, image.height, &mean, &spread);
    if (inner.size() == 4 && inner.at(2) > 0 && inner.at(3) > 0) {
        const double rx = image.width / (width == 0 ? 1 : width);
        const double ry = image.height / (height == 0 ? 1 : height);
        int cx = int((inner.at(0) - x) * rx);
        int cy = int((inner.at(1) - y) * ry);
        int cw = int(inner.at(2) * rx);
        int ch = int(inner.at(3) * ry);
        if (cx < 0) {
            cw += cx;
            cx = 0;
        }
        if (cy < 0) {
            ch += cy;
            cy = 0;
        }
        if (cx + cw > image.width)
            cw = image.width - cx;
        if (cy + ch > image.height)
            ch = image.height - cy;
        cw = qMax(0, cw);
        ch = qMax(0, ch);
        if (cw > 0 && ch > 0) {
            double insideMean = 0.0, insideSpread = 0.0;
            regionStats(image, cx, cy, cx + cw, cy + ch, &insideMean, &insideSpread);
            const double total = double(image.width) * image.height;
            const double inside = double(cw) * ch;
            if (total - inside >= total * 0.08 && total > inside)
                mean = (mean * total - insideMean * inside) / (total - inside);
        }
    }
    out() << QString::number(mean, 'f', 6) << ' ' << QString::number(spread, 'f', 6) << '\n';
    return 0;
}
