# Session Replay — Native Bridge Local Test Setup (REVERSIBLE)

Scaffolding to test the native session-replay bridge end-to-end on the **iOS
simulator and Android emulator**, using **locally-built** NewRelic iOS/Android
agents instead of the released binaries. **Everything in "Test-only scaffolding"
below must be reversed before merging.** The "Real changes to keep" are the
proposed feature work (still a PoC, unmerged).

> **Updated 2026-11-03.** The example builds against the `-v2` agent worktrees, which
> are currently checked out on **`poc/native-error-buffer-push`** (native error buffer +
> config push, on top of `feature/session-replay-flutter-ingest-v2`). The original repos
> (`newrelic-ios-agent`, `newrelic-android-agent`) still hold the old
> `feature/session-replay-flutter-ingest` branches and their old build artifacts.
> `example/` is never committed (staging tokens); it's backed up outside the repo (item 10).

## Real changes to KEEP (the deliverable — do NOT revert)

- **iOS agent** worktree `newrelic-ios-agent-sr-v2`, branch `feature/session-replay-flutter-ingest-v2`
  (on `origin/develop` `94ae898c`; commits `533e0dcc`/`ae369d2b`/`72e36bac`/`44893ae4`):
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
  `feature/session-replay-flutter-ingest-v2` (on `origin/develop` `33321892`; commits `8811603a`/`dee21993`):
  - `agent/.../sessionReplay/SessionReplay.java`: `externalCaptureSource` flag +
    setter + guards in `initialize()`/`startRecording()` (skip native view/touch
    capture); `onSessionRestarted()` (reset isFirstChunk); attribute-owning
    `recordSessionReplayEvents(String)` (gate `!= off`).
  - `agent/.../NewRelic.java`: public `recordSessionReplayEvents` +
    `setSessionReplayExternalCaptureSource`. (These become the Android agent PR.)
- **Flutter plugin** repo `newrelic-flutter-agent`, branch `feature/session-replay` (local commits):
  - `ios/newrelic_mobile/Sources/newrelic_mobile/NewrelicMobilePlugin.swift`
    (`recordSessionReplayEvents` + `getSessionReplayConfiguration` handlers)
  - `android/.../NewrelicMobilePlugin.kt` (`recordSessionReplayEvents` +
    `getSessionReplayConfiguration` cases, `setSessionReplayExternalCaptureSource`
    at startAgent, `buildSessionReplayConfiguration()` helper)
  - `lib/src/newrelic_mobile_io.dart` (batching sink; `getSessionReplayConfiguration`
    read → native-resolved masking config + capture gated on `recordingMode != off`)
  - `lib/src/session_replay/masking/config_source.dart` (`fromNative` factory)
  - `lib/src/session_replay/session_replay.dart` (`scheduleFrame()` so the first
    snapshot fires even when capture starts on a static screen — real fix, keep)
  - **Class rules + built-in keys (`40e6fc8`)**: class rules from NR1 match widget class
    names (`masking/class_rule_targets.dart`, `classMask` in `privacy_context.dart`,
    tiers in `mask_resolver.dart`, `classTargets` in `render_walker.dart` /
    `frame_processor.dart` / `session_replay.dart`); obfuscation-safe type API
    `addSessionReplayMaskViewType(Type)` / `addSessionReplayUnmaskViewType(Type)`
    (`newrelic_mobile_io.dart`, `session_replay_local_config.dart`, web stubs); built-in
    `nr-mask` / `nr-unmask` keys. Tests: `test/session_replay/class_masking_test.dart`,
    `masking_test.dart`. 124 SR tests pass.

## Test-only scaffolding to REVERSE when done

1. **Global Flutter SPM flag** (disabled so the example uses CocoaPods, so our
   local agent is the single `NewRelicAgent` source):
   - Applied: `flutter config --no-enable-swift-package-manager`
   - **Reverse:** `flutter config --enable-swift-package-manager`
2. **Example Podfile `:path` override** — `example/ios/Podfile` has:
   `pod 'NewRelicAgent', :path => '/Users/diegomartinez/desktop/newrelic/newrelic-ios-agent-sr-v2'`
   (uses whatever branch the worktree has checked out and the xcframework staged at its root).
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
   - **Rebuild after every branch switch** in the worktree: the staged xcframework is from the
     last build, not the checked-out branch.
