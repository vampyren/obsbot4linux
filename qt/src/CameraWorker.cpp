#include "CameraWorker.h"

#include <QMetaObject>
#include <QTimer>

#include <cmath>
#include <string>

#include <dev/devs.hpp>

namespace {

// Gimbal safety clamps (degrees) — identical bounds to the validated GTK PoC.
constexpr float kPitchMin = -90.0f, kPitchMax = 90.0f;
constexpr float kYawMin = -120.0f, kYawMax = 120.0f;
// Stale-AI-status grace after a confirmed AI-off (device pushes lag 2–3 s).
constexpr qint64 kAiOffGraceMs = 4000;
// Gesture-friendly status cadence: one status refresh per this interval while
// gesture control is on. The camera's gesture recognizer is suppressed by the
// SDK's ~2–3 s status polling (hardware-confirmed via the quiet-test), so the
// refresh becomes a short enable→one push→disable duty cycle, leaving the USB
// control channel quiet ~90+% of the time.
constexpr int kStatusDutyMs = 15000;

float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }

// RunState enum mirrored by CameraController: 0=Unknown, 1=Awake, 2=Asleep.
int runStateFromDev(int devStatus) {
    switch (devStatus) {
    case Device::DevStatusRun:   return 1;   // Awake
    case Device::DevStatusSleep: return 2;   // Asleep
    default:                     return 0;   // Unknown / Privacy
    }
}

const char *productName(ObsbotProductType t) {
    switch (t) {
    case ObsbotProdTiny:      return "Tiny";
    case ObsbotProdTiny4k:    return "Tiny4K";
    case ObsbotProdTiny2:     return "Tiny2";
    case ObsbotProdTiny2Lite: return "Tiny2Lite";
    case ObsbotProdTinySE:    return "TinySE";
    case ObsbotProdTiny3:     return "Tiny3";
    case ObsbotProdTiny3Lite: return "Tiny3Lite";
    case ObsbotProdMeet:      return "Meet";
    case ObsbotProdMeet4k:    return "Meet4K";
    case ObsbotProdTailAir:   return "TailAir";
    default:                  return "Unknown";
    }
}

const char *devModeName(Device::DevMode m) {
    switch (m) {
    case Device::DevModeUvc: return "UVC";
    case Device::DevModeNet: return "Net";
    case Device::DevModeMtp: return "MTP";
    case Device::DevModeBle: return "BLE";
    default:                 return "Unknown";
    }
}

} // namespace

CameraWorker::CameraWorker(QObject *parent) : QObject(parent) {}

CameraWorker::~CameraWorker() = default;

void CameraWorker::init() {
    m_pollTimer = new QTimer(this);
    m_pollTimer->setInterval(200);
    connect(m_pollTimer, &QTimer::timeout, this, &CameraWorker::pollTick);

    // Deadman stop: if no fresh velocity command arrives within this window
    // (e.g. the UI thread stalls, or the drag handler fails to deliver a stop),
    // halt the gimbal automatically. Restarted on every cmdGimbalVelocity call.
    m_velocityWatchdog = new QTimer(this);
    m_velocityWatchdog->setSingleShot(true);
    m_velocityWatchdog->setInterval(400);
    connect(m_velocityWatchdog, &QTimer::timeout, this, [this]() {
        if (m_velocityActive) {
            emit logLine("warn", QStringLiteral("ptz velocity: deadman timeout — auto-stopped"));
            cmdGimbalStop();
        }
    });

    // Gesture-friendly duty cycle: periodically open a one-push status window
    // (see setGestureFriendly / onSdkStatus for the close).
    m_statusDutyTimer = new QTimer(this);
    m_statusDutyTimer->setInterval(kStatusDutyMs);
    connect(m_statusDutyTimer, &QTimer::timeout, this, [this]() {
        if (m_shuttingDown || !m_dev || m_quiet) return;
        m_awaitingDutyPush = true;
        m_dev->enableDevStatusCallback(true);
    });
}

// ---------------------------------------------------------------------------
// Discovery (non-blocking poll on the worker's own event loop)
// ---------------------------------------------------------------------------
void CameraWorker::startDiscovery(int waitMs) {
    if (m_shuttingDown) return;
    m_pollTimeoutMs = waitMs > 0 ? waitMs : 6000;
    m_pollElapsedMs = 0;

    Devices &devs = Devices::get();
    devs.setEnableMdnsScan(false);   // USB only for this app

    // One-time device plug/unplug callback (hot-unplug handling, CODE_REVIEW #6).
    if (!m_devChangedRegistered) {
        devs.setDevChangedCallback(
            [this](std::string sn, bool plugged, void *) {
                const QString qsn = QString::fromStdString(sn);
                QMetaObject::invokeMethod(
                    this, [this, qsn, plugged]() { onDevChanged(qsn, plugged); },
                    Qt::QueuedConnection);
            },
            this);
        m_devChangedRegistered = true;
    }

    emit logLine("net", QStringLiteral("discovery: started (USB, timeout %1 ms)").arg(m_pollTimeoutMs));
    m_pollTimer->start();
}

void CameraWorker::rescan(int waitMs) {
    if (m_shuttingDown) return;
    emit logLine("net", QStringLiteral("rescan requested"));
    startDiscovery(waitMs);
}

