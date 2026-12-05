// Hardware-free persistence test for Settings (Rex finding #7: presets must
// survive restart). Writes a config, reads it back, asserts equality. Build/run
// with QtCore only — no SDK, no camera, no GUI. Run via `ctest --test-dir qt/build`.
#include "../src/Settings.h"

#include <QCoreApplication>
#include <QFile>
#include <cstdio>
#include <cstdlib>

static int failures = 0;
#define CHECK(cond) do { if (!(cond)) { std::fprintf(stderr, "FAIL: %s (line %d)\n", #cond, __LINE__); ++failures; } } while (0)

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);

    // The default location the docs and comments state (Settings.h, README,
    // INSTALL): $XDG_CONFIG_HOME when absolute, else ~/.config, then
    // obsbot4linux/obsbot4linux.json. Only the path is computed; nothing is
    // written.
    {
        const bool homeSet = qEnvironmentVariableIsSet("HOME");
        const QByteArray home = qgetenv("HOME");
        const bool xdgSet = qEnvironmentVariableIsSet("XDG_CONFIG_HOME");
        const QByteArray xdg = qgetenv("XDG_CONFIG_HOME");
        qunsetenv("OBSBOT4LINUX_CONFIG");
        qputenv("XDG_CONFIG_HOME", "/tmp/obsbot-xdg-probe");
        CHECK(Settings::configPath() == QStringLiteral("/tmp/obsbot-xdg-probe/obsbot4linux/obsbot4linux.json"));
        qputenv("HOME", "/tmp/obsbot-home-probe");
        qputenv("XDG_CONFIG_HOME", "relative/dir");
        CHECK(Settings::configPath() == QStringLiteral("/tmp/obsbot-home-probe/.config/obsbot4linux/obsbot4linux.json"));
        qunsetenv("XDG_CONFIG_HOME");
        CHECK(Settings::configPath() == QStringLiteral("/tmp/obsbot-home-probe/.config/obsbot4linux/obsbot4linux.json"));
        if (homeSet) qputenv("HOME", home); else qunsetenv("HOME");
        if (xdgSet) qputenv("XDG_CONFIG_HOME", xdg);
    }

    // Route the config to a throwaway path via the documented env override.
    // (Rebrand fallout: this was still the old OBSBOT_TINY3_CONFIG name, so the
    // override silently stopped applying and the test read AND WROTE the user's
    // real ~/.config/obsbot4linux/obsbot4linux.json — env-dependent failures
    // plus config clobbering. Keep this in sync with Settings.cpp.)
    const QByteArray tmp = "/tmp/obsbot_settings_test.json";
    qputenv("OBSBOT4LINUX_CONFIG", tmp);
    // Never touch a real settings file: stop before any remove/load/save
    // unless the override really points at the throwaway file.
    if (Settings::configPath() != QString::fromLocal8Bit(tmp)) {
        std::fprintf(stderr, "FAIL: OBSBOT4LINUX_CONFIG is not honoured (configPath() = %s); "
                             "stopping before touching any settings file\n",
                     qPrintable(Settings::configPath()));
        return 1;
    }
    std::remove(tmp.constData());

    // Defaults when the file is absent.
    AppSettings def = Settings::load();
    CHECK(def.moveStepDeg == 5);
    CHECK(def.fovIndex == 0);
    CHECK(def.presets[0].set == false);

    // Mutate + persist (mirrors what the controller does on user actions).
    AppSettings s;
    s.moveStepDeg = 10;
    s.speedMode = 1;
    s.fovIndex = 2;
    s.startupPreset = 2;
    s.aiReturnPreset = 3;
    s.previewResIndex = 3;
    s.autoSleepIdx = 3;
    s.micSleepIdx = 2;
    s.presets[1].set = true;
    s.presets[1].name = "Speaker";
    s.presets[1].pan = -33.5;
    s.presets[1].tilt = 12.0;
    s.presets[1].zoom = 1.30;
    s.presets[1].fov = 1;
    s.presets[1].aiTrack = true;
    s.presets[1].framing = 2;
    CHECK(Settings::save(s));
    // Guard: the save MUST have landed at the override path. If this fails the
    // env override is broken and the test would be touching the user's real
    // config — fail loudly instead of clobbering silently.
    CHECK(QFile::exists(QString::fromUtf8(tmp)));

    // Reload (simulates an app restart) and compare.
    AppSettings r = Settings::load();
    CHECK(r.moveStepDeg == 10);
    CHECK(r.speedMode == 1);
    CHECK(r.fovIndex == 2);
    CHECK(r.startupPreset == 2);
    CHECK(r.aiReturnPreset == 3);
    CHECK(r.previewResIndex == 3);
    CHECK(r.autoSleepIdx == 3);
    CHECK(r.micSleepIdx == 2);
    CHECK(r.presets[1].set == true);
    CHECK(r.presets[1].name == QString("Speaker"));
    CHECK(r.presets[1].pan == -33.5);
    CHECK(r.presets[1].tilt == 12.0);
    CHECK(r.presets[1].zoom == 1.30);
    CHECK(r.presets[1].fov == 1);
    CHECK(r.presets[1].aiTrack == true);
    CHECK(r.presets[1].framing == 2);
    CHECK(r.presets[0].set == false);
    CHECK(r.presets[2].set == false);

    std::remove(tmp.constData());
    if (failures == 0) { std::printf("ALL SETTINGS PERSISTENCE TESTS PASS\n"); return 0; }
    std::fprintf(stderr, "%d settings test(s) FAILED\n", failures);
    return 1;
}
