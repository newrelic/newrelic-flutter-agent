# Session Replay — Native-Backed Architecture: Status & Remaining Work

Coordinating doc for the native-backed session-replay path: Flutter produces
masked rrweb and **forwards it to the native iOS/Android agents**, which upload
it through their existing SR pipeline (gzip / batch / offline / retry / endpoint)
and **own sampling + remote config**. Player = the existing NR1 session-replay
UI. See also `SESSION_REPLAY_DECISIONS.md`, `SESSION_REPLAY_MASKING.md`,
`SESSION_REPLAY_NATIVE_TEST_SETUP.md`, and — for the remaining error-mode work —
`SESSION_REPLAY_ERROR_MODE_DESIGN.md`.

Repos/branches (all unmerged, local only):
- Plugin: `newrelic-flutter-agent` @ `feature/session-replay`
- iOS agent: `newrelic-ios-agent` @ `feature/session-replay-flutter-ingest-v2` — worktree
  `../newrelic-ios-agent-sr-v2`, ported onto `origin/develop` `94ae898c` on 2026-09-28 (plugin dep pin `NewRelicAgent ~> 7.7.2`)
- Android agent: `newrelic-android-agent` @ `feature/session-replay-flutter-ingest-v2` — worktree
  `../newrelic-android-agent-sr-v2`, ported onto `origin/develop` `33321892` on 2026-09-28; published locally as `7.8.3-flutter-sr`
- The original `feature/session-replay-flutter-ingest` branches (based on June/July `develop`, 167/208 commits
  behind) are kept for reference; commit hashes in §1 refer to them. v2 equivalents: iOS `533e0dcc`/`ae369d2b`/
  `72e36bac`/`44893ae4`, Android `8811603a`/`dee21993`.

---

## 1. Current status

**Full mode — DONE and verified end-to-end on BOTH platforms**, committed.
- **iOS** (`accepted=true`, renders in NR1; native blank double-capture suppressed):
  plugin `650aeb7`/`a9e785c` (full-only gate)/`37c645a` (session-reset)/`6d4762f` (periodic snapshots);
  iOS agent `9dc0611e`/`836d5266` (full-only gate)/`95481934` (session-start notification).
- **Android** (`accepted=true` ×52; **115 SessionReplay events confirmed in NR**; native capture suppressed):
  plugin `677ba1f` (handlers)/`37c645a` (session-reset); Android agent `8ab5a834` (ingest/suppression/onSessionRestarted).

Done: **Phase 1** (full-only gate) · **Phase 2** (transport, config-gated capture, native-capture
suppression, session-reset callback — both platforms) · **Phase 3 prereq B** (adaptive periodic
FullSnapshots, `6d4762f`, 88 tests) · **Error mode, Dart-side buffer** (`5aacce4`; E2E on iOS
2026-07-14, **Android E2E pending**). Options and follow-ups (1b disk persistence, 1c native error
signal) are in `SESSION_REPLAY_ERROR_MODE_DESIGN.md`.

**Port to current `develop` (2026-09-28):** both agent branches re-applied as `-v2` (see Repos).
- iOS: builds; `SessionReplayHarvestEndToEndTests` + reporter tests 14/14 pass. The upload tail was
  restructured to fit upstream's new `encodeReplayPayload` (see §2).
- Android: compiles. Robolectric unit tests can't run locally: 442/447 fail with
  `NoClassDefFoundError: RoboCookieManager`, identically on untouched `develop` (Robolectric 4.9
  vs JDK 21). Needs a JDK-17 environment / CI to verify.

Cross-repo pair: the plugin commit needs the agent commit's symbols to link — **agent ships first**, then bump the plugin's `NewRelicAgent` podspec pin, then release the plugin. Guarded Dart calls no-op on older agents (`MissingPluginException` swallowed).

---

## 2. How the upload contract is handled (timestamps / isFirstChunk / rrweb version)

**Key principle: the native agent owns all upload attributes; Dart sends only the raw rrweb JSON array.**

On iOS, `SessionReplayReporter.uploadURL(...)` stamps everything (confirmed, lines ~298–305):

```
"isFirstChunk":          <manager sessionReplay.isFirstChunk>   // true on first batch of a session, then false
"rrweb.version":         "^2.0.0-alpha.17"                       // hardcoded native constant
"replay.firstTimestamp": <min timestamp from the events>
"replay.lastTimestamp":  <max timestamp from the events>
+ type=SessionReplay, app_id, protocol_version, timestamp, instrumentation.version, ...
```