void CameraWorker::pollTick() {
    if (m_shuttingDown) { m_pollTimer->stop(); return; }

    std::shared_ptr<Device> found;
    for (const auto &d : Devices::get().getDevList()) {
        if (d && !d->devSn().empty()) { found = d; break; }
    }
    if (found) {
        m_pollTimer->stop();
        bindDevice(found);
        return;
    }

    m_pollElapsedMs += m_pollTimer->interval();
    if (m_pollElapsedMs % 1000 == 0) {
        emit logLine("net", QStringLiteral("discovery: polling for device … (%1/%2 ms)")
                                .arg(m_pollElapsedMs).arg(m_pollTimeoutMs));
    }
    if (m_pollElapsedMs >= m_pollTimeoutMs) {
        m_pollTimer->stop();
        emit logLine("warn", QStringLiteral("discovery: timeout after %1 ms — no device").arg(m_pollTimeoutMs));
        emit connectionResolved(false, {}, {}, {}, {}, -1);
    }
}

void CameraWorker::bindDevice(const std::shared_ptr<Device> &d) {
    m_dev = d;
    m_sn = QString::fromStdString(d->devSn());

    const QString product = productName(d->productType());
    const QString fw = QString::fromStdString(d->devVersion());
    const QString mode = devModeName(d->devMode());
    const int enumId = static_cast<int>(d->productType());

    // Subscribe to the periodic status push (~2–3 s) for run/AI/zoom state.
    d->setDevStatusCallbackFunc(&CameraWorker::sdkStatusTrampoline, this);
    d->enableDevStatusCallback(true);

    emit logLine("ok", QStringLiteral("connected: %1  (SN %2, fw %3, %4)")
                           .arg(product, m_sn, fw, mode));
    emit connectionResolved(true, product, m_sn, fw, mode, enumId);

    // Read real zoom + current image params once now (blocking getters, safe here).
    refreshZoom();
    cmdReadImageParams();
    readHardwarePresets();
}

// ---------------------------------------------------------------------------
// Status push: SDK thread -> hop to worker thread -> emit to GUI thread
// ---------------------------------------------------------------------------
void CameraWorker::sdkStatusTrampoline(void *param, const void *data) {
    if (!param || !data) return;
    auto *self = static_cast<CameraWorker *>(param);
    const auto *st = static_cast<const Device::CameraStatus *>(data);
    const int run = st->tiny.dev_status;
    const int ai = st->tiny.ai_mode;
    const int face = st->tiny.face_auto_focus;   // face autofocus 0/1
    const int hdr = st->tiny.hdr;                // hdr 0/1
    const int hdrSup = st->tiny.hdr_support;     // hdr supported in current mode 0/1
    const int fps = st->tiny.fps;                // current video stream fps
    const int sleepMicro = st->tiny.sleep_micro; // mic during sleep 0/1 (readback for cmdSetMicSleep)
    const int autoSleep = st->tiny.auto_sleep_time; // seconds, 0=never (readback for cmdSetAutoSleep)
    // Do NOT touch SDK/Qt state here — just marshal onto the worker thread.
    QMetaObject::invokeMethod(
        self, [self, run, ai, face, hdr, hdrSup, fps, sleepMicro, autoSleep]() { self->onSdkStatus(run, ai, face, hdr, hdrSup, fps, sleepMicro, autoSleep); },
        Qt::QueuedConnection);
}

void CameraWorker::onSdkStatus(int runStatus, int aiMode, int faceFocus, int hdr, int hdrSupport, int fps, int sleepMicro, int autoSleepSec) {
    if (m_shuttingDown || !m_dev) return;
    // Gesture-friendly cadence: this push is the duty cycle's one shot — close
    // the window again so the control channel goes quiet for the recognizer.
    if (m_gestureFriendly) {
        m_dev->enableDevStatusCallback(false);
        m_awaitingDutyPush = false;
    }
    if (m_quiet) return;   // gesture diagnostic: no reads, no signals, no traffic
    // aiMode>0 means some AI mode is engaged (includes AiWorkModeSwitching=6).
    // Treating "switching" as tracking is the safe choice for the gimbal guard.
    //
    // Stale-push suppression, ONE push, both directions. The device's status
    // lags a confirmed AI command by up to a push cycle (2–3 s):
    //  * after AI-OFF, a stale push still reports the old AI mode — taking it
    //    at face value re-arms the AI-owns-gimbal guard and blocks the moves
    //    users expect right after turning AI off (incl. the auto return-preset);
    //  * after AI-ON, a stale push still reports None — taking it at face value
    //    flickered the chip off and fired a bogus "device disengaged" hint.
    // Each grace window swallows exactly ONE contradicting push and then closes
    // (review finding: a blanket 4 s rewrite also swallowed a GENUINE palm
    // re-engage within the window, releasing the gimbal guard while the device
    // was really tracking — one-shot bounds that to a single push).
    if (aiMode > Device::AiWorkModeNone
        && m_aiOffGrace.isValid() && m_aiOffGrace.elapsed() < kAiOffGraceMs) {
        aiMode = Device::AiWorkModeNone;   // stale on-push right after our off
        m_aiOffGrace.invalidate();
    } else if (aiMode <= Device::AiWorkModeNone
               && m_aiOnGrace.isValid() && m_aiOnGrace.elapsed() < kAiOffGraceMs) {
        aiMode = m_lastAiOnMode;           // stale off-push right after our on
        m_aiOnGrace.invalidate();
    } else if (aiMode <= Device::AiWorkModeNone) {
        m_aiOffGrace.invalidate();         // device caught up; graces settled
    } else {
        m_aiOnGrace.invalidate();
    }
    m_aiTracking = (aiMode > Device::AiWorkModeNone);

    // Refresh real zoom from the getter (1.0–2.0). Runs on the worker thread,
    // serialized with commands — never on the SDK callback thread.
    float z = 0.0f;
    const bool zok = (m_dev->cameraGetZoomAbsoluteR(z) == RM_RET_OK);
    emit statusUpdate(runStateFromDev(runStatus), aiMode, z, zok);
    emit auxStatus(faceFocus != 0, hdr != 0, hdrSupport != 0, fps, sleepMicro, autoSleepSec);
}

