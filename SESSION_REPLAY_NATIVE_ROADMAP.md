# Session Replay — Native-Backed Architecture: Status & Remaining Work

Coordinating doc for the native-backed session-replay path: Flutter produces
masked rrweb and **forwards it to the native iOS/Android agents**, which upload
it through their existing SR pipeline (gzip / batch / offline / retry / endpoint)
and **own sampling + remote config**. Player = the existing NR1 session-replay
UI. See also `SESSION_REPLAY_DECISIONS.md`, `SESSION_REPLAY_MASKING.md`,
`SESSION_REPLAY_NATIVE_TEST_SETUP.md`, and — for the remaining error-mode work —
`SESSION_REPLAY_ERROR_MODE_DESIGN.md`.

Repos/branches:
- Plugin: `newrelic-flutter-agent` @ `feature/session-replay`
- iOS agent: `newrelic-ios-agent` @ `feature/session-replay-flutter-ingest` (dep pin `NewRelicAgent ~> 7.7.2`)
- Android agent: `newrelic-android-agent` @ `feature/session-replay-flutter-ingest` (branched from `develop`; agent version 7.7.7)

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
FullSnapshots, `6d4762f`, 88 tests). **Remaining: error-mode buffering** — scoped in
`SESSION_REPLAY_ERROR_MODE_DESIGN.md`; the **Dart-side buffer is recommended** (self-contained: a
rolling Dart buffer + flush-on-error + a one-line native gate revert per agent — no cross-team
native buffer needed).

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
rrweb array (`timestampBounds`), uses the manager's `isFirstChunk`, and feeds the
shared `buildUpload → uploadURL` tail (refactored out of `createReplayUpload`).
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
| Ingest (attribute-owning entry) | ✅ `recordSessionReplayEvents(NSString)` | ❌ **ADD** thin entry mirroring iOS (owns timestamps/isFirstChunk/version) |
| Config getter | ✅ `sessionReplayConfiguration` | ✅ `AgentConfiguration.getSessionReplayConfiguration()` — plugin wiring only |
| Native-capture suppression | ✅ `setSessionReplayExternalCaptureSource:` / `externalCaptureSource` | ❌ **ADD** flag mirroring iOS (capture is `ActivityLifecycleCallbacks` + view-walk → blank for Flutter) |
| Ingest gate decoupling | ✅ gate on config-derived recording mode, not the native capture-loop state | ❌ **ADD** with the ingest entry |
| **Error-mode buffering (B)** | ❌ eventually — route external rrweb into `NRMASessionReplay` buffer + reuse `onError`/persist | ❌ eventually — route into `SessionReplayStore` + reuse `CrashSessionReplayHandler` |

**Summary: iOS is done except B. Android needs ingest + suppression (+ gate decoupling), then B on both.**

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

---

## 10. Next actions (suggested order)

1. ✅ **Phase 1 — iOS full-only gate.** Done (`a9e785c`/`836d5266`).
2. ✅ **Phase 2 — Android parity + session-reset callback.** Done + verified both platforms
   (Android agent `8ab5a834`, plugin `677ba1f`, session-reset `37c645a`/`95481934`).
3. ✅ **Phase 3 prereq B — adaptive periodic FullSnapshots.** Done (`6d4762f`, 88 tests).
4. ✅ **Error-mode buffering (Dart-side)** — DONE (unit-tested; not yet E2E). `SessionReplayErrorBuffer`
   (`lib/src/session_replay/error_buffer.dart`) + `_SrUploadMode` state machine + `recordError` flush
   hook in `newrelic_mobile_io.dart`; `FrameProcessor` forced fulls carry a Meta in error mode; native
   ingest gates relaxed to `!= off` (iOS `NewRelicAgentInternal.m`, Android `SessionReplay.java`). 104 SR
   tests green. **E2E still needs a staging config with `sampling_rate=0` + `error_sampling_rate=1.0`.**
   See `SESSION_REPLAY_ERROR_MODE_DESIGN.md`.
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
