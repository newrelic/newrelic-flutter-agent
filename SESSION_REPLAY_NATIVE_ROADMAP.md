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
- **Option C (new, 2026-09-29) — dynamically toggle capture source, for Gap 1 only.**
  Instead of a global one-way switch, let the plugin flip `externalCaptureSource`
  back and forth as the app moves between native-only and Flutter screens, so
  native capture resumes for native-only screens instead of staying off for the
  rest of the process. **Does not apply to Gap 2** (PlatformView-in-Flutter) —
  that's simultaneous partial-screen content, not sequential whole-screen
  navigation, and toggling can't composite two things shown at once. Scoped
  narrower than Option A on purpose; a self-contained per-agent alternative that
  doesn't need the DACI's mechanism or cross-team alignment to land.

  **Same session, not two.** Toggling doesn't touch session identity
  (background-timeout / 4-hour restart / `setUserId` are the only rollover
  triggers) — a native → Flutter → native sequence stays one session, with
  content produced by different sides at different times within it.

  **Doesn't work today — verified in source (2026-09-29):**
  - iOS (`SessionReplayManager.swift:47`): `externalCaptureSource`'s `didSet`
    only acts on `true` (`stop()` if running). Setting it back to `false` does
    nothing by itself — nothing re-invokes `start()`. The only public path to
    resume is `manualRecordReplay()` (backing `NewRelic.recordReplay()`), which
    forces `.full` regardless of the session's actual sampled mode.
  - Android (`SessionReplay.java:92`): `setExternalCaptureSource` just sets a
    raw `AtomicBoolean`, no side effects at all — doesn't even stop capture
    immediately when flipped `true` mid-session (only checked at
    `initialize()`/`startRecording()`), unlike iOS's proactive `didSet`.
  - `NewRelic.recordReplay()`/`pauseReplay()` already exist as public APIs on
    both platforms, but they're a different feature (a developer manually
    forcing replay on/off for the whole session) with real side effects for our
    purpose: force `.full` (ignoring sampling), and on Android trigger an
    immediate harvest + clear the working file. Repurposing them means
    accepting those side effects, not a clean "resume in whatever mode was
    already active."
  - **Conclusion: making the switch actually bidirectional needs new agent-side
    work on both platforms** — this isn't something the plugin can do today by
    calling existing APIs differently.

  **Step 0 PoC actually run (2026-09-29) — plugin wiring + instrumented `-v2`
  agent worktrees, iPhone 16 sim + Pixel 8 emulator, staging.** Added
  `debugSetSessionReplayExternalCaptureSource`/`debugRecordReplay`/
  `debugPauseReplay` to the plugin (Dart + both native handlers) and an
  autorun PoC screen in the example app that calls, mid-session: suppress OFF
  → `recordReplay()` → (10s of visible content changes) → `pauseReplay()` →
  suppress back ON. Also added temporary `NSLog`/`Log.e` markers directly in
  each `-v2` agent worktree (native capture start/tick/harvest — see the
  worktrees' own diffs; not part of any real PR) since `NRLOG_AGENT_DEBUG`
  output is throttled after repeated relaunches (the documented gotcha) and
  the goal was to see past that, not to ship these markers.
  - **Confirmed on both platforms: the session id never changed** across all
    four calls — "same session, not two" is no longer just a design claim.
  - **iOS: the toggle sequence actually works, by accident.**
    `manualRecordReplay()` unconditionally calls `start()` (its only guards
    are `externalCaptureSource` and `isRunning()`, not the recording mode),
    so once `externalCaptureSource` was flipped `false`, `recordReplay()`
    genuinely restarted native's own capture timer: 10 `sessionReplayTick`s
    fired (one per second), each calling `sessionReplay.takeFrame()` against
    the real (opaque, Flutter-hosting) window. `pauseReplay()`'s explicit
    `harvest()` call then produced a real native-own-capture upload — 2
    frames, `isFirstChunk=false` (correctly reading the *shared*
    `sessionReplay.isFirstChunk` state Flutter's own uploads had already
    advanced) — and a real HTTP POST to `.../mobile/blobs` went out
    (confirmed via os_log network events, ~2ms after the enqueue log),
    interleaved with Flutter's own uploads continuing throughout on their
    normal ~1s cadence, no crash.
  - **Android: the same sequence does NOT resume native capture — a second,
    independent gap, not just "no side effects on the flag."**
    `AndroidAgentImpl.recordReplay()` branches on the *current
    `SessionReplayMode`*, and its `case FULL:` branch is a documented
    intentional no-op ("Already in FULL mode, idempotent success") that never
    calls `SessionReplay.startRecording()` again. Since Flutter's own ingest
    already has the session in `FULL` by the time our PoC runs,
    `recordReplay()` returns `true` but never re-enters `startRecording()` —
    so it can't pick up a just-flipped `externalCaptureSource`, regardless of
    the flag's own lack of side effects. Confirmed empirically: on iOS the
    `start() proceeding` / `sessionReplayTick` / `NATIVE-OWN-CAPTURE upload`
    markers all fired; on Android, after the same sequence, only the
    Flutter-bridge markers fired — no second `startRecording()` call, no
    `onFrameTaken`, no native-own-capture upload.
  - **Checked in the NR1 player (2026-09-29) — it breaks, as predicted.**
    Session `92195609-39A3-4C26-97D7-C15B044B5905` plays for 31 seconds total
    but goes blank after ~second 14 and never recovers, even though Flutter
    kept forwarding real content (and uploading it — confirmed via the
    `FLUTTER-BRIDGE upload` markers) for the rest of the session. ~Second 14
    lines up with when native's own capture actually started ticking after
    `recordReplay()` (a few seconds before its harvest went out at
    `pauseReplay()`). No forced Meta+FullSnapshot resync was implemented for
    this PoC (deliberately — this run tests the unmitigated worst case), so
    this is exactly the id-collision/no-resync failure predicted below, now
    confirmed empirically rather than just reasoned about: **naively
    interleaving a native-own-capture chunk into a Flutter-forwarded stream,
    with no coordinating resync, breaks the replay from that point on.** This
    doesn't kill Option C — it confirms the "forced resync at every handoff"
    requirement below is load-bearing, not optional, and that requirement is
    untested (a follow-up PoC run with the resync actually implemented is the
    natural next step before any further Option C investment).

  **If that work were done, requirements + risks:**
  - **Forced resync at every handoff.** Native's view-tree ids and Flutter's
    rrweb ids are independent id spaces; resuming and incrementally diffing
    against whichever side was showing before would let ids collide. Fix:
    force a fresh Meta+FullSnapshot on the side coming on (same mechanism as
    session-reset today) and flush the other side's pending batch first. Not a
    blocker, just a requirement — and it means every toggle is a hard resync,
    not a cheap diff, unlike Option A where neither side's tree ever needs to
    resync because of the other's presence.
  - **Cost if the app bounces between native/Flutter frequently** (e.g. a tab
    bar alternating screen types) — a full resync per switch, materially more
    expensive than Option A's steady-state incrementals.
  - **A short blind window at the handoff** — stopping one side and starting
    the other isn't atomic. Bounded, likely comparable to existing 1fps
    sampling gaps.
  - **Detection signal — the real open question, spectrum from cheap to robust:**
    1. *Explicit host-app API* (cheapest): ask the customer to call something
       like `NewrelicMobile.instance.setFlutterForeground(bool)` on every
       transition themselves. Zero detection engineering, but pushes
       correctness onto every hybrid-app customer, instrumented per
       transition — exactly the kind of silent, easy-to-miss failure mode
       already flagged as the worst case (no crash, just wrong/missing
       replay).
    2. *Android `ActivityLifecycleCallbacks` instanceof-check* (native platform
       code in this repo, not the agent): at `onActivityResumed`, check whether
       the foreground `Activity` is `FlutterActivity`/`FlutterFragmentActivity`.
       Cheap, no agent-team dependency — but only catches the full-screen
       `FlutterActivity` pattern; a `FlutterFragment` embedded non-full-screen
       inside a native `Activity` isn't caught by this at all. No equivalent on
       iOS without the host app forwarding its `FlutterViewController`'s
       `viewDidAppear`/`viewWillDisappear` to the plugin — needs host
       cooperation many add-to-app integrations won't naturally provide.
    3. *Reuse Option A's recognizer* (most robust, and not wasted work even if
       Option A is chosen instead): the native agent's own view-walker already
       inspects the real window/view hierarchy every capture tick (that's how
       it decides what to capture) — it implicitly already knows whether a
       Flutter-hosting view is currently attached to the visible window. If
       Option A's recognizer gets built to emit a placeholder node, the exact
       same recognizer could also fire a native→plugin callback
       ("Flutter view attached/detached") for Option C to consume — same
       primitive, two different uses (spatial compositing vs. temporal
       handoff). Means Option A's foundational agent work isn't wasted even if
       C is what actually ships for Gap 1.

  **Comparison for Gap 1 only:**

  | | Option A | Option C |
  | --- | --- | --- |
  | Also fixes Gap 2 (PlatformViews)? | Yes | No |
  | Needs the DACI / cross-team alignment | Yes | No (self-contained per agent) |
  | Steady-state resync cost | None (never resyncs due to the other side) | Full resync every handoff |
  | Detection signal | Built into the recognizer (native always walks) | Needs a signal (spectrum above); weakest option pushes it onto customers |
  | Agent-team work | New recognizer + placeholder node type + player changes | Make the existing switch bidirectional + mode-correct on both platforms |

  **Proposed as a POC experiment, not yet run.** The mechanics (does a
  same-session stream that mixes native-produced and Flutter-produced rrweb,
  with a forced resync in between, actually survive the NR1/headless player)
  are testable now, without waiting on a detection signal or agent-team
  buy-in:
  - **Step 0 (cheapest, plugin-only, no real native screen):** wire two new
    MethodChannel cases — a dynamic `setSessionReplayExternalCaptureSource`
    call (today only called once, `true`, at `startAgent`) and
    `NewRelic.recordReplay()` (not exposed at all yet) — behind a debug button
    in the example app. Tap it mid-session: `setSessionReplayExternalCaptureSource(false)`
    then `recordReplay()`. Native will walk the Flutter view itself (still all
    that's on screen, so frames are blank/opaque — that's fine, this step
    isn't testing content quality). Observe: does the session stay one
    session in NR, does the player accept the mixed-origin stream without
    breaking (watch specifically for the "First event didn't include meta"
    class of rejection, since native's resumed segment needs its own Meta+Full
    lead-in the same way our own Meta-first fix required for Flutter's
    batching), does `hasReplay`/`isFirstChunk` stay sane across the handoff.
  - **Step 1 (real boundary, plugin-native code, no agent-team dependency):**
    add a plugin-native (Swift/Kotlin in this repo's `ios/newrelic_mobile` /
    `android/...`) full-screen native view — plain UIKit/Android widgets, no
    Flutter — presented from a button in the example app, dismissible back to
    Flutter. Wire the same toggle sequence around present/dismiss (plus
    stopping/restarting *Flutter's own* capture loop symmetrically — Flutter
    shouldn't keep walking its tree while a native-only screen covers it).
    This exercises the actual scenario end-to-end, still hand-triggered (not
    testing detection), and would be the first real signal on whether the
    segmented-session idea is viable at all before investing in a detection
    mechanism.
  - **Not validated by either step:** the detection question itself (§ above)
    — both steps hand-trigger the switch via a button.