void CameraWorker::onDevChanged(const QString &sn, bool plugged) {
    if (m_shuttingDown) return;
    if (!plugged) {
        // Unplug. If it's our device (or we can no longer see any), drop it.
        if (m_dev && (sn == m_sn || sn.isEmpty())) {
            emit logLine("warn", QStringLiteral("device unplugged (SN %1)").arg(m_sn));
            if (m_dev) m_dev->enableDevStatusCallback(false);
            m_dev.reset();
            m_aiTracking = false;
            emit deviceLost(QStringLiteral("USB unplug"));
        }
    } else if (!m_dev) {
        emit logLine("net", QStringLiteral("device plugged in (SN %1) — reconnecting").arg(sn));
        startDiscovery(m_pollTimeoutMs);
    }
}

// ---------------------------------------------------------------------------
// Command helpers
// ---------------------------------------------------------------------------
bool CameraWorker::requireDevice(const QString &action) {
    if (m_dev) return true;
    emit commandResult(action, false, -1, QStringLiteral("no device connected"));
    emit logLine("warn", action + QStringLiteral(": no device connected"));
    return false;
}

bool CameraWorker::aiOwnsGimbal(const QString &action) {
    if (!m_aiTracking) return false;
    // When manual gimbal movement or preset recall is requested while AI tracking
    // is active, automatically disengage AI tracking first per SDK requirements.
    const bool disengaged = ensureAiDisengagedForManualMove(action);
    if (!disengaged) {
        const QString msg = QStringLiteral("blocked: AI tracking owns the gimbal and could not be disengaged");
        emit commandResult(action, false, -1, msg);
        emit logLine("warn", action + QStringLiteral(": ") + msg);
        return true;
    }
    return false;
}

bool CameraWorker::ensureAiDisengagedForManualMove(const QString &action) {
    if (!m_aiTracking) return true;
    emit logLine("cmd", QStringLiteral("%1: disengaging AI tracking for manual gimbal move").arg(action));
    const ObsbotProductType pType = m_dev ? m_dev->productType() : ObsbotProdTiny;
    int rc = RM_RET_OK;
    if (pType == ObsbotProdTiny3 || pType == ObsbotProdTiny3Lite) {
        m_dev->aiSetEnabledR(false);
        m_dev->aiSetTargetSelectR(false);
        m_dev->aiSetAiAutoZoomR(false);
        m_dev->aiSetTargetZoomTypeR(Device::DevTargetZoomTypeNormal);
        rc = m_dev->aiSetWorkModeR(Device::AiMainModeTypeNormal, Device::AiTrackSubModeTypeHumanNormal);
    } else {
        rc = m_dev->cameraSetAiModeU(Device::AiWorkModeNone, 0);
        m_dev->aiSetEnabledR(false);
        m_dev->aiSetTargetSelectR(false);
    }
    const bool ok = (rc == RM_RET_OK);
    if (ok) {
        m_aiTracking = false;
        m_aiOffGrace.start();
        m_aiOnGrace.invalidate();
        emit statusUpdate(1, 0, 0.0, false);
        emit commandResult(QStringLiteral("ai mode"), true, rc, QStringLiteral("disengaged for manual gimbal move"));
        emit logLine("ok", QStringLiteral("AI tracking disengaged for manual gimbal move"));
    } else {
        emit logLine("warn", QStringLiteral("failed to disengage AI tracking rc=%1").arg(rc));
    }
    return ok;
}

void CameraWorker::readHardwarePresets() {
    if (!m_dev) return;
    Device::DevDataArray ids{};
    if (m_dev->aiGetGimbalPresetListR(&ids) != RM_RET_OK) return;

    QList<HwPresetInfo> list;
    for (int i = 0; i < ids.len; ++i) {
        const int id = ids.data_int32[i];
        if (id >= 0 && id < 3) {
            Device::PresetPosInfo info{};
            if (m_dev->aiGetGimbalPresetInfoWithIdR(&info, id) == RM_RET_OK) {
                HwPresetInfo p;
                p.index = id;
                p.set = true;
                p.pitch = info.pitch;
                p.yaw = info.yaw;
                p.zoom = info.zoom;
                p.name = QString::fromUtf8(info.name, info.name_len);

                Device::PresetsAction act{};
                if (m_dev->aiGetPresetsActionR(act, id) == RM_RET_OK) {
                    p.aiTrack = (act.ai_track_type == 11 || (act.ai_track_type >= 0 && act.auto_frame > 0));
                    p.framing = (act.auto_frame >= 1 && act.auto_frame <= 3) ? (act.auto_frame - 1) : 0;
                }
                list.append(p);
            }
        }
    }
    if (!list.isEmpty()) {
        emit hardwarePresetsRead(list);
    }
}

void CameraWorker::refreshZoom() {
    if (!m_dev) return;
    float z = 0.0f;
    const bool ok = (m_dev->cameraGetZoomAbsoluteR(z) == RM_RET_OK);
    emit zoomUpdate(z, ok);
}

// ---------------------------------------------------------------------------
// Commands
// ---------------------------------------------------------------------------
void CameraWorker::cmdWake() {
    const QString a = QStringLiteral("wake");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ wake"));
    const int rc = m_dev->cameraSetDevRunStatusR(Device::DevStatusRun);
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, ok ? QStringLiteral("awake") : QStringLiteral("failed"));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("wake  rc=%1").arg(rc));
    statusPulse();   // wake edge must reach the UI now, not at the next duty tick
}