Our ingest (`recordSessionReplayEvents`) extracts first/last timestamps from the
rrweb array (`timestampBounds`), uses the manager's `isFirstChunk`, gzips via the
shared `compressReplayPayload`, and feeds the shared `buildUpload(payload:…) → uploadURL`
tail. (On v2: upstream split `createReplayUpload` into `encodeReplayPayload` +
`createReplayUpload`; our helpers sit under that split without changing its behavior.)
That's why iOS "just worked": we inherit the exact upload contract in the agent.

**Implication for Android:** `SessionReplayReporter.reportSessionReplayData(byte[] bytes, Map attributes)`
requires the **caller** to supply `attributes` (the native caller
`SessionReplay.java:231` builds it before calling with `jsonArrayString.getBytes()`).
So Android ingest should be a **thin agent entry that owns attribute-building**
(mirroring iOS), NOT the plugin replicating the attributes map — `isFirstChunk`
state lives in the agent, and duplicating the contract in Dart/Kotlin is brittle.

**Caveat:** `rrweb.version` is the *native agent's* constant applied to *our*
Dart-produced rrweb. It renders today (our encoder is compatible), but it's a
coupling — if our encoder diverges, the tag becomes inaccurate (see §8).

---

## 3. Native error model (identical on both agents)

`OFF` / `ERROR` / `FULL`, chosen by the native agent from the remote config +
per-session sample seed (`determineRecordingMode` on iOS; `SessionReplayModeManager`
on Android). Sampling is **native-owned** — Flutter must NOT make its own sampling
decision; it reads the resolved `recordingMode`.

- `FULL` — continuous record + upload.
- `ERROR` — buffer a rolling window, upload only when an error occurs, then switch to FULL.
  - iOS: 15s circular buffer in `NRMASessionReplay` (`errorModeBufferDuration`, `fullSnapshotFrameIndices`, disk-persisted to `framesDirectory`); `onError → transitionToFullModeOnError`; `checkForPreviousSessionFiles` uploads a crashed session next launch.
  - Android: `SessionReplayStore` buffer; switches to FULL on `MobileCrash` / `MobileHandledException`; `CrashSessionReplayHandler` for crash persistence.

Defaults differ: iOS `sampling_rate` 100, Android 10; Android has two config
classes (`SessionReplayConfiguration` defaults mode `"default"`,
`MobileSessionReplayConfiguration` defaults `"custom"`).

---

## 4. Native agent surface — complete list

| Need | iOS (`newrelic-ios-agent`) | Android (`newrelic-android-agent`) |
|---|---|---|
| Ingest (attribute-owning entry) | ✅ `recordSessionReplayEvents(NSString)` | ✅ `SessionReplay.recordSessionReplayEvents(String)` (agent builds timestamps/isFirstChunk) |
| Config getter | ✅ `sessionReplayConfiguration` | ✅ `AgentConfiguration.getSessionReplayConfiguration()` — plugin wiring only |
| Native-capture suppression | ✅ `setSessionReplayExternalCaptureSource:` / `externalCaptureSource` | ✅ `setSessionReplayExternalCaptureSource` → `SessionReplay.setExternalCaptureSource` |
| Ingest gate decoupling | ✅ gate on config-derived recording mode (`!= off`) | ✅ gate on mode manager (`!= off`) |
| Session-reset signal | ✅ session-start notification | ✅ `onSessionRestarted` → plugin |
| Error-mode native buffer (Option 2) | ❌ not built — needs parallel rrweb buffer or refactor | ❌ not built — would join the working file |
| Native error signal to Dart (1c) | ❌ proposed | ❌ proposed |

**Summary (PoC): the full-mode surface and gate relaxation exist on both agents. The Dart buffer covers
error mode; native buffers are only needed if exact native parity is required.**

---

## 5. Error-mode decision (A / B / C)

Both agents have the ERROR gap; it's **worse on Android** (default sampling 10 +
error-lean config classes → Flutter-Android lands in ERROR mode more often).

- **A — full-only (recommended v1):** gate Flutter capture + ingest on `recordingMode == full`; treat `error` as off. One-line change each side. Semantically safe (never uploads unerrored sessions). Flutter SR silently won't record under error-mode configs until B exists.
- **B — proper error buffering:** the real fix (§6).
- **C — current state:** accept `error`+`full`, upload immediately. **Wrong** — uploads unerrored sessions, misrepresents config intent.

