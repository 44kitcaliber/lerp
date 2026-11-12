#include "imageops.h"

#include "io.h"

#include <QFileInfo>
#include <QImage>
#include <QTextStream>

#include <cmath>
#include <cstdlib>

namespace {

bool takeValue(const QStringList &arguments, int *index, QString *value)
{
    if (*index + 1 >= arguments.size())
        return false;
    *value = arguments.at(++(*index));
    return true;
}

} // namespace

int compareImages(const QString &goldenPath, const QString &shotPath, const QString &label,
                  double tolerance, int pixelThreshold, const QString &failHint,
                  int readErrorCode)
{
    QImage golden(goldenPath);
    QImage shot(shotPath);
    if (golden.isNull() || shot.isNull()) {
        err() << label << ": cannot read images\n";
        return readErrorCode;
    }
    golden = golden.convertToFormat(QImage::Format_RGB888);
    shot = shot.convertToFormat(QImage::Format_RGB888);
    if (golden.size() != shot.size()) {
        err() << label << QStringLiteral(": FAIL size mismatch: golden %1x%2, shot %3x%4\n")
                              .arg(golden.width()).arg(golden.height())
                              .arg(shot.width()).arg(shot.height());
        return 1;
    }
    int bad = 0;
    const int width = golden.width();
    const int height = golden.height();
    for (int y = 0; y < height; ++y) {
        const uchar *left = golden.constScanLine(y);
        const uchar *right = shot.constScanLine(y);
        for (int x = 0; x < width; ++x) {
            const int offset = x * 3;
            if (std::abs(int(left[offset]) - int(right[offset])) > pixelThreshold
                || std::abs(int(left[offset + 1]) - int(right[offset + 1])) > pixelThreshold
                || std::abs(int(left[offset + 2]) - int(right[offset + 2])) > pixelThreshold)
                ++bad;
        }
    }
    const double percent = double(bad) / (width * height) * 100.0;
    out() << label << QStringLiteral(": %1/%2 pixels differ beyond %3/255 (%4%; tolerance %5%)\n")
                          .arg(bad).arg(width * height).arg(pixelThreshold)
                          .arg(percent, 0, 'f', 3).arg(tolerance, 0, 'f', 3);
    if (percent > tolerance) {
        err() << label << ": FAIL (" << failHint << ")\n";
        return 1;
    }
    out() << label << ": OK\n";
    return 0;
}

int imageCompareMain(const QStringList &arguments)
{
    QString goldenPath;
    QString shotPath;
    QString label = QStringLiteral("image");
    double tolerance = 0.5;
    int pixelThreshold = 16;
    for (int i = 0; i < arguments.size(); ++i) {
        const QString &argument = arguments.at(i);
        QString value;
        if (argument == QLatin1String("--golden") && takeValue(arguments, &i, &value))
            goldenPath = value;
        else if (argument == QLatin1String("--shot") && takeValue(arguments, &i, &value))
            shotPath = value;
        else if (argument == QLatin1String("--label") && takeValue(arguments, &i, &value))
            label = value;
        else if (argument == QLatin1String("--tolerance") && takeValue(arguments, &i, &value))
            tolerance = value.toDouble();
        else if (argument == QLatin1String("--pixel-threshold")
                 && takeValue(arguments, &i, &value))
            pixelThreshold = value.toInt();
        else {
            err() << label << ": unknown or incomplete argument: " << argument << '\n';
            return 2;
        }
    }
    if (goldenPath.isEmpty() || shotPath.isEmpty()) {
        err() << "usage: lerp-dev image-compare --golden FILE --shot FILE "
                 "[--tolerance PERCENT] [--pixel-threshold N] [--label NAME]\n";
        return 2;
    }
    if (tolerance < 0 || tolerance > 100) {
        err() << label << ": --tolerance must be between 0 and 100\n";
        return 2;
    }
    if (pixelThreshold < 0 || pixelThreshold > 255) {
        err() << label << ": --pixel-threshold must be between 0 and 255\n";
        return 2;
    }
    return compareImages(goldenPath, shotPath, label, tolerance, pixelThreshold,
                         QStringLiteral("layout, theme or rendering changed"), 2);
}

int imageCropMain(const QStringList &arguments)
{
    QString shotPath;
    int x = 0;
    int y = 0;
    int width = 0;
    int height = 0;
    int monitorX = 0;
    int monitorY = 0;
    int inset = 3;
    double scale = 1.0;
    for (int i = 0; i < arguments.size(); ++i) {
        const QString &argument = arguments.at(i);
        QString value;
        if (argument == QLatin1String("--shot") && takeValue(arguments, &i, &value))
            shotPath = value;
        else if (argument == QLatin1String("--x") && takeValue(arguments, &i, &value))
            x = value.toInt();
        else if (argument == QLatin1String("--y") && takeValue(arguments, &i, &value))
            y = value.toInt();
        else if (argument == QLatin1String("--width") && takeValue(arguments, &i, &value))
            width = value.toInt();
        else if (argument == QLatin1String("--height") && takeValue(arguments, &i, &value))
            height = value.toInt();
        else if (argument == QLatin1String("--monitor-x") && takeValue(arguments, &i, &value))
            monitorX = value.toInt();
        else if (argument == QLatin1String("--monitor-y") && takeValue(arguments, &i, &value))
            monitorY = value.toInt();
        else if (argument == QLatin1String("--inset") && takeValue(arguments, &i, &value))
            inset = value.toInt();
        else if (argument == QLatin1String("--scale") && takeValue(arguments, &i, &value))
            scale = value.toDouble();
        else {
            err() << "image-crop: unknown or incomplete argument: " << argument << '\n';
            return 2;
        }
    }
    if (shotPath.isEmpty() || width <= 0 || height <= 0) {
        err() << "usage: lerp-dev image-crop --shot FILE --x X --y Y --width W --height H "
                 "[--monitor-x X] [--monitor-y Y] [--scale S] [--inset N]\n";
        return 2;
    }
    if (inset < 0 || inset * 2 >= width || inset * 2 >= height || scale <= 0) {
        err() << "image-crop: invalid inset or scale\n";
        return 2;
    }
    QImage image(shotPath);
    if (image.isNull()) {
        err() << "image-crop: cannot read " << shotPath << '\n';
        return 2;
    }
    const int px = int(std::nearbyint((x - monitorX) * scale));
    const int py = int(std::nearbyint((y - monitorY) * scale));
    const int pw = int(std::nearbyint(width * scale));
    const int ph = int(std::nearbyint(height * scale));
    const int ix = int(std::nearbyint(inset * scale));
    const int iy = int(std::nearbyint(inset * scale));
    const QRect crop(px + ix, py + iy, pw - 2 * ix, ph - 2 * iy);
    const QImage cropped = image.copy(crop);
    if (cropped.isNull()) {
        err() << "image-crop: crop is outside the screenshot\n";
        return 2;
    }
    const QImage resized = cropped.scaled(width - 2 * inset, height - 2 * inset,
                                          Qt::IgnoreAspectRatio, Qt::SmoothTransformation);
    if (!resized.save(shotPath, "PNG")) {
        err() << "image-crop: cannot write " << shotPath << '\n';
        return 2;
    }
    return 0;
}