void CameraWorker::cmdSleep() {
    const QString a = QStringLiteral("sleep");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ sleep"));
    const int rc = m_dev->cameraSetDevRunStatusR(Device::DevStatusSleep);
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, ok ? QStringLiteral("asleep") : QStringLiteral("failed"));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("sleep  rc=%1").arg(rc));
    statusPulse();
}

void CameraWorker::cmdCenter() {
    const QString a = QStringLiteral("center");
    if (!requireDevice(a)) return;
    if (aiOwnsGimbal(a)) return;                 // CODE_REVIEW #4
    emit logLine("cmd", QStringLiteral("→ center"));
    const int rc = m_dev->gimbalRstPosR();       // bounded reset to home
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, ok ? QStringLiteral("centered") : QStringLiteral("failed"));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("center  rc=%1").arg(rc));
    statusPulse();   // refresh guard/UI state promptly in low-traffic mode
}

void CameraWorker::cmdNudge(int dir, double stepDeg, double speed) {
    const char *names[] = {"ptz up", "ptz down", "ptz left", "ptz right"};
    const QString a = QString::fromLatin1(dir >= 0 && dir < 4 ? names[dir] : "ptz");
    if (!requireDevice(a)) return;
    if (aiOwnsGimbal(a)) return;                 // CODE_REVIEW #4

    // Direction → axis sign. INVERTED vs the GTK PoC per Rex's hardware test
    // (Rex finding #1): up = -pitch, down = +pitch, left = -yaw, right = +yaw.
    float pitchSign = 0.0f, yawSign = 0.0f;
    switch (dir) {
    case 0: pitchSign = -1.0f; break;  // up
    case 1: pitchSign = +1.0f; break;  // down
    case 2: yawSign = -1.0f; break;    // left
    case 3: yawSign = +1.0f; break;    // right
    }

    const float step = static_cast<float>(stepDeg);
    const float spd = static_cast<float>(speed);
    emit logLine("cmd", QStringLiteral("→ %1 (%2°, spd %3)").arg(a).arg(step, 0, 'f', 0).arg(spd, 0, 'f', 0));

    float xyz[3] = {0, 0, 0};   // roll, pitch, pan(yaw)
    const int rc = m_dev->gimbalGetAttitudeInfoR(xyz);
    if (rc != RM_RET_OK) {
        emit commandResult(a, false, rc, QStringLiteral("read attitude failed"));
        emit logLine("warn", a + QStringLiteral(": read attitude failed rc=%1").arg(rc));
        return;
    }
    const float pitch = xyz[1], yaw = xyz[2];
    const float np = clampf(pitch + pitchSign * step, kPitchMin, kPitchMax);
    const float ny = clampf(yaw + yawSign * step, kYawMin, kYawMax);
    const int rc2 = m_dev->gimbalSetSpeedPositionR(0.0f, np, ny, 0.0f, spd, spd);
    const bool ok = (rc2 == RM_RET_OK);
    emit commandResult(a, ok, rc2,
                       QStringLiteral("pitch %1→%2, yaw %3→%4")
                           .arg(pitch, 0, 'f', 1).arg(np, 0, 'f', 1)
                           .arg(yaw, 0, 'f', 1).arg(ny, 0, 'f', 1));
    emit logLine(ok ? "ok" : "warn",
                 QStringLiteral("%1: pitch %2→%3, yaw %4→%5  rc=%6")
                     .arg(a).arg(pitch, 0, 'f', 1).arg(np, 0, 'f', 1)
                     .arg(yaw, 0, 'f', 1).arg(ny, 0, 'f', 1).arg(rc2));
    statusPulse();
}

void CameraWorker::cmdZoom(double delta, bool absolute, double absVal, const QString &action) {
    if (!requireDevice(action)) return;
    emit logLine("cmd", QStringLiteral("→ %1").arg(action));

    float cur = 1.0f;
    const bool haveCur = (m_dev->cameraGetZoomAbsoluteR(cur) == RM_RET_OK);

    float target;
    if (absolute) {
        // CODE_REVIEW #10: the 1x reset must set 1.0 even if the getter fails —
        // the target is a constant and does not depend on the current reading.
        target = static_cast<float>(absVal);
    } else {
        if (!haveCur) {
            emit commandResult(action, false, -1, QStringLiteral("read zoom failed"));
            emit logLine("warn", action + QStringLiteral(": read zoom failed"));
            return;
        }
        target = cur + static_cast<float>(delta);
    }
    target = clampf(target, 1.0f, 2.0f);

    const int rc = m_dev->cameraSetZoomAbsoluteR(target);
    const bool ok = (rc == RM_RET_OK);

    // Re-read the ACTUAL zoom after the command so the UI never sticks (Rex #6).
    refreshZoom();

    emit commandResult(action, ok, rc,
                       QStringLiteral("%1x → %2x")
                           .arg(haveCur ? cur : target, 0, 'f', 2).arg(target, 0, 'f', 2));
    emit logLine(ok ? "ok" : "warn",
                 QStringLiteral("%1: → %2x  rc=%3").arg(action).arg(target, 0, 'f', 2).arg(rc));
}

void CameraWorker::cmdSetFov(int fovType, const QString &label) {
    const QString a = QStringLiteral("fov");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ fov %1").arg(label));
    const int rc = m_dev->cameraSetFovU(static_cast<Device::FovType>(fovType));
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, label);
    emit logLine(ok ? "ok" : "warn", QStringLiteral("fov %1  rc=%2").arg(label).arg(rc));
    statusPulse();
}