**Action:** switch iOS to **A** now (`recordingMode == full` in the Dart poll +
`determineRecordingMode == full` in the native ingest gate); do the same on
Android when wiring it. Then pursue B.

---

## 6. Option B design (error-mode buffering) — one design, two implementations

**Shared prerequisite (Dart, `session_replay.dart`): periodic FullSnapshots.**
Today we emit ONE FullSnapshot at capture start, then only incrementals. A rolling
error buffer is useless without a recent base — after pruning you'd have orphaned
incrementals. The tick loop must emit a fresh FullSnapshot every ~N seconds (≤ the
buffer window) and tag which emitted events are full snapshots. Platform-agnostic.

**iOS:** in `.error`, route external rrweb into `NRMASessionReplay`'s buffer instead
of `enqueueSessionReplayUpload`; reuse pruning / full-snapshot-window / disk
persistence / `onError → transitionToFullModeOnError` / `checkForPreviousSessionFiles`.
Open question: **can `SessionReplayFrame` carry externally-supplied rrweb** (with an
`isFullSnapshot` flag + timestamp)? If yes → small addition; if welded to native
screenshot capture → build a parallel external-rrweb buffer (more work).

**Android:** in `ERROR`, route into `SessionReplayStore` instead of
`reportSessionReplayData` (which uploads immediately); reuse the existing
`MobileCrash`/`MobileHandledException` → FULL trigger (**already fires on Flutter
errors**, since Dart `recordError` → `MobileHandledException`) + `CrashSessionReplayHandler`.

---

## 7. Correctness items (mostly Dart/plugin — verify before "done")

1. **Session reset → re-snapshot (important).** When the native session rolls over
   (background-timeout, 4-hour restart, `setUserId`) the agent starts a new replay
   session and resets `isFirstChunk`. Our Dart capture doesn't know — it keeps
   sending incrementals against the OLD snapshot, so the new session's replay is
   **orphaned/unrenderable** (first session fine, all later ones broken).
   - **DECISION (do this in Phase 2, via a callback):** there is **no existing**
     session-lifecycle notification to observe (iOS session start is internal only —
     `onSessionStart` / `sessionStartInitialization` / `handle4HourSessionRestart`;
     Android equivalent). Rather than build throwaway Dart `currentSessionId` polling
     (which leaves a sub-second race where a stray incremental could grab the
     `isFirstChunk=true` slot before the fresh FullSnapshot), **add a session-start
     notification/callback to both agents in Phase 2** (when we're already inside
     them), plugin observes it → Dart restarts capture in lockstep with the native
     `isFirstChunk` reset (no race). Polling was considered and skipped for that reason.
2. **`hasReplay` session attribute** (drives the UI replay indicator). iOS sets it in
   `sessionReplayStart`, which still runs under suppression → ✅ iOS. **Verify Android**
   sets it when Flutter drives SR (native capture suppressed).
3. **Flush on background/terminate.** The last in-flight Dart batch should flush on
   app background or it's lost. Dart-side (lifecycle observer → flush). No agent change.
