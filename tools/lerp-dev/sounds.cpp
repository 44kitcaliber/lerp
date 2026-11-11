#include "sounds.h"

#include "io.h"
#include "util.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QTextStream>
#include <QVector>

#include <algorithm>
#include <cmath>
#include <random>

namespace {

constexpr int kSampleRate = 48000;
constexpr double kPi = 3.14159265358979323846;

using Samples = QVector<double>;

int samplesFor(double seconds)
{
    return int(kSampleRate * seconds);
}

Samples timeAxis(double seconds)
{
    Samples samples(samplesFor(seconds));
    for (int i = 0; i < samples.size(); ++i)
        samples[i] = double(i) / kSampleRate;
    return samples;
}

Samples envelope(const Samples &t, double attack, double decay, double curve = 1.6)
{
    Samples result(t.size());
    for (int i = 0; i < t.size(); ++i) {
        const double a = qBound(0.0, t[i] / qMax(attack, 1e-5), 1.0);
        const double curved = 0.5 - 0.5 * std::cos(kPi * a);
        result[i] = curved * std::exp(-std::pow(t[i] / decay, curve));
    }
    return result;
}

Samples glide(double from, double to, const Samples &t, double k = 14.0)
{
    Samples result(t.size());
    double phase = 0.0;
    for (int i = 0; i < t.size(); ++i) {
        const double frequency = to + (from - to) * std::exp(-t[i] * k);
        phase += 2.0 * kPi * frequency / kSampleRate;
        result[i] = std::sin(phase);
    }
    return result;
}

Samples bell(const Samples &t, double base, const QVector<double> &ratios,
             const QVector<double> &amps, const QVector<double> &decays, double attack = 0.006)
{
    Samples result(t.size());
    for (int r = 0; r < ratios.size(); ++r) {
        const Samples env = envelope(t, attack, decays.at(r));
        for (int i = 0; i < t.size(); ++i)
            result[i] += amps.at(r) * std::sin(2.0 * kPi * base * ratios.at(r) * t[i]) * env[i];
    }
    return result;
}

Samples lowPass(const Samples &input, double cutoff)
{
    // One-pole low-pass: gentle and non-resonant, matching the house style.
    Samples result(input.size());
    const double alpha = 1.0 - std::exp(-2.0 * kPi * cutoff / kSampleRate);
    double state = 0.0;
    for (int i = 0; i < input.size(); ++i) {
        state += alpha * (input[i] - state);
        result[i] = state;
    }
    return result;
}

Samples noise(std::mt19937 &rng, int count)
{
    std::normal_distribution<double> distribution(0.0, 1.0);
    Samples result(count);
    for (double &value : result)
        value = distribution(rng);
    return result;
}

Samples room(const Samples &input, double seconds, double mix, double cutoff)
{
    const int taps = samplesFor(seconds);
    if (taps <= 0)
        return input;
    Samples result(input.size() + taps);
    for (int i = 0; i < input.size(); ++i)
        result[i] = (1.0 - mix) * input[i];
    // Three short combs: a small, dark room rather than a concert hall.
    for (const double delay : {0.031, 0.047, 0.071}) {
        const int offset = int(delay * kSampleRate);
        double previous = 0.0;
        for (int i = offset; i < result.size(); ++i) {
            const double source = i - offset < input.size() ? input[i - offset] : 0.0;
            previous = source + previous * 0.35;
            result[i] += mix * previous * 0.35;
        }
    }
    return lowPass(result, cutoff);
}

Samples finish(Samples input, double peakDb = -9.0, double tail = 0.05)
{
    const int fade = samplesFor(tail);
    if (fade > 0 && input.size() > fade) {
        for (int i = 0; i < fade; ++i) {
            const double factor = 1.0 - double(i) / fade;
            input[input.size() - fade + i] *= factor * factor;
        }
    }
    double mean = 0.0;
    for (double value : input)
        mean += value;
    mean /= qMax(1, input.size());
    double peak = 0.0;
    for (double &value : input) {
        value -= mean;
        peak = qMax(peak, std::abs(value));
    }
    if (peak <= 0)
        peak = 1.0;
    const double scale = std::pow(10.0, peakDb / 20.0) / peak;
    for (double &value : input)
        value *= scale;
    return input;
}

bool writeWav(const QString &path, const Samples &samples)
{
    QFile file(path);
    if (!file.open(QIODevice::WriteOnly))
        return false;
    const quint32 dataSize = quint32(samples.size() * 2);
    QByteArray header;
    const auto append32 = [&header](quint32 value) {
        for (int shift = 0; shift < 32; shift += 8)
            header.append(char((value >> shift) & 0xff));
    };
    const auto append16 = [&header](quint16 value) {
        header.append(char(value & 0xff));
        header.append(char((value >> 8) & 0xff));
    };
    header += "RIFF";
    append32(36 + dataSize);
    header += "WAVEfmt ";
    append32(16);
    append16(1);          // PCM
    append16(1);          // mono
    append32(kSampleRate);
    append32(kSampleRate * 2);
    append16(2);
    append16(16);
    header += "data";
    append32(dataSize);
    file.write(header);
    QByteArray pcm;
    pcm.reserve(int(dataSize));
    for (double value : samples) {
        const qint16 sample = qint16(qBound(-1.0, value, 1.0) * 32767.0);
        pcm.append(char(sample & 0xff));
        pcm.append(char((sample >> 8) & 0xff));
    }
    file.write(pcm);
    return true;
}

Samples mixInto(Samples into, const Samples &source, int offset, double gain = 1.0)
{
    for (int i = 0; i < source.size() && offset + i < into.size(); ++i)
        into[offset + i] += gain * source[i];
    return into;
}

} // namespace