void CameraWorker::cmdSetAi(int mode, int subMode, const QString &action) {
    if (!requireDevice(action)) return;
    emit logLine("cmd", QStringLiteral("→ %1").arg(action));
    int rc = RM_RET_OK;
    const ObsbotProductType pType = m_dev->productType();
    if (pType == ObsbotProdTiny3 || pType == ObsbotProdTiny3Lite) {
        if (mode == Device::AiWorkModeNone) {
            m_dev->aiSetEnabledR(false);
            m_dev->aiSetTargetSelectR(false);
            m_dev->aiSetAiAutoZoomR(false);
            m_dev->aiSetTargetZoomTypeR(Device::DevTargetZoomTypeNormal);
            rc = m_dev->aiSetWorkModeR(Device::AiMainModeTypeNormal, Device::AiTrackSubModeTypeHumanNormal);
        } else {
            m_dev->aiSetEnabledR(true);
            Device::AiTrackSubModeType s = Device::AiTrackSubModeTypeHumanNormal;
            Device::DevTargetZoomType zType = Device::DevTargetZoomTypeFullBody;
            if (subMode == 0) {
                s = Device::AiTrackSubModeTypeHumanNormal;
                zType = Device::DevTargetZoomTypeFullBody;
            } else if (subMode == 1) {
                s = Device::AiTrackSubModeTypeHumanHalfBody;
                zType = Device::DevTargetZoomTypeHalfBody;
            } else if (subMode == 2) {
                s = Device::AiTrackSubModeTypeHumanCloseUp;
                zType = Device::DevTargetZoomTypeCloseUp;
            }
            rc = m_dev->aiSetWorkModeR(Device::AiMainModeTypeTrack, s);
            m_dev->aiSetAiAutoZoomR(true);
            const int rc_zoom = m_dev->aiSetTargetZoomTypeR(zType);
            if (rc == RM_RET_OK || rc_zoom == RM_RET_OK) {
                rc = RM_RET_OK;
            }
        }
    } else {
        rc = m_dev->cameraSetAiModeU(static_cast<Device::AiWorkModeType>(mode), subMode);
        if (mode == Device::AiWorkModeNone) {
            m_dev->aiSetEnabledR(false);
            m_dev->aiSetTargetSelectR(false);
        } else {
            m_dev->aiSetEnabledR(true);
        }
    }
    const bool ok = (rc == RM_RET_OK);
    if (ok) {
        m_aiTracking = (mode != Device::AiWorkModeNone);   // optimistic; status push confirms
        // Open the matching one-shot stale-push grace window (see onSdkStatus).
        if (mode == Device::AiWorkModeNone) {
            m_aiOffGrace.start();
            m_aiOnGrace.invalidate();
        } else {
            m_aiOnGrace.start();
            m_lastAiOnMode = mode;
            m_aiOffGrace.invalidate();
        }
    }
    emit commandResult(action, ok, rc, ok ? QStringLiteral("applied") : QStringLiteral("rejected"));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("%1  rc=%2").arg(action).arg(rc));
    statusPulse();   // AI mode change should reach the UI promptly in low-traffic mode
}

void CameraWorker::cmdSetFace(bool on) {
    const QString a = QStringLiteral("face focus");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ face focus %1").arg(on ? "on" : "off"));
    const int rc = m_dev->cameraSetFaceFocusR(on);
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, on ? QStringLiteral("on") : QStringLiteral("off"));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("face focus %1  rc=%2").arg(on ? "on" : "off").arg(rc));
}