4. **Example CocoaPods state** — `example/ios/Podfile.lock` + `Pods/` now reference
   the local agent. Regenerated to normal once #1 and #2 are reversed + `flutter
   clean` + `pod install`.
5. **Android: local agent via mavenLocal** (Android equivalent of the iOS `:path`):
   - Published (currently from `poc/native-error-buffer-push`):
     `cd newrelic-android-agent-sr-v2 && ./gradlew :agent:publishToMavenLocal -Pnewrelic.agent.version=7.8.3-flutter-sr -x test`
     (→ `~/.m2`). Publish **only `:agent`**: the root `publishToMavenLocal` also builds
     `:plugins:gradle`, whose Groovy compile fails on JDK 21 ("Unsupported class file major version
     65"). A distinct version is used so we don't overwrite the `7.8.3-SNAPSHOT` already in `~/.m2`.
     Re-publish after every branch switch, like the iOS rebuild.
   - `example/android/build.gradle`: added `mavenLocal()` to `allprojects.repositories`
     + `configurations.all { resolutionStrategy { force '...:android-agent:7.8.3-flutter-sr' } }`
     (overrides the NR gradle plugin's 7.7.5 pin).
   - **Reverse:** `git checkout example/android/build.gradle`; optionally
     `rm -rf ~/.m2/repository/com/newrelic/agent/android/android-agent/{7.7.7,7.8.3-flutter-sr}`.
6. **Agent worktrees** — `newrelic-ios-agent-sr-v2` / `newrelic-android-agent-sr-v2`.
   - **Reverse (only after the branches are pushed or no longer needed):**
     `git worktree remove ../newrelic-<platform>-agent-sr-v2` from each original repo.
7. **Hybrid-app capture handoff PoC (2026-09-29)** — see `SESSION_REPLAY_NATIVE_ROADMAP.md` §6.
   - Example app (uncommitted): `HybridCaptureToggleDemoScreen` and the detection probe
     (`HybridDetectionProbeScreen`, `_PlatformViewProbePage`, the `embeddedMain` entry point) in
     `lib/main.dart`; the `hybrid_poc` channel, native screens, PlatformView factory and lifecycle
     logging in `ios/Runner/AppDelegate.swift` and `android/.../MainActivity.kt`;
     `NativeScreenActivity.kt` (+ `PartialNativeScreenActivity`), `EmbeddedFlutterActivity.kt`, and
     their `AndroidManifest.xml` entries.
     **Reverse:** `git checkout` those files; delete `NativeScreenActivity.kt` and
     `EmbeddedFlutterActivity.kt`.
   - Plugin (committed, test-only): the `debug*` Dart hooks in `newrelic_mobile_io.dart`
     (`6d31c6d`, `dc8975e`) and the `setSessionReplayExternalCaptureSource` / `recordReplay` /
     `pauseReplay` channel cases in both native plugin files. Automatic handoff (Phase 2,
     `debugEnableHybridAutoHandoff` + `_HybridAutoHandoff`, the `isAppInForeground` case in both
     native plugins, the Android plugin's started-activity counter) is in `1806ac6`. Remove
     before a real PR.
   - Agent worktrees (committed on the `-v2` branches, DO NOT MERGE): iOS `d7a18e05`,
     Android `7bf8f362` — bidirectional `externalCaptureSource` + `HYBRID-POC` log markers.
     **Reverse:** `git revert` those commits (or drop them) before any agent PR.
   - Android gotcha: a partial (dialog) screen needs its dialog theme in the **manifest**;
     `setTheme` at runtime doesn't make the activity translucent, so the one below gets stopped.
   - Android gotcha: to bring the app back after sending it home, use
     `adb shell monkey -p com.newrelic.newrelic_mobile_example -c android.intent.category.LAUNCHER 1`.
     `am start -n …/.MainActivity` while another activity is on top creates a new
     `MainActivity` and a second Flutter engine.
8. **Native error buffer + config push PoC (2026-10-08)** — roadmap §2.
   - Agent branches `poc/native-error-buffer-push` (DO NOT MERGE): iOS `45e8c510`, **pushed to
     origin** for a draft PR; Android `4ff90536`, local only. Both sit on top of the `-v2`
     branches (including the handoff patches in item 7).
   - Plugin (`1806ac6`, DO NOT MERGE): `debugSrConfigPush` / `debugSrNativeErrorBuffer`,
     `_srActiveMode`, `_readSessionReplayConfigOnce` / `_applySessionReplayConfig`, the
     `onSessionReplayConfigResolved` handler; iOS plugin `registerSessionReplayConfigObserver`
     (observes `com.newrelic.sessionReplayConfigResolved`); Android plugin
     `SessionReplay.addConfigListener` → `invokeMethod("onSessionReplayConfigResolved", …)`.
     With both flags off the plugin polls and buffers in Dart as before.
   - Example (uncommitted): `main.dart` sets both flags to `true`.
   - **Reverse:** drop `1806ac6` (or remove those pieces); point the worktrees back at
     `feature/session-replay-flutter-ingest-v2`, rebuild / re-publish (items 3 and 5).
9. **Native graft PoC (iOS, 2026-10-01)** — roadmap §6.
   - Agent: `flutter-graft-on-webview-msr` (pushed, draft PR #912, on top of the WebView PoC #910);
     `poc/flutter-graft-v2` (local, adds debug/race-check logging).
   - Plugin (`1806ac6`): graft hooks in `newrelic_mobile_io.dart` and the iOS plugin, which looks
     up `recordSessionReplayEvents:forView:` at runtime (`class_getClassMethod`) so the plugin still
     builds against agents without it. The plugin finds its view through
     `registrar?.viewController?.viewIfLoaded`.
   - To run it, check out the graft branch in the iOS worktree and rebuild (item 3).
   - **Reverse:** drop the graft hooks with `1806ac6`.
10. **Example test screens + local backup** (uncommitted, contain staging tokens):
    - Screens in `example/lib/main.dart`: `cddchecks`, `srchecks`, `crashcheck`, `maskkeys`
      (`MaskKeyCheckScreen`: plain / `nr-mask` / `nr-unmask` / a class-rule probe widget), plus
      the hybrid screens from item 7. `initialRoute` is `'maskkeys'` (normally `'pageone'`).
    - `crashcheck` crashes once to test error-buffer crash recovery; a marker file
      (`${Directory.systemTemp.path}/sr_crash_check_done`) stops it crashing again on relaunch.
      On iOS it calls `setUserId` twice first so the session is sampled with a real seed (the
      first session after a cold launch reads seed 0, roadmap §7).
    - Backup: `~/Desktop/newrelic/sr-poc-local/` — `example-changes-2026-11-03.patch`
      (`git apply` from the repo root) and `example-untracked/` (`EmbeddedFlutterActivity.kt`,
      `NativeScreenActivity.kt`, which go in
      `example/android/app/src/main/kotlin/com/newrelic/newrelic_mobile_example/`).
    - **Reverse:** `git checkout example/` and delete the two untracked `.kt` files.
11. **Local iOS rule-parsing patch** — branch `poc/ios-accessibility-identifier-rules`
    (`3c4cda16`, local only, not on the pushed branch): a one-file change in
    `NRMAHarvesterConfiguration.m` used while testing NR1 identifier rules on iOS.
    **Reverse:** delete the branch when no longer needed.

## Testing gotchas

- **Android, first launch after install:** no replay uploads at all ("SessionReplayDataReporter
  not initialized"; roadmap §7). Install, launch once, then relaunch **without** reinstalling.
- **iOS, picking up an NR1 config change:** the config is saved on the device, so reinstall the
  app to fetch the new one on the next launch.
- **Logs:** don't dedupe log lines (e.g. `awk '!seen[...]++'`) when checking capture; identical
  lines get hidden and capture looks stalled.

## How the local agent was built (simulator-only, no signing)

```sh
cd /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent-sr-v2   # on poc/native-error-buffer-push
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

Android: see item 5 (publish `:agent` only, from the checked-out branch).

## Full reversal (one shot)

```sh
flutter config --enable-swift-package-manager
cd /Users/diegomartinez/Desktop/newrelic/newrelic-flutter-agent
git checkout example/
rm -f example/android/app/src/main/kotlin/com/newrelic/newrelic_mobile_example/{EmbeddedFlutterActivity,NativeScreenActivity}.kt
rm -rf /Users/diegomartinez/desktop/newrelic/newrelic-ios-agent{,-sr-v2}/{NewRelic.xcframework,build,dd_sim,build.out,build_sim.out}
cd example && flutter clean && flutter pub get && cd ios && pod install
```

Then, before real PRs: drop the DO NOT MERGE commits (plugin `1806ac6` and the test-only hooks
in item 7; agent `d7a18e05`, `7bf8f362`, `45e8c510`, `4ff90536`) and remove the worktrees (item 6).