int soundsMain(const QStringList &arguments)
{
    QString directory = dataHome() + QStringLiteral("/sounds/lerp");
    for (int i = 0; i < arguments.size(); ++i) {
        if (arguments.at(i) == QLatin1String("--out") && i + 1 < arguments.size())
            directory = arguments.at(++i);
        else if (arguments.at(i) == QLatin1String("--help")) {
            out() << "usage: lerp-dev sounds [--out DIR]\n";
            return 0;
        }
    }
    if (!QDir().mkpath(directory)) {
        err() << "lerp-make-sounds: cannot create " << directory << '\n';
        return 1;
    }
    std::mt19937 rng(7);

    // pop: a drop falling into water.
    {
        Samples t = timeAxis(0.26);
        Samples pop = glide(520, 165, t, 26);
        const Samples e1 = envelope(t, 0.007, 0.062, 1.3);
        for (int i = 0; i < pop.size(); ++i)
            pop[i] *= e1[i];
        Samples body = glide(260, 110, t, 18);
        const Samples e2 = envelope(t, 0.010, 0.11, 1.2);
        for (int i = 0; i < body.size(); ++i)
            pop[i] += 0.45 * body[i] * e2[i];
        Samples burst = lowPass(noise(rng, t.size()), 1100);
        const Samples e3 = envelope(t, 0.004, 0.02);
        for (int i = 0; i < pop.size(); ++i)
            pop[i] += 0.05 * burst[i] * e3[i];
        writeWav(directory + QStringLiteral("/pop.wav"),
                 finish(room(lowPass(pop, 1500), 0.14, 0.16, 1500), -9));
    }
    // tink: a fingertip on soft wood.
    {
        const Samples t = timeAxis(0.28);
        Samples tink = bell(t, 620, {1.0, 2.04, 3.1}, {1.0, 0.30, 0.10},
                            {0.055, 0.03, 0.018}, 0.004);
        Samples slide = glide(760, 560, t, 40);
        const Samples e = envelope(t, 0.004, 0.04);
        for (int i = 0; i < tink.size(); ++i)
            tink[i] += 0.3 * slide[i] * e[i];
        writeWav(directory + QStringLiteral("/tink.wav"),
                 finish(room(lowPass(tink, 2200), 0.16, 0.2, 2200), -13));
    }
    // glass: deep, slow notification chime.
    {
        const Samples t = timeAxis(2.0);
        Samples glass = bell(t, 784, {1.0, 2.01, 3.01, 4.21}, {1.0, 0.34, 0.14, 0.05},
                             {0.75, 0.42, 0.22, 0.12}, 0.016);
        const Samples fifth = bell(t, 784 * 1.5, {1.0, 2.0}, {0.5, 0.14}, {0.5, 0.22}, 0.022);
        const Samples octave = bell(t, 392, {1.0, 2.0}, {1.0, 0.2}, {0.9, 0.4}, 0.03);
        for (int i = 0; i < glass.size(); ++i)
            glass[i] += 0.42 * fifth[i] + 0.22 * octave[i];
        writeWav(directory + QStringLiteral("/glass.wav"),
                 finish(room(lowPass(glass, 3400), 0.35, 0.28, 2600), -10));
    }
    // lock: a deep soft thud.
    {
        const Samples t = timeAxis(0.5);
        Samples lock = glide(190, 72, t, 30);
        const Samples e1 = envelope(t, 0.006, 0.13, 1.2);
        const Samples e2 = envelope(t, 0.01, 0.2, 1.1);
        for (int i = 0; i < lock.size(); ++i) {
            lock[i] *= e1[i];
            lock[i] += 0.5 * std::sin(2.0 * kPi * 96 * t[i]) * e2[i];
        }
        Samples burst = lowPass(noise(rng, t.size()), 900);
        const Samples e3 = envelope(t, 0.003, 0.025);
        for (int i = 0; i < lock.size(); ++i)
            lock[i] += 0.08 * burst[i] * e3[i];
        writeWav(directory + QStringLiteral("/lock.wav"),
                 finish(room(lowPass(lock, 900), 0.22, 0.2, 1400), -10));
    }
    // unlock: two warm notes rising.
    {
        const Samples t = timeAxis(1.1);
        const Samples n1 = bell(t, 440, {1.0, 2.0, 3.0}, {1.0, 0.22, 0.06},
                                {0.34, 0.18, 0.1}, 0.012);
        const Samples n2 = bell(t, 659.3, {1.0, 2.0, 3.0}, {0.9, 0.2, 0.05},
                                {0.46, 0.22, 0.1}, 0.014);
        Samples unlock = n1;
        unlock = mixInto(unlock, n2, samplesFor(0.11));
        writeWav(directory + QStringLiteral("/unlock.wav"),
                 finish(room(lowPass(unlock, 2800), 0.3, 0.26, 2600), -12));
    }
    // shutter: two muffled halves.
    {
        auto shutterClick = [&](double seconds, double body) {
            const Samples t = timeAxis(seconds);
            Samples x = lowPass(noise(rng, t.size()), 1800);
            const Samples e = envelope(t, 0.002, 0.03);
            for (int i = 0; i < x.size(); ++i)
                x[i] = x[i] * e[i] + 0.7 * std::sin(2.0 * kPi * body * t[i])
                    * envelope(t, 0.004, 0.045)[i];
            return x;
        };
        Samples shutter(samplesFor(0.5));
        shutter = mixInto(shutter, shutterClick(0.2, 190), 0);
        shutter = mixInto(shutter, shutterClick(0.26, 140), samplesFor(0.12), 0.85);
        writeWav(directory + QStringLiteral("/shutter.wav"),
                 finish(room(lowPass(shutter, 1600), 0.2, 0.2, 1600), -10));
    }
    // charge: a warm power chime.
    {
        const Samples t = timeAxis(1.8);
        Samples charge = bell(t, 261.6, {1.0, 2.0, 3.01, 4.0}, {1.0, 0.45, 0.14, 0.05},
                              {0.8, 0.5, 0.25, 0.12}, 0.02);
        const Samples upper = bell(t, 523.3, {1.0, 2.0}, {0.6, 0.12}, {0.45, 0.2}, 0.03);
        for (int i = 0; i < charge.size(); ++i)
            charge[i] += 0.3 * upper[i];
        writeWav(directory + QStringLiteral("/charge.wav"),
                 finish(room(lowPass(charge, 2600), 0.32, 0.26, 2600), -11));
    }
    // trash: a soft paper crumple.
    {
        const int count = samplesFor(0.9);
        Samples trash(count);
        std::uniform_real_distribution<double> position(0.0, 0.6);
        std::uniform_real_distribution<double> length(0.01, 0.045);
        std::uniform_real_distribution<double> gain(0.3, 1.0);
        for (int i = 0; i < 55; ++i) {
            const int at = int(position(rng) * kSampleRate);
            const int len = int(length(rng) * kSampleRate);
            Samples segment = lowPass(noise(rng, len), 800);
            const double level = gain(rng);
            for (int j = 0; j < len; ++j)
                segment[j] *= 0.5 - 0.5 * std::cos(2.0 * kPi * j / qMax(1, len - 1))
                    * level;
            for (int j = 0; j < len && at + j < count; ++j)
                trash[at + j] += segment[j];
        }
        for (int i = 0; i < count; ++i)
            trash[i] *= i < count / 3 ? 0.5 + 0.5 * i / qMax(1, count / 3)
                                      : 1.0 - 0.9 * (i - count / 3) / qMax(1, count - count / 3);
        writeWav(directory + QStringLiteral("/trash.wav"),
                 finish(room(lowPass(trash, 1000), 0.25, 0.22, 1200), -13));
    }
    // alarm / timer: a soft marimba phrase.
    const auto marimba = [](double frequency, double seconds) {
        const Samples t = timeAxis(seconds);
        return lowPass(bell(t, frequency, {1.0, 3.94, 9.2}, {1.0, 0.18, 0.03},
                            {0.34, 0.09, 0.03}, 0.006), 2600);
    };
    {
        Samples alarm(samplesFor(2.0));
        const QList<QPair<double, double>> phrase = {
            {0.00, 659.3}, {0.12, 784.0}, {0.24, 987.8}, {0.36, 784.0},
            {0.72, 659.3}, {0.84, 784.0}, {0.96, 987.8}, {1.08, 1318.5},
        };
        for (const auto &note : phrase)
            alarm = mixInto(alarm, marimba(note.second, 0.9), samplesFor(note.first));
        writeWav(directory + QStringLiteral("/alarm.wav"),
                 finish(room(alarm, 0.3, 0.24, 2600), -9));
    }
    {
        Samples timer(samplesFor(1.6));
        const QList<QPair<double, double>> notes = {
            {0.0, 784.0}, {0.16, 987.8}, {0.32, 1174.7},
        };
        for (const auto &note : notes)
            timer = mixInto(timer, marimba(note.second, 1.1), samplesFor(note.first));
        writeWav(directory + QStringLiteral("/timer.wav"),
                 finish(room(timer, 0.3, 0.24, 2600), -9));
    }

    QStringList files = QDir(directory).entryList({QStringLiteral("*.wav")}, QDir::Files, QDir::Name);
    out() << "wrote " << files.join(QStringLiteral(", ")) << " to " << directory << '\n';
    return 0;
}
