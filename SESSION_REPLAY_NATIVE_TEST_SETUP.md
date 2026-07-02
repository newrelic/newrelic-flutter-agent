# Session Replay — Native Bridge Local Test Setup (REVERSIBLE)

Scaffolding to test the native session-replay bridge end-to-end on the **iOS
simulator and Android emulator**, using **locally-built** NewRelic iOS/Android
agents instead of the released binaries. **Everything in "Test-only scaffolding"
below must be reversed before merging.** The "Real changes to keep" are the
actual feature work.

## Real changes to KEEP (the deliverable — do NOT revert)

- **iOS agent** repo `newrelic-ios-agent`, branch `feature/session-replay-flutter-ingest`:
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
- **Android agent** repo `newrelic-android-agent`, branch `develop` (version 7.7.7):
  - `agent/.../sessionReplay/SessionReplay.java`: `externalCaptureSource` flag +
    setter + guards in `initialize()`/`startRecording()` (skip native view/touch
    capture); `onSessionRestarted()` (reset isFirstChunk); attribute-owning
    `recordSessionReplayEvents(String)` (full-only gate).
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
   `pod 'NewRelicAgent', :path => '/Users/diegomartinez/desktop/newrelic/newrelic-ios-agent'`
   - **Reverse:** remove that line (`git checkout example/ios/Podfile`), then
     `cd example/ios && pod install` (or `pod deintegrate && pod install`).
3. **iOS agent local build artifacts** (in `newrelic-ios-agent`, all untracked):
   - `NewRelic.xcframework` (staged at repo root — what the podspec vendors)
   - `build/` (contains `NewRelic.xcframework`, `iphoneos/`, `iphonesimulator/`)
   - `dd_sim/` (scratch DerivedData from the simulator build)
   - `build.out` / `build_sim.out` logs
   - **Reverse:** `cd /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent && rm -rf NewRelic.xcframework build dd_sim build.out build_sim.out`
4. **Example CocoaPods state** — `example/ios/Podfile.lock` + `Pods/` now reference
   the local agent. Regenerated to normal once #1 and #2 are reversed + `flutter
   clean` + `pod install`.
5. **Android: local agent via mavenLocal** (Android equivalent of the iOS `:path`):
   - Published: `cd newrelic-android-agent && ./gradlew publishToMavenLocal` (agent 7.7.7 → `~/.m2`)
   - `example/android/build.gradle`: added `mavenLocal()` to `allprojects.repositories`
     + `configurations.all { resolutionStrategy { force '...:android-agent:7.7.7' } }`
     (overrides the NR gradle plugin's 7.7.5 pin).
   - **Reverse:** `git checkout example/android/build.gradle`; optionally
     `rm -rf ~/.m2/repository/com/newrelic/agent/android/android-agent/7.7.7`.

## How the local agent was built (simulator-only, no signing)

```sh
cd /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent   # on feature/session-replay-flutter-ingest
xcodebuild -configuration Release -scheme Agent-iOS -sdk iphonesimulator \
  -derivedDataPath ./dd_sim clean build BUILD_LIBRARIES_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO
xcodebuild -create-xcframework \
  -framework dd_sim/Build/Products/Release-iphonesimulator/NewRelic.framework \
  -output build/NewRelic.xcframework
cp -R build/NewRelic.xcframework ./NewRelic.xcframework   # podspec vendors this at repo root
```

## Full reversal (one shot)

```sh
flutter config --enable-swift-package-manager
cd /Users/diegomartinez/Desktop/newrelic/newrelic-flutter-agent
git checkout example/ios/Podfile example/android/build.gradle
rm -rf /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent/{NewRelic.xcframework,build,dd_sim,build.out,build_sim.out}
cd example && flutter clean && flutter pub get && cd ios && pod install
```
