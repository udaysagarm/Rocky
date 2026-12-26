# Rocky

A native macOS menu-bar utility that lets you control media playback and scrolling with hand gestures seen by your MacBook's camera — processed 100% on device, with the camera turned completely off whenever gesture mode is inactive.

## Build & Run

```bash
./scripts/build_app.sh
open dist/Rocky.app
```

`scripts/build_app.sh`:
1. Compiles `RockyCore` (pure, camera-free gesture & activation logic).
2. Runs the 41-test suite (`RockySelfTest`) covering pose classification, confusion pairs, cooldowns, hand loss, and all three activation modes.
3. Compiles and packages `dist/Rocky.app` (ad-hoc signed for local MacBook use).

## What's Included (Version 1)

- **Menu-bar app (`LSUIElement`)** reflecting idle, active listening, and permission states, plus fallback menu-bar activation.
- **Custom activation shortcut**: record any key or combination, choose **Hold**, **Press to toggle**, or **Double-press to toggle** (default: double-press **Right Option**, 10s auto-off), with conflict warnings and an animated keyboard guide.
- **Six gesture groups** (fixed v1 map):
  - **Closed hand → Open**: Play (checks playback state first)
  - **Open hand → Closed**: Pause (checks playback state first)
  - **Pinch thumb & index + move up/down**: Continuous system volume
  - **Open hand swipe left / right**: Rewind / Fast-forward (default ±10s, configurable 5/10/15/30s)
  - **Point index left / right + hold**: Previous / Next track (with cancellable progress ring)
  - **Index & middle fingers up + move up/down**: Continuous scroll (window under pointer, invertible)
- **Animated floating HUD overlay**: non-activating, click-through, single-display, respects macOS Reduce Motion and in-app animation intensity.
- **Guided, resumable Setup Wizard**: Welcome, Camera & Accessibility permissions with recovery steps, Shortcut setup + live activation test, Hand position check, looping 3-beat animated lessons with live practice & specific confusion hints, a Try-it-for-real sandbox, and finish screen (**"Now Go Rock it."**).
- **Practice Mode & Debug Overlay**: live camera preview, animated gesture library, safe local test area, and a **Debug joints & thresholds** toggle showing all 21 Vision hand joints and live classifier readouts.
- **Privacy by design**: camera runs only during gesture mode, setup, or practice mode; frames are processed in memory and discarded; no recordings, no analytics, no network calls.

## Personal vs Standard Recognition (Phase 1)

**Rocky learns your hand gestures on your Mac.**

- **Standard mode**: Uses the built-in rule-based pose classifier over Vision hand landmarks (`Sources/RockyCore/GestureThresholds.swift`). Always available if you skip calibration or delete your enrollment data.
- **Personal mode**: Uses a guided calibration flow (**Setup → Personalize Gestures**, **Menu Bar → Calibrate Gestures…**, or **Settings → Gestures → Recalibrate Gestures**) to capture ~24 quality-gated samples per gesture across distance and tilt variations plus a negative **"None"** class (resting, typing, talking, reaching). Live poses are classified with an on-device k-nearest-neighbours (kNN) classifier over wrist-origin, scale-normalised, handedness-canonicalised landmark features with distance and margin rejection thresholds inside the existing state machine.
- **Stored data & deletion**: Enrollment stores hand-landmark sequences and feature vectors only in `~/Library/Application Support/Rocky/enrollment.json` (`formatVersion = 1`). No camera images, no video, no cloud sync, no network calls. Delete in one click from **Settings → Gestures → Delete Enrollment Data**.

## Calibration & Reliability Measurement (Phases 0–1)

> **Current status**: Real-hand reliability metrics are **unmeasured** until held-out baseline landmark recordings are collected. The unit tests in `RockySelfTest` verify classifier, activation, normalisation, kNN rejection, enrollment storage, and evaluator logic on synthetic fixtures — they are logic regression tests, not real-world reliability evidence.

### Recording Real-Hand Landmarks
1. Open **Practice Mode** from the Rocky menu bar and toggle **Debug joints & thresholds** on.
2. In the **Landmark Recorder** panel, choose a gesture label (or **None / Negative**), set a **Session ID** (e.g. `2026-12-26-s1`), and click **Start Recording** → perform the gesture → **Stop & Save Clip**.
3. Recordings are saved locally as JSON files in `~/Library/Application Support/Rocky/Recordings/` and contain **landmarks, per-joint confidences, hand scale, handedness, classifier state, and emitted events only** — never camera images or video. You can open the folder or delete all recordings in one click from Practice Mode.

### Running the Offline Replay Evaluator
```bash
# Evaluate Standard mode (Phase 0 baseline):
./scripts/evaluate.sh

# Compare Standard (Phase 0) vs Personal (Phase 1) side by side on held-out recordings:
./scripts/evaluate.sh --compare

# Filter to a specific held-out session or output JSON:
./scripts/evaluate.sh --session 2026-12-26-s2 --compare
./scripts/evaluate.sh --json
```

All recognition thresholds live in one place: `Sources/RockyCore/GestureThresholds.swift`. They are starting points calibrated against synthetic hand fixtures and should be verified with a real hand and camera using **Practice Mode → Debug joints & thresholds**:

1. **Mirroring direction**: Verify pointing to *your* right reads `pointRight` (and swiping right reads `+10s`). Toggle `HandTracker.mirrorX` if your camera reports mirrored coordinates differently.
2. **Finger extension ratios (`fingerExtendedEnter/Exit`, `fingerCurledEnter/Exit`)** and **pinch distance (`pinchEngage/Release`)**: Watch the live `FINGERS` and `PINCH` readouts in Practice Mode across near/mid/far distances and dim/bright lighting.
3. **Swipe thresholds (`swipeMinDistance`, `swipeMinSpeed`)** and **hold duration (`pointHoldDuration`)**: Tune against accidental triggers during normal typing/talking.
4. **Per-app seek & playback state**: Verify seek in Apple Music, Spotify, YouTube (Safari/Chrome), and QuickTime/VLC, and verify the camera indicator light turns off immediately on hold-release, toggle-off, auto-off, and lid/display sleep.
5. **Distribution signing**: For sharing outside your own MacBook, sign with a Developer ID Application certificate and notarize via `notarytool` (direct distribution is recommended over Mac App Store sandboxing due to global key monitoring and `CGEvent` posting).
