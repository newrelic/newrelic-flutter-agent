# Session Replay — Native Bridge Local Test Setup (REVERSIBLE)

Scaffolding to test the native session-replay bridge end-to-end on the **iOS
simulator and Android emulator**, using **locally-built** NewRelic iOS/Android
agents instead of the released binaries. **Everything in "Test-only scaffolding"
below must be reversed before merging.** The "Real changes to keep" are the
actual feature work.

> **Updated 2026-09-28: the example now builds against the `-v2` agent worktrees**
> (both agent branches ported onto current `develop`). Paths and versions below
> refer to the v2 setup. The original repos (`newrelic-ios-agent`,
> `newrelic-android-agent`) still hold the old `feature/session-replay-flutter-ingest`
> branches and their old build artifacts.

## Real changes to KEEP (the deliverable — do NOT revert)

- **iOS agent** worktree `newrelic-ios-agent-sr-v2`, branch `feature/session-replay-flutter-ingest-v2`
  (on `origin/develop` `94ae898c`):
  source edits adding the public APIs — `Agent/Public/NewRelic.{h,m}`,
  `Agent/General/NewRelicAgentInternal.{h,m}`,
  `Agent/SessionReplay/SessionReplayManager.swift`. (These become the agent PR.)
  - Phase A: `recordSessionReplayEvents:` (rrweb ingest transport).
  - Phase B: `sessionReplayConfiguration` (resolved remote config + recording
    mode getter) on `NewRelic` + `NewRelicAgentInternal`.
  - Double-capture (Task #48): `setSessionReplayExternalCaptureSource:` on
    `NewRelic` + `NewRelicAgentInternal`, and `externalCaptureSource` on
    `SessionReplayManager` (gates `start()` to skip the native capture loop so a
    Flutter app's opaque FlutterView isn't recorded as blank frames).
- **Android agent** worktree `newrelic-android-agent-sr-v2`, branch
  `feature/session-replay-flutter-ingest-v2` (on `origin/develop` `33321892`; published as `7.8.3-flutter-sr`):
  - `agent/.../sessionReplay/SessionReplay.java`: `externalCaptureSource` flag +
    setter + guards in `initialize()`/`startRecording()` (skip native view/touch
    capture); `onSessionRestarted()` (reset isFirstChunk); attribute-owning
    `recordSessionReplayEvents(String)` (gate `!= off`).
  - `agent/.../NewRelic.java`: public `recordSessionReplayEvents` +
    `setSessionReplayExternalCaptureSource`. (These become the Android agent PR.)
- **Flutter plugin** repo `newrelic-flutter-agent`, branch `feature/session-replay`:
  - `ios/newrelic_mobile/Sources/newrelic_mobile/NewrelicMobilePlugin.swift`
    (`recordSessionReplayEvents` + `getSessionReplayConfiguration` handlers)
  - `android/.../NewrelicMobilePlugin.kt` (`recordSessionReplayEvents` +
    `getSessionReplayConfiguration` cases, `setSessionReplayExternalCaptureSource`
    at startAgent, `buildSessionReplayConfiguration()` helper)
  - `lib/src/newrelic_mobile_io.dart` (batching sink; `getSessionReplayConfiguration`
    poll → native-resolved masking config + capture gated on `recordingMode != off`)
  - `lib/src/session_replay/masking/config_source.dart` (`fromNative` factory)
  - `lib/src/session_replay/session_replay.dart` (`scheduleFrame()` so the first
    snapshot fires even when capture starts on a static screen — real fix, keep)
  - `example/lib/main.dart` (debug socket disabled; masking-demo config) — example/uncommitted

## Test-only scaffolding to REVERSE when done

1. **Global Flutter SPM flag** (disabled so the example uses CocoaPods, so our
   local agent is the single `NewRelicAgent` source):
   - Applied: `flutter config --no-enable-swift-package-manager`
   - **Reverse:** `flutter config --enable-swift-package-manager`
2. **Example Podfile `:path` override** — `example/ios/Podfile` has:
   `pod 'NewRelicAgent', :path => '/Users/diegomartinez/desktop/newrelic/newrelic-ios-agent-sr-v2'`
   - **Reverse:** remove that line (`git checkout example/ios/Podfile`), then
     `cd example/ios && pod install` (or `pod deintegrate && pod install`).
3. **iOS agent local build artifacts** (in `newrelic-ios-agent-sr-v2`, all untracked; the old
   repo `newrelic-ios-agent` has the same set from the previous build):
   - `NewRelic.xcframework` (staged at repo root — what the podspec vendors)
   - `build/` (contains `NewRelic.xcframework`, `iphoneos/`, `iphonesimulator/`)
   - `dd_sim/` (scratch DerivedData from the simulator build)
   - `build.out` / `build_sim.out` logs
   - **Reverse:** `cd /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent-sr-v2 && rm -rf NewRelic.xcframework build dd_sim build.out build_sim.out`
     (and the same in `newrelic-ios-agent` for the old build). The fresh worktree also needed
     `git submodule update --init --recursive` before building.
4. **Example CocoaPods state** — `example/ios/Podfile.lock` + `Pods/` now reference
   the local agent. Regenerated to normal once #1 and #2 are reversed + `flutter
   clean` + `pod install`.
5. **Android: local agent via mavenLocal** (Android equivalent of the iOS `:path`):
   - Published: `cd newrelic-android-agent-sr-v2 && ./gradlew :agent:publishToMavenLocal -Pnewrelic.agent.version=7.8.3-flutter-sr -x test`
     (→ `~/.m2`). Publish **only `:agent`**: the root `publishToMavenLocal` also builds
     `:plugins:gradle`, whose Groovy compile fails on JDK 21 ("Unsupported class file major version
     65"). A distinct version is used so we don't overwrite the `7.8.3-SNAPSHOT` already in `~/.m2`.
   - `example/android/build.gradle`: added `mavenLocal()` to `allprojects.repositories`
     + `configurations.all { resolutionStrategy { force '...:android-agent:7.8.3-flutter-sr' } }`
     (overrides the NR gradle plugin's 7.7.5 pin).
   - **Reverse:** `git checkout example/android/build.gradle`; optionally
     `rm -rf ~/.m2/repository/com/newrelic/agent/android/android-agent/{7.7.7,7.8.3-flutter-sr}`.
6. **Agent worktrees** — `newrelic-ios-agent-sr-v2` / `newrelic-android-agent-sr-v2`.
   - **Reverse (only after the branches are pushed or no longer needed):**
     `git worktree remove ../newrelic-<platform>-agent-sr-v2` from each original repo.
7. **Hybrid-app Option C PoC (2026-09-29)** — see `SESSION_REPLAY_NATIVE_ROADMAP.md` §11.
   - Example app (uncommitted): `HybridCaptureToggleDemoScreen` and the detection probe
     (`HybridDetectionProbeScreen`, `_PlatformViewProbePage`, the `embeddedMain` entry point) in
     `lib/main.dart`, `initialRoute: 'hybridprobe'` (normally `'pageone'`); the `hybrid_poc`
     channel, native screens, PlatformView factory and lifecycle logging in
     `ios/Runner/AppDelegate.swift` and `android/.../MainActivity.kt`; `NativeScreenActivity.kt`
     (+ `PartialNativeScreenActivity`), `EmbeddedFlutterActivity.kt`, and their
     `AndroidManifest.xml` entries.
     **Reverse:** `git checkout` those files; delete `NativeScreenActivity.kt` and
     `EmbeddedFlutterActivity.kt`.
   - Plugin (committed, test-only): the `debug*` Dart hooks in `newrelic_mobile_io.dart`
     (`6d31c6d`, `dc8975e`) and the `setSessionReplayExternalCaptureSource` / `recordReplay` /
     `pauseReplay` channel cases in both native plugin files. Remove before a real PR.
     Phase 2 (uncommitted): `debugEnableHybridAutoHandoff` + `_HybridAutoHandoff` in
     `newrelic_mobile_io.dart`, the `isAppInForeground` case in both native plugins, and the
     Android plugin's started-activity counter.
   - Agent worktrees (committed on the local `-v2` branches, DO NOT MERGE): iOS `d7a18e05`,
     Android `7bf8f362` — bidirectional `externalCaptureSource` + `HYBRID-POC` log markers.
     **Reverse:** `git revert` those commits (or drop them) before any agent PR.
   - Android gotcha: on the first launch after an uninstall no replay uploads at all
     ("SessionReplayDataReporter not initialized"); relaunch without reinstalling (roadmap §11).
   - Android gotcha: a partial (dialog) screen needs its dialog theme in the **manifest**;
     `setTheme` at runtime doesn't make the activity translucent, so the one below gets stopped.
   - Android gotcha: to bring the app back after sending it home, use
     `adb shell monkey -p com.newrelic.newrelic_mobile_example -c android.intent.category.LAUNCHER 1`.
     `am start -n …/.MainActivity` while another activity is on top creates a new
     `MainActivity` and a second Flutter engine.

## How the local agent was built (simulator-only, no signing)

```sh
cd /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent-sr-v2   # on feature/session-replay-flutter-ingest-v2
git submodule update --init --recursive   # fresh worktree only
xcodebuild -configuration Release -scheme Agent-iOS -sdk iphonesimulator \
  -derivedDataPath ./dd_sim clean build BUILD_LIBRARIES_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO
rm -rf build/NewRelic.xcframework
xcodebuild -create-xcframework \
  -framework dd_sim/Build/Products/Release-iphonesimulator/NewRelic.framework \
  -output build/NewRelic.xcframework
rm -rf ./NewRelic.xcframework   # MUST remove first: `cp -R` into an existing dir nests
                                 # the fresh build inside the stale one instead of
                                 # replacing it (hit this 2026-09-29 — a rebuild silently
                                 # kept shipping yesterday's binary; verify with
                                 # `strings .../NewRelic | grep <a string unique to your change>`
                                 # if a rebuild's changes don't show up at runtime).
cp -R build/NewRelic.xcframework ./NewRelic.xcframework   # podspec vendors this at repo root
```

## Full reversal (one shot)

```sh
flutter config --enable-swift-package-manager
cd /Users/diegomartinez/Desktop/newrelic/newrelic-flutter-agent
git checkout example/ios/Podfile example/android/build.gradle
rm -rf /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent{,-sr-v2}/{NewRelic.xcframework,build,dd_sim,build.out,build_sim.out}
cd example && flutter clean && flutter pub get && cd ios && pod install
```