void CameraWorker::cmdSetGesture(bool on, bool lowTraffic) {
    const QString a = QStringLiteral("gesture");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ gesture %1").arg(on ? "on" : "off"));
    // The Tiny 3 answers the "tail2 and later" DevGestureParaType API (master
    // switch + target-select), so both are set here. BUT the legacy
    // aiSetGestureCtrlIndividualR is ALSO driven unconditionally: it was the
    // ONLY call sent in v0.1.0–v0.2.5 — the era when gesture actually worked
    // on this device (flaky but real) — and v0.2.6 demoted it to a fallback
    // that never fired (the para calls return OK). If the recognizer reads
    // the legacy config store, that starved it. The device may keep TWO
    // stores — write both, read both back, every time.
    int rc = m_dev->aiSetGestureParaR(Device::DevGestureParaTypeGesture, on);
    const int rcSel = m_dev->aiSetGestureParaR(Device::DevGestureParaTypeTargetSelection, on);
    const int rcLegacy = m_dev->aiSetGestureCtrlIndividualR(0, on);
    // Also drive the legacy ZOOM (1) and DYNAMIC-ZOOM (2) switches: the round-7
    // readbacks showed the legacy store at dynamic_zoom=0 while the para store
    // said on — because this app had only ever written legacy type 0. The
    // quiet-test proved the autonomous path follows the LEGACY store, so the
    // L-form zoom gesture needs these two flipped here as well.
    m_dev->aiSetGestureCtrlIndividualR(1, on);
    m_dev->aiSetGestureCtrlIndividualR(2, on);
    // Honest readback of the WHOLE gesture parameter table — rc=0 alone proved
    // meaningless for gesture on this device, and the flaky history (works in
    // some sessions, not others, same code) means we need to SEE the full
    // device-side state every time, not just the two switches we set.
    static const char *kParaNames[] = {"function", "target-select", "zoom",
                                       "dynamic-zoom", "record", "snapshot",
                                       "rolling", "mirror"};
    bool paraFn = false, paraTarget = false;
    bool paraFnOk = false, paraTargetOk = false;
    QStringList parts;
    for (int t = Device::DevGestureParaTypeGesture; t <= Device::DevGestureParaTypeMirror; ++t) {
        bool v = false;
        if (m_dev->aiGetGestureParaR(static_cast<Device::DevGestureParaType>(t), v) == RM_RET_OK) {
            parts << QStringLiteral("%1=%2").arg(kParaNames[t], v ? "on" : "off");
            if (t == Device::DevGestureParaTypeGesture) { paraFn = v; paraFnOk = true; }
            if (t == Device::DevGestureParaTypeTargetSelection) { paraTarget = v; paraTargetOk = true; }
        }
    }
    float zf = 0.0f;
    if (m_dev->aiGetGestureParaR(Device::DevGestureParaTypeZoomFactor, zf) == RM_RET_OK)
        parts << QStringLiteral("zoom-factor=%1").arg(double(zf));
    if (!parts.isEmpty())
        emit logLine("sys", QStringLiteral("gesture readback: %1").arg(parts.join(QStringLiteral(", "))));
    // Legacy store readback (AiStatus) — if this ever disagrees with the para
    // table above, the two-store theory is confirmed and we know which store
    // the recognizer actually honors.
    Device::AiStatus ai{};
    const bool legacyReadable = (m_dev->aiGetAiStatusR(&ai) == RM_RET_OK);
    if (legacyReadable)
        emit logLine("sys", QStringLiteral("gesture legacy store: target=%1, zoom=%2, dynamic-zoom=%3, mirror=%4, zoom-factor=%5")
                                .arg(ai.gesture_target ? "on" : "off",
                                     ai.gesture_zoom ? "on" : "off",
                                     ai.gesture_dynamic_zoom ? "on" : "off",
                                     ai.gesture_mirror ? "on" : "off")
                                .arg(double(ai.gesture_zoom_factor)));
    else
        emit logLine("sys", QStringLiteral("gesture legacy store: not readable on this device"));
    // Success = the DEVICE says the state matches the intent (review finding:
    // OR-ing the three write rcs confirmed the chip ON even when the master
    // switch write failed). Readback is the ground truth; the raw rcs are the
    // fallback only when nothing is readable.
    const bool paraMatch = paraFnOk && paraTargetOk && (paraFn == on) && (paraTarget == on);
    const bool legacyMatch = legacyReadable && (ai.gesture_target == on);
    const bool ok = (paraFnOk || paraTargetOk || legacyReadable)
                        ? (paraMatch || legacyMatch)
                        : (rc == RM_RET_OK || rcSel == RM_RET_OK || rcLegacy == RM_RET_OK);
    emit commandResult(a, ok, rc, on ? QStringLiteral("on") : QStringLiteral("off"));
    emit logLine(ok ? "ok" : "warn",
                 QStringLiteral("gesture %1  rc=%2/%3 (para fn/target), rc=%4 (legacy)%5")
                     .arg(on ? "on" : "off").arg(rc).arg(rcSel).arg(rcLegacy)
                     .arg(ok ? QString() : QStringLiteral(" — device state does NOT match")));
    // Recognizer-suppression mitigation (hardware-confirmed by the quiet-test):
    // OPT-IN low-traffic status cadence while gesture is on. Gated on the user
    // setting so default behavior stays unchanged (Rex: keep it toggleable to
    // A/B test across firmware updates). Gesture off always restores normal.
    if (ok)
        setGestureFriendly(on && lowTraffic);
}

void CameraWorker::cmdSetHdr(bool on) {
    const QString a = QStringLiteral("hdr");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ hdr %1").arg(on ? "on" : "off"));
    // DevWdrMode: None(0)=off, Dol2TO1(1)=HDR on.
    const int rc = m_dev->cameraSetWdrR(on ? 1 : 0);
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, on ? QStringLiteral("on") : QStringLiteral("off"));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("hdr %1  rc=%2").arg(on ? "on" : "off").arg(rc));
}

void CameraWorker::cmdSetAutoSleep(int seconds, const QString &label) {
    const QString a = QStringLiteral("auto sleep");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ auto sleep: %1").arg(label));
    // <=0 disables automatic sleep entirely (SDK: "negative value or 0").
    const int rc = m_dev->cameraSetSuspendTimeU(seconds);
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, label);
    emit logLine(ok ? "ok" : "warn", QStringLiteral("auto sleep %1  rc=%2%3")
                                         .arg(label).arg(rc)
                                         .arg(ok ? QString()
                                                 : QStringLiteral(" — device may not support this (SDK docs omit the Tiny 3)")));
    statusPulse();   // fetch the auto_sleep_time readback promptly in low-traffic mode
}

void CameraWorker::cmdSetMicSleep(bool on) {
    const QString a = QStringLiteral("mic in sleep");
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ mic during sleep: %1").arg(on ? "on" : "muted"));
    const int rc = m_dev->cameraSetMicrophoneDuringSleepU(on ? 1 : 0);
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc, on ? QStringLiteral("on") : QStringLiteral("muted"));
    // The status push's sleep_micro field is the honest readback — watch the
    // "device reports" line on the Presets page / next status refresh.
    emit logLine(ok ? "ok" : "warn", QStringLiteral("mic during sleep %1  rc=%2%3")
                                         .arg(on ? "on" : "muted").arg(rc)
                                         .arg(ok ? QString()
                                                 : QStringLiteral(" — device may not support this (SDK docs omit the Tiny 3)")));
    statusPulse();   // fetch the sleep_micro readback promptly in low-traffic mode
}