4. **Mid-session config → off.** If remote config disables SR mid-session, Dart keeps
   capturing (native gate correctly drops the events, so it's safe, just wasteful).
   Minor Dart optimization (stop capture on config change). No agent change.
5. **First chunk must start with Meta — FIXED in the plugin (2026-09-28, uncommitted).** The
   player rejects a chunk whose first event isn't Meta ("First event didn't include meta"); iOS
   fixed the native equivalent in NR-601844. Our full-mode batching let a touch captured before
   the first tick lead the chunk (a test reproduced it). Fix: `_srAwaitingMeta` drops events
   before a capture run's first Meta in full mode; the error buffer already guarded this.
   3 tests in `error_mode_io_test.dart`.
6. **Sampling seed read too early (iOS).** `isSessionReplaySampled` is `seed <= rate` and the seed
   is 0 until `makeSampleSeeds` runs in `sessionStartInitialization`. Native's own
   `sessionReplayStart` runs after that, so the likely trigger for the wrong-FULL result we saw
   is **our config getter being polled before session init**. Fix mainly on our side (getter
   ensures seeds exist); an upstream guard is optional hardening.

---

## 8. Nice-to-haves (not blockers)

- **Map `custom_masking_rules`** — the config getter exposes them; we don't map them
  yet. Server-side custom masking won't be honored until mapped (Dart + a getter field).
- **Decouple `rrweb.version`** — today we borrow the native constant `^2.0.0-alpha.17`.
  If our encoder diverges, the ingest API should accept a version from Dart so the tag
  is truthful. Small agent param, eventually.

---

## 9. Open questions for the agent teams

- **iOS:** can `SessionReplayFrame` represent an externally-supplied rrweb frame?
  (Decides B: small addition vs a parallel buffer.)
- **Android:** for ingest, add an attribute-owning entry mirroring iOS (preferred) vs
  the plugin calling `reportSessionReplayData` directly? Add a capture-suppression flag
  mirroring iOS `externalCaptureSource`. Does `hasReplay` get set under external capture?
- **Both:** ~~is a session-change push signal warranted vs polling?~~ **DECIDED** —
  add a session-start callback to both agents in Phase 2 (no existing notification to
  observe; polling skipped to avoid the isFirstChunk race). (§7.1)
- **Both — error mode:** would you accept a native→plugin "error happened" signal (1c), so errors
  raised on the native side also flush the Dart buffer? (Both agents already switch to FULL
  natively on Flutter errors; this is the reverse direction.)
- **Both — NEW gap (found 2026-09-17):** native-capture suppression
  (`externalCaptureSource` / `setSessionReplayExternalCaptureSource`) is a
  single global, process-lifetime switch, not scoped to "a Flutter view is
  currently on screen." See §11.
- **Both — hybrid apps, Option C (PoC-proven 2026-09-29, §11):** would you accept making
  `externalCaptureSource` bidirectional (true = upload native's segment + stop; false =
  restart native capture in the config-derived mode, never changing the mode)? iOS also:
  keep `handleSessionReplayConfigurationUpdate`'s re-start from resuming native capture on
  a Flutter screen.
- **Android — background drops native's last segment (found 2026-09-29, §11):** frames
  native captured before the app went to the background were never uploaded (iOS uploads
  them at `didEnterBackground`). Is the working file cleared on background before it's
  harvested? Likely affects native-only apps too.
- **Android — regression (not Flutter-specific):** `PayloadController` only creates the SR
  reporter at startup when SR is already enabled in the persisted config (`68a4d31b`), so
  the first launch after install uploads no replay at all. Create it when `/connect`
  enables SR?

---

## 10. Next actions (suggested order)

1. ✅ **Phase 1 — iOS full-only gate.** Done (`a9e785c`/`836d5266`).
2. ✅ **Phase 2 — Android parity + session-reset callback.** Done + verified both platforms
   (Android agent `8ab5a834`, plugin `677ba1f`, session-reset `37c645a`/`95481934`).
3. ✅ **Phase 3 prereq B — adaptive periodic FullSnapshots.** Done (`6d4762f`, 88 tests).
4. ✅ **Error-mode buffering (Dart-side)** — built in the PoC. `SessionReplayErrorBuffer`
   (`lib/src/session_replay/error_buffer.dart`) + `_SrUploadMode` state machine + `recordError` flush
   hook in `newrelic_mobile_io.dart`; `FrameProcessor` forced fulls carry a Meta in error mode; native
   ingest gates relaxed to `!= off` (iOS `NewRelicAgentInternal.m`, Android `SessionReplay.java`).
   **E2E on iOS 2026-07-14** (buffered → flushed on error → accepted, renderable first chunk).
   **Android E2E pending** (staging config `sampling_rate=0` + `error_sampling_rate=1.0`). Follow-ups
   1b/1c: see `SESSION_REPLAY_ERROR_MODE_DESIGN.md`.
4a. ✅ **Agent branches ported to current `develop`** (2026-09-28) — see §1 and Repos. Example app
   switched to the v2 worktrees (`SESSION_REPLAY_NATIVE_TEST_SETUP.md`).
4b. ✅ **Meta-first fix** (§7.5). 107 SR tests green.
4c. ✅ **Hybrid-app Option C PoC** (2026-09-29) — native↔Flutter capture handoff with real
   native screens, then **automatic** (Flutter lifecycle + app state), player-verified on
   both platforms (§11). Next: raise the required agent changes (bidirectional
   `externalCaptureSource`, config-derived resume, no self-start while Flutter shows) with
   the agent teams, and bring Option A's multi-stream needs to the WebView DACI.
4d. **Report the Android reporter regression** (`68a4d31b`: no SR uploads on the first launch
   after install, native included — §11) to the Android agent team.
5. **DEFERRED — config poll → push callback + test-harness fix.** `startAgent`'s SR config poll
   (`_initSessionReplayFromNativeConfig`) landed `getSessionReplayConfiguration` in the shared
   `methodCalLogs` (commit `650aeb7`), turning **14 `"agent should start"` tests red** (regression, since
   `650aeb7`). Real root cause is the fragile shared-singleton/no-`fakeAsync` test harness. Cheap fix:
   harden `tearDown` (cancel SR timer + reset) so SR resolution can't leak into later tests — greens the
   14 with no native work. Nicer/bigger follow-up: replace the poll with a native→Dart "config resolved"
   push (SR starts ~1s post-connect vs up to 30s) — scoped + adversarially reviewed, but still needs the
   harness fix and must avoid a no-retry latch-off + cold-start double-fire. (memory: `sr-config-push-callback`.)
6. **Before PRs:** reverse the local test scaffolding per `SESSION_REPLAY_NATIVE_TEST_SETUP.md`,
   and clean up the pre-existing invalid attribute `"Flutter Agent Version"` (spaces →
   `nr.invalidAttributeCount:1` on every event).

---

## 11. Newly discovered gap — hybrid / add-to-app apps

**Not previously considered anywhere in these docs** — everything above
assumes Flutter owns the entire app UI. Verified against source
(`SessionReplayManager.swift:47-126`, iOS): `externalCaptureSource` is one
boolean on the single agent-wide `SessionReplayManager` instance
(`NewRelicAgentInternal.m:395`). Its `didSet` tears native capture down via
`stop()` if running, and its `start()` guard (`guard !externalCaptureSource
else { return }`) prevents native capture from ever starting again — both
unconditional, for the life of the process. There is no per-screen/per-view
scoping. Android's `SessionReplay.java` guards in `initialize()`/
`startRecording()` are described the same way in
`SESSION_REPLAY_NATIVE_TEST_SETUP.md` (same shape, not independently
re-verified in source here).

**Consequence:** Flutter's plugin calls `setSessionReplayExternalCaptureSource(true)`
once, at `startAgent()` — which fires as soon as the Flutter engine
initializes, whether Flutter is the whole app or just one embedded module in
a native "add-to-app" navigation stack. Two blind spots result:

1. **Native-only screens in a hybrid app get zero session replay from either
   side.** Native capture is off globally (the switch above). Flutter capture
   can't cover for it — the Dart render walker only walks the tree of a
   mounted Flutter engine; it has no visibility into a sibling native
   `UIViewController`/Activity screen that isn't hosting Flutter at all.
2. **Native content embedded *inside* a Flutter screen** (PlatformViews —
   maps, webviews, ads) **is also missing**, for the opposite reason — see
   `SESSION_REPLAY_DECISIONS.md` §G3 (now updated with this finding plus a
   proposed native-rasterization fix).

**Both are the same class of problem — an opaque region needs independently-captured
content composited into it — just in opposite directions.**

**The two gaps are asymmetric in detectability — important for scoping any fix.**
Gap 2 (PlatformView-in-Flutter) is detectable **today, precisely, in pure Dart**:
whenever the walker visits a `RenderAndroidView`/`RenderUiKitView` node, that *is*
the fact "a PlatformView is embedded here" — no heuristics, no timing race, it's a
synchronous property of the tree `ThingyRegistry.classify()` already inspects (it
just has no mapper for it yet). Gap 1 (hybrid navigation) is the opposite: **Dart
has no visibility at all** into whether a native screen has replaced the Flutter
one. `NewRelicNavigationObserver` (`lib/newrelic_navigation_observer.dart`) is a
`RouteObserver` on Flutter's own `Navigator` — it only sees pushes/pops *among
Flutter routes*; when the host app dismisses the `FlutterViewController`/
`FlutterActivity` entirely and shows native content instead, nothing in the Dart
tree changes or fires, because there's no Flutter tree representing "native is
showing now." Any fix for Gap 1 needs a signal that originates on the native side.

**Found 2026-09-21: real internal prior art.** AppExp's
[\[DACI\] Mobile SR — WebView Support Approach](https://newrelic.atlassian.net/wiki/spaces/APPEXP/pages/5587108409/DACI+Mobile+SR+WebView+Support+Approach)
is deciding this exact problem for WebViews-in-native-SR — same wire format, same player,
same team. Their proposed (pending approval, last edited 2026-06-01) direction, **"player-side
stitching,"** has the agent emit two independent streams linked by a shared `slotId`, and the
player joins them at view time. They rejected **"agent-side stitching"** (merging on-device) for
the same ID-collision and per-session-cost reasons we reached independently. Their third option,
**"API-side stitching,"** has the Blob API join streams at retrieval time.

**Open — not yet decided (full write-up on the Confluence Open Decisions page):**
- **Option A (recommended) — align with the DACI's player-side stitching.** Native gains a
  pluggable recognizer (detects a Flutter-hosting view, as theirs would detect a WebView) plus a
  generic slot/placeholder node; Flutter tags its stream with the matching slot id; the player
  joins them. The global suppression switch goes away: native keeps walking every other view.
  **Next step:** get both Flutter cases in front of the DACI's driver and approvers while
  implementation details are open. The DACI defers "slotId generation, bridge layering, mapper
  internals," so whether the mechanism is generic or WebView-only is still unsettled. A
  WebView-only version won't cover Flutter.
  - Perf cost to measure: native's walker keeps running even for a pure-Flutter app (to emit one
    near-full-screen placeholder), where today it's fully off.
- **Option B (fallback) — keep suppression global, document the limitation:** not safe for
  add-to-app/hybrid deployments until A lands.
- Also ask about **API-side stitching** for our case.
- **Option C — hand capture between native and Flutter as the user navigates (Gap 1
  only). PROVEN IN THE POC on both platforms, player-verified (2026-09-29).** Instead of
  a one-way global switch, native capture runs while a native-only screen is showing
  and Flutter capture runs while a Flutter screen is showing, within one session. Does
  **not** address Gap 2 (PlatformViews-in-Flutter): that's simultaneous partial-screen
  content, which only compositing (Option A) can solve. Self-contained per agent; no
  DACI dependency.

  **What was run** (plugin `feature/session-replay` + the `-v2` agent worktrees, staging,
  iPhone 16 sim + Pixel 8 emulator; driven by an autorun PoC screen in the example app):

  | Run | What it tested | Session | Result |
  | --- | --- | --- | --- |
  | Step 0, no resync | Existing public APIs (`externalCaptureSource=false` → `recordReplay()` → `pauseReplay()` → `true`) mid-session, no native screen | iOS `92195609-39A3-4C26-97D7-C15B044B5905` | Same session throughout. Native restarted and uploaded, but **the replay went blank at the handoff (~14s) and never recovered** |
  | Step 0 + resync | Same, plus a fresh Flutter Meta + FullSnapshot after native stops | iOS `6EFDAA40-CD42-4B5D-9250-7846AACFA0B3` | **Recovered exactly at the resync (~23s)** |
  | Step 1 | Real native screen (UIKit VC / Android `Activity`, no Flutter) presented over Flutter, two round trips, patched agents (below) | iOS `4F6A10A8-4BD3-4FE3-A366-EB1288F5A4B8`, Android `45402127-3d34-4b20-b027-02d9be2459e2` | **Works on both**: Flutter → native screen (ticks counting) → Flutter → native → Flutter |

  **Why the unmitigated version breaks:** native's segment leads with its own Meta +
  FullSnapshot, which replaces the player's DOM. Later Flutter incrementals reference
  nodes that no longer exist, so the player ignores them until Flutter sends a new base.
  **So every handoff back to Flutter must start with a fresh Flutter Meta + FullSnapshot.**
  (In the Step 0 runs native was snapshotting the opaque Flutter surface, so its own
  segment was blank; with a real native screen it renders correctly.)

  **What Option C needs from each agent** (all verified by the Step 1 run; implemented as
  test-only patches in the `-v2` worktrees, iOS `d7a18e05`, Android `7bf8f362`, marked
  DO NOT MERGE):
  1. **A bidirectional `externalCaptureSource`.** `true` = upload native's pending segment
     immediately, then stop native capture. `false` = restart native capture in the
     current recording mode. **The recording mode must never change**, because it also
     gates Flutter's ingest.
  2. **iOS: resume in the config-derived mode** (`determineRecordingMode`), the same
     source as the ingest gate. The manager's own `sessionReplayMode` stays `.off` until
     the first harvest connect (~1 min after launch), so resuming from it silently does
     nothing.
  3. **Plugin/Dart: suspend Flutter capture while native is showing, resume with a fresh
     base.** Plugin `dc8975e` (`debugSuspend/Resume/ResyncSessionReplayCapture`). The
     order that worked: suspend Flutter → present native screen → native capture on →
     native screen closes → native capture off (agent uploads its segment) → resume
     Flutter. Native capture only starts once the native screen is showing, so its first
     frame isn't of the Flutter surface.

  **Why the existing public APIs don't work** (`NewRelic.recordReplay()`/`pauseReplay()`):
  - iOS: `externalCaptureSource=false` alone never restarts capture. `recordReplay()`
    does restart it, but forces FULL regardless of sampling.
  - Android: `recordReplay()`'s FULL branch is an intentional no-op (never re-enters
    `startRecording()`), and **`pauseReplay()` sets the shared mode to OFF, which drops
    every Flutter upload for the rest of the session** (observed).

  **Platform facts found along the way:**
  - **Android native capture is draw-triggered** (`ViewTreeObserver.OnDrawListener`), so
    it never captures a Flutter screen (Flutter's rendering doesn't trigger a view-tree
    draw; zero draws in 10s), but captures native screens normally. That's all Option C
    needs.
  - iOS native capture is timer-triggered (1 s) and walks the window, so on a Flutter
    screen it captures the opaque surface: it must never run while Flutter is showing.
  - iOS re-runs `sessionReplayStart` on every harvest connect
    (`NRMAHarvester.handleSessionReplayConfigurationUpdate`). Harmless while suppressed,
    but a real toggle must make sure this can't start native capture on a Flutter screen.
  - **Upstream Android regression (not Flutter-specific):** `PayloadController` only
    creates the SR reporter at agent startup, and only if SR is already enabled in the
    persisted config (`68a4d31b`, 2026-09-03, R8 tree-shaking). On the first launch
    after install, `/connect` enables SR but the reporter is never created, so **no
    replay uploads at all, native included** ("SessionReplayDataReporter not
    initialized" ×17 in the PoC). Report to the Android agent team.

  **Automatic detection — probe + Phase 2 (2026-09-29, player-verified on both
  platforms).** Every handoff above was triggered by the test. To see whether it can be
  automatic, a probe screen (example app, uncommitted) first *observed* each hybrid shape,
  then Phase 2 drove Option C from the result.

  *Signal:* the Flutter engine's own lifecycle (`WidgetsBindingObserver`) plus app state.
  "Flutter `paused` while the app is still in the foreground" means a native screen is on
  top; "`paused` with the app in the background" is a session boundary. App state comes
  from the plugin: iOS `UIApplication.applicationState`; Android the plugin's own
  synchronous started-activity count (the agent's `ApplicationStateMonitor` updates on an
  executor and can lag Flutter's lifecycle).

  *Probe (observation only):*

  | Scenario | iOS Flutter lifecycle | Android Flutter lifecycle | Detectable? |
  | --- | --- | --- | --- |
  | S1 full-screen native over Flutter | → `paused`, app active | → `paused`, app foreground | ✅ both |
  | S2 partial native (page sheet / dialog Activity) | **no change** (stays `resumed`) | only `inactive` | ❌ iOS, ⚠️ Android (`inactive` is also transient on every transition and system dialogs) |
  | S3 PlatformView in a Flutter screen | no change | no change | ❌ by lifecycle; visible in Flutter's render tree instead |
  | S4 embedded Flutter (2nd engine, half screen) | main → `paused`, embedded → `resumed` | same | ⚠️ "some Flutter is showing", not how much |
  | S5 app backgrounded | → `paused` + app-state change | → `paused` + all activities stopped | ✅ distinguishable from S1 |

  Timing: iOS goes `paused` ~1 ms after the native screen's `viewDidAppear`; Android goes
  `inactive` at `MainActivity` pause and `paused` ~130 ms later at stop.

  *Phase 2 (automatic handoff):* plugin (uncommitted) `debugEnableHybridAutoHandoff` —
  on `paused` + foreground: suspend Flutter capture → `externalCaptureSource=false`; on
  `resumed`: `externalCaptureSource=true` (agent uploads native's segment) → resume Flutter
  with a fresh base. Probe re-run with it on, plus **S6: app backgrounded while a native
  screen is showing**. Runs: iOS 14:24:06, Android 14:29:45 (staging; screen recordings
  kept locally).

  | Scenario | Decision (both platforms) | Player |
  | --- | --- | --- |
  | S1 | handoff to native and back | **native screen now recorded automatically** |
  | S2 / S3 | no trigger (correct) | overlay missing / PlatformView blank box, as before |
  | S4 | handoff (main screen covered) | native half recorded; **embedded Flutter half invisible** (iOS: whole screen shows the native background; Android: half white) |
  | S6 | handoff before background, back after dismiss | **new session opens on the native screen**, then Flutter |
  | S5 | "background → no handoff" (correct) | new session, Flutter throughout |

  Findings from Phase 2:
  - **Background/foreground always starts a new session, on both platforms.** iOS:
    `applicationDidEnterBackground` → `sessionReplayEndSession`,
    `applicationWillEnterForeground` → `sessionStartInitialization` (new session id, no
    grace period). The new session rendered correctly: first player confirmation of the
    session-reset re-snapshot (§7.1).
  - **S6 works without extra logic:** the flag stays "native" across the background, so
    native restarts itself in the new session (its first chunk has `isFirstChunk=true`),
    and Flutter's session-reset handler is a no-op while Flutter is suspended.
  - **Android loses native's pre-background segment.** In S6, native's frames from before
    the background were never uploaded (iOS uploads them at `didEnterBackground`).
    Suspected cause: Android clears the SR working file on background; not
    code-verified. Likely affects native-only apps too.
  - **Embedded Flutter has no capture at all:** the second engine is a separate Dart
    isolate, and native sees its surface as opaque.

  **Who owns the switch:** the plugin. It's the only component that knows both whether
  Flutter is visible and how to call the agent, and it keeps the core agent
  Flutter-agnostic. The agent owns recording mode, sampling, session and upload, plus the
  bidirectional flag, and must never start native capture on its own while the flag says
  Flutter (the iOS harvester's re-start on every connect is the risk).

  **What Option C covers:**

  | Hybrid shape | Detected automatically | Handled by |
  | --- | --- | --- |
  | Full-screen native ↔ Flutter | ✅ | **Option C** (proven, automatic) |
  | Partial native over Flutter | ❌ iOS / ⚠️ Android | Option A, or accept the gap |
  | PlatformView in Flutter | render tree only | Option A |
  | Embedded Flutter in a native screen | ⚠️ | Option A + per-engine capture |
  | Background / foreground | ✅ | Session reset (already works) |

  **Still open for Option C:** Android's lost pre-background segment; the cost of a full
  Flutter resync on every return; the short blind window at each handoff; sparser Android
  Flutter uploads after resume (pre-existing, no visible effect).

  **Option A vs Option C, for Gap 1:**

  | | Option A (slot stitching) | Option C (capture handoff) |
  | --- | --- | --- |
  | Status | Design only | **Proven in the PoC, automatic, both platforms** |
  | Also fixes Gap 2 (PlatformViews) and partial/embedded shapes | Yes | No |
  | Needs the DACI / player changes | Yes | No |
  | Cost at each native↔Flutter switch | None | Full Flutter resync |
  | Detection signal | Built into the recognizer | Flutter lifecycle + app state (proven) |
  | Agent-team work | Recognizer + placeholder node + per-stream upload + player | Bidirectional flag + mode-correct resume |

  **Option A's transport, if pursued.** Still **one session**, but two (or more) streams
  at once: native's recording of the native screen and Flutter's of its region, linked by
  a slot id. No new transport is needed — the native uploader and
  `recordSessionReplayEvents` path still apply — but:
  1. Each upload must say which stream it belongs to (e.g.
     `recordSessionReplayEvents(eventsJSON, slotId:)`); today native and Flutter chunks
     carry identical attributes.
  2. `isFirstChunk` must be tracked per stream. It's one flag per session on both agents
     today, which only works for Option C because one side records at a time and every
     handoff starts with a fresh base.
  3. Node ids stay separate per stream (the reason not to merge on-device); the player
     aligns timelines and handles a slot with no stream.
  4. One stream per Flutter engine, which needs capture per engine (embedded Flutter).
  5. Error mode must flush all streams together.
  The hard part is the player and backend accepting and joining several streams per
  session. These are exactly the details the WebView DACI left out of scope; a generic
  (any-stream) design would let Flutter reuse it with only a `slotId` on the ingest call.

  Option C is a proven near-term fix for the most common hybrid shape that doesn't wait on
  the DACI; Option A is still the only route to PlatformViews, partial overlays and
  embedded Flutter. They aren't exclusive.