void CameraWorker::cmdSetImage(const QString &param, int value) {
    if (!requireDevice(param)) return;
    const int v = value < 0 ? 0 : (value > 100 ? 100 : value);   // SDK range 0–100
    int rc = RM_RET_ERR;
    if (param == QLatin1String("brightness"))      rc = m_dev->cameraSetImageBrightnessR(v);
    else if (param == QLatin1String("contrast"))   rc = m_dev->cameraSetImageContrastR(v);
    else if (param == QLatin1String("saturation")) rc = m_dev->cameraSetImageSaturationR(v);
    else if (param == QLatin1String("sharpness"))  rc = m_dev->cameraSetImageSharpR(v);
    const bool ok = (rc == RM_RET_OK);
    emit commandResult(param, ok, rc, QString::number(v));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("%1 = %2  rc=%3").arg(param).arg(v).arg(rc));
}

void CameraWorker::cmdReadImageParams() {
    if (!m_dev) return;
    int b = 50, c = 50, s = 50, sh = 50;
    m_dev->cameraGetImageBrightnessR(b);
    m_dev->cameraGetImageContrastR(c);
    m_dev->cameraGetImageSaturationR(s);
    m_dev->cameraGetImageSharpR(sh);
    emit imageParams(b, c, s, sh);
}

void CameraWorker::cmdPresetCapture(int idx, int fov, bool aiTrack, int framing) {
    const QString a = QStringLiteral("preset %1 save").arg(idx + 1);
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ %1").arg(a));
    float xyz[3] = {0, 0, 0};
    if (m_dev->gimbalGetAttitudeInfoR(xyz) != RM_RET_OK) {
        emit commandResult(a, false, -1, QStringLiteral("read attitude failed"));
        emit logLine("warn", a + QStringLiteral(": read attitude failed"));
        return;
    }
    float z = 1.0f;
    m_dev->cameraGetZoomAbsoluteR(z);   // best-effort; falls back to 1.0

    // Save to hardware on-device memory as well (0-indexed)
    Device::PresetPosInfo info{};
    info.id = idx;
    info.pitch = xyz[1];
    info.yaw = xyz[2];
    info.zoom = z;
    info.roll = 0.0f;
    const QString presetName = QStringLiteral("Preset %1").arg(idx + 1);
    const QByteArray utf8Name = presetName.toUtf8();
    info.name_len = qMin(static_cast<int>(utf8Name.size()), 63);
    qstrncpy(info.name, utf8Name.constData(), sizeof(info.name));

    int hwRc = m_dev->aiAddGimbalPresetR(&info);
    if (hwRc != RM_RET_OK) {
        hwRc = m_dev->aiUpdGimbalPresetR(&info, true);
    }

    Device::PresetsAction act{};
    if (aiTrack) {
        act.ai_track_type = 11; // Tiny 3 single tracking
        act.auto_frame = static_cast<int8_t>(framing + 1);
    } else {
        act.ai_track_type = -1;
        act.auto_frame = 0;
    }
    m_dev->aiSetPresetsActionR(act, idx);

    if (hwRc == RM_RET_OK) {
        emit logLine("ok", QStringLiteral("preset %1: saved to camera hardware memory").arg(idx + 1));
    } else {
        emit logLine("sys", QStringLiteral("preset %1: hardware save rc=%2").arg(idx + 1).arg(hwRc));
    }

    emit presetCaptured(idx, xyz[1], xyz[2], z, fov, aiTrack, framing);
    emit commandResult(a, true, 0, QStringLiteral("captured pitch %1, yaw %2, %3x")
                                       .arg(xyz[1], 0, 'f', 1).arg(xyz[2], 0, 'f', 1).arg(z, 0, 'f', 2));
    emit logLine("ok", a + QStringLiteral(": captured"));
}

void CameraWorker::cmdPresetClear(int idx) {
    const QString a = QStringLiteral("preset %1 clear").arg(idx + 1);
    if (!requireDevice(a)) return;
    emit logLine("cmd", QStringLiteral("→ %1").arg(a));
    const int rc = m_dev->aiDelGimbalPresetR(idx);
    emit logLine(rc == RM_RET_OK ? "ok" : "warn",
                 QStringLiteral("preset %1: cleared from camera hardware memory rc=%2").arg(idx + 1).arg(rc));
}

void CameraWorker::cmdPresetGo(int idx, double pitch, double yaw, double zoom, int fov, bool aiTrack, int framing, double speed) {
    const QString a = QStringLiteral("preset %1 go").arg(idx + 1);
    if (!requireDevice(a)) return;
    if (m_aiTracking) {
        ensureAiDisengagedForManualMove(a);
    }
    emit logLine("cmd", QStringLiteral("→ %1").arg(a));
    const float np = clampf(static_cast<float>(pitch), kPitchMin, kPitchMax);
    const float ny = clampf(static_cast<float>(yaw), kYawMin, kYawMax);
    const int rc = m_dev->gimbalSetSpeedPositionR(0.0f, np, ny, 0.0f,
                                                  static_cast<float>(speed), static_cast<float>(speed));
    if (fov >= 0 && fov <= 2)
        m_dev->cameraSetFovU(static_cast<Device::FovType>(fov));
    const float tz = clampf(static_cast<float>(zoom), 1.0f, 2.0f);
    m_dev->cameraSetZoomAbsoluteR(tz);
    refreshZoom();

    // Re-engage AI tracking with requested framing target if requested
    if (aiTrack) {
        cmdSetAi(Device::AiWorkModeHuman, framing, QStringLiteral("preset %1 AI engage").arg(idx + 1));
    }

    const bool ok = (rc == RM_RET_OK);
    emit commandResult(a, ok, rc,
                       QStringLiteral("pitch %1, yaw %2, %3x").arg(np, 0, 'f', 1).arg(ny, 0, 'f', 1).arg(tz, 0, 'f', 2));
    emit logLine(ok ? "ok" : "warn", QStringLiteral("%1  rc=%2").arg(a).arg(rc));
    statusPulse();
}

// ---------------------------------------------------------------------------
// PTZ velocity (hold-to-move) — see the header doc for the four safety stops.
// ---------------------------------------------------------------------------
void CameraWorker::cmdGimbalVelocity(double pitchSpeed, double yawSpeed) {
    if (!m_dev) return;   // silent: this is called on a repeating timer while dragging
    if (m_aiTracking) {
        // stop-on-(AI-owns-gimbal): honest, but only log once per drag, not per tick.
        if (!m_velocityBlockedLogged) {
            emit logLine("warn", QStringLiteral("ptz velocity: blocked — AI tracking owns the gimbal"));
            m_velocityBlockedLogged = true;
        }
        return;
    }
    m_velocityBlockedLogged = false;

    const int rc = m_dev->gimbalSpeedCtrlR(pitchSpeed, yawSpeed, 0.0);
    if (rc != RM_RET_OK) {
        // stop-on-error: never keep sending velocity after a rejected command.
        emit logLine("warn", QStringLiteral("ptz velocity: rc=%1 — stopping").arg(rc));
        m_dev->gimbalSpeedCtrlR(0.0, 0.0, 0.0);
        m_velocityActive = false;
        m_velocityWatchdog->stop();
        return;
    }
    if (!m_velocityActive) {
        m_velocityActive = true;
        emit logLine("cmd", QStringLiteral("→ ptz velocity: moving"));
    }
    m_velocityWatchdog->start();   // deadman: refreshed by every fresh command (restarts the interval)
}

void CameraWorker::cmdGimbalStop() {
    m_velocityWatchdog->stop();
    if (!m_velocityActive) return;   // avoid redundant calls/log spam
    m_velocityActive = false;
    if (m_dev) {
        const int rc = m_dev->gimbalSpeedCtrlR(0.0, 0.0, 0.0);
        emit logLine(rc == RM_RET_OK ? "ok" : "warn", QStringLiteral("ptz velocity: stop rc=%1").arg(rc));
    }
    statusPulse();   // post-drag: refresh guard/UI state promptly in low-traffic mode
}

void CameraWorker::statusPulse() {
    if (m_gestureFriendly && m_dev && !m_quiet && !m_shuttingDown) {
        m_awaitingDutyPush = true;
        m_dev->enableDevStatusCallback(true);   // onSdkStatus closes the window
    }
}

void CameraWorker::setGestureFriendly(bool on) {
    if (on == m_gestureFriendly) return;
    m_gestureFriendly = on;
    if (on) {
        // Close the always-on push now; the duty timer reopens it briefly every
        // kStatusDutyMs (and any user command still refreshes state as usual).
        if (m_dev && !m_quiet) m_dev->enableDevStatusCallback(false);
        m_statusDutyTimer->start();
        emit logLine("sys", QStringLiteral(
            "gesture low-traffic mode ACTIVE — status refresh slowed to one per %1 s "
            "(the normal polling suppresses the camera's gesture recognizer)")
                                .arg(kStatusDutyMs / 1000));
    } else {
        m_statusDutyTimer->stop();
        m_awaitingDutyPush = false;
        if (m_dev && !m_quiet) m_dev->enableDevStatusCallback(true);
        emit logLine("sys", QStringLiteral("status refresh back to normal cadence"));
    }
}

void CameraWorker::cmdQuietMode(int seconds) {
    const QString a = QStringLiteral("gesture quiet test");
    if (!requireDevice(a)) return;
    if (m_quiet) { emit logLine("warn", QStringLiteral("quiet test already running")); return; }
    m_quiet = true;
    m_dev->enableDevStatusCallback(false);   // stop the push; onSdkStatus also gates
    emit logLine("cmd", QStringLiteral(
        "quiet test: ALL periodic SDK traffic paused for %1 s — try palm gestures NOW "
        "(status/zoom display will freeze meanwhile)").arg(seconds));
    QTimer::singleShot(seconds * 1000, this, [this]() {
        m_quiet = false;
        // Resume to the cadence that matches the current mode: gesture-friendly
        // stays quiet (its duty timer reopens the window), normal re-enables.
        if (!m_shuttingDown && m_dev && !m_gestureFriendly)
            m_dev->enableDevStatusCallback(true);
        emit logLine("sys", QStringLiteral("quiet test: over — status traffic resumed"));
    });
}

// ---------------------------------------------------------------------------
// Deterministic teardown (CODE_REVIEW #1/#2/#3/#9)
// ---------------------------------------------------------------------------
void CameraWorker::shutdown() {
    m_shuttingDown = true;
    if (m_pollTimer) m_pollTimer->stop();
    if (m_statusDutyTimer) m_statusDutyTimer->stop();
    if (m_velocityActive && m_dev) m_dev->gimbalSpeedCtrlR(0.0, 0.0, 0.0);   // stop any in-flight motion
    if (m_velocityWatchdog) m_velocityWatchdog->stop();
    if (m_dev) {
        // Disable the status push BEFORE dropping the device so no further
        // sdkStatusTrampoline fires against state we are tearing down.
        m_dev->enableDevStatusCallback(false);
        m_dev.reset();
    }
    // Stop the SDK's discovery task and drop the plug/unplug callback.
    Devices::get().close();
    emit logLine("sys", QStringLiteral("shutdown: SDK released"));
}
