# Session Replay — Error-Mode Buffering for Flutter (design note for the agent teams)

**Status (updated 2026-09-28):** the Dart-side buffer (§6) is **built in the PoC**
and was tested end-to-end on iOS (2026-07-14); Android end-to-end is pending. This
note records the options and why the Dart buffer was chosen. Native facts in
§3–§4 were re-checked against each agent's `origin/develop` on 2026-09-28
(Android develop includes 7.8.0/7.8.1; iOS 7.7.7+). The option comparison is also
in the CDD draft (`SESSION_REPLAY_CDD_DRAFT.md`, "Error mode: options"). See also
`SESSION_REPLAY_NATIVE_ROADMAP.md` and `SESSION_REPLAY_NATIVE_TEST_SETUP.md`.

## 1. Goal

In **error mode**, session replay must not upload continuously. It keeps a
rolling ~15 s buffer of recent activity and uploads it **only when an error
occurs** (or on crash), so you get the lead-up context for problem sessions
without paying for every session.

Flutter forwards **already-serialized rrweb** to the native agent via
`recordSessionReplayEvents`, which uploads **immediately**. Originally the ingest
gate accepted full mode only; with the Dart buffer (§6) it accepts `!= off`, and
Dart decides when an `error` session's events are sent.

## 2. Shared enabler (DONE): periodic FullSnapshots

rrweb is only renderable from a **FullSnapshot** base + incrementals. A rolling
buffer that prunes by age will drop the session-start FullSnapshot, leaving
orphaned incrementals. So the capture must keep a **recent** FullSnapshot inside
the window.

This is implemented in the Flutter capture:
`FrameProcessor.maxFullSnapshotIntervalMs` (default off) forces a fresh
FullSnapshot once the base ages past a configurable window; error-mode capture
sets it below the buffer window (e.g. 10 s for a 15 s window). Full snapshots
are identifiable by rrweb event `type == 2`. **Both** agents need this because
both prune purely by timestamp (below).

## 3. The platforms are asymmetric

### iOS — buffer is welded to native view-trees → needs a **parallel** buffer
`NRMASessionReplay.swift`:
- `rawFrames: [SessionReplayFrame]` (l.24) is the error buffer — **native
  view-tree frames**, not rrweb.
- `pruneRawFrames()` (l.252) prunes by `frame.date` age > `errorModeBufferDuration`;
  `fullSnapshotFrameIndices` tracks which **frames** are full.
- `getSessionReplayFrames()` (l.361) / `processFrameToFile()` (l.421) produce
  rrweb **from** a frame via `sessionReplayFrameProcessor.processFrame(frame)`.
- `getAndClearFrames()` returns `[SessionReplayFrame]`.

Our data is *already* rrweb — there is no view-tree to append, nothing for
`processFrame` to convert, and the prune/full-index logic can't operate on it.
**Reusing `addFrame` is not possible.** Options:
- **(iOS-A) Parallel external-rrweb buffer** — a rolling store of incoming rrweb
  events keyed on their `timestamp`: prune by age (keep the last `type==2` full,
  which the prereq guarantees is in-window), persist to disk for crash recovery
  (mirror `framesDirectory` + `checkForPreviousSessionFiles`), and flush on
  `onError`/`transitionToFullModeOnError` via the existing `buildUpload` →
  `enqueueSessionReplayUpload` tail. Effort: **larger** (re-implements the
  `rawFrames` machinery for rrweb).
- **(iOS-B) Refactor the native buffer to be rrweb-level** — store
  `AnyRRWebEvent` instead of `SessionReplayFrame` so native capture *and*
  external ingest share one buffer. Cleaner long-term, bigger change. **Agent-team call.**

### Android — buffer is rrweb in a file → external rrweb can **join** it
`SessionReplayFileManager` / `SessionReplay.java`:
- The error buffer is the **working file of rrweb events** (`addFrameToFile(List<RRWebEvent>)`,
  l.122; `readEventsAsJsonArray()`, l.300), not native frames.
- `startSlidingWindowTimer()` (15 s) → `handleSlidingWindowTick` →
  `pruneEventsOlderThan(thresholdMs)` (l.346) keeps file events **by their
  `timestamp`** — **source-agnostic**.
- `onHarvest()` skips upload while in `ERROR` (l.191); on `error→full` it
  uploads the buffered file.
- **New since July (develop):** `SessionReplayOrphanRecoverer` uploads buffer
  `.tmp` files left by a session that died abnormally on the next launch, credited
  to the dead session's id. Replay payloads are also persisted when offline
  (`OfflineSessionReplayStore`).

So Flutter rrweb can go into the **same** buffer. Approach:
- **(Android)** Extend the ingest path so that **in error mode**,
  `recordSessionReplayEvents` writes the incoming rrweb into the working file
  (via `addFrameToFile`, or a raw-JSON append matching the file format) instead
  of the immediate `SessionReplayReporter.reportSessionReplayData`. The existing
  sliding-window prune, `error→full` flush, crash handler, and orphan recovery
  then operate on it unchanged. Effort: **modest** — one branch in the agent
  ingest method + a file-append entry that accepts external rrweb.

## 4. How error mode is entered, and its trigger maturity (asymmetric)

**Entered by sampling, not a toggle.** The remote config carries `sampling_rate`
(full) and `error_sampling_rate`. On connect each agent generates per-session
seeds; `determineRecordingMode` picks **full-sampled → FULL**, else
**error-sampled → ERROR**, else **OFF**. A session lands in ERROR when SR is
enabled, not full-sampled, but error-sampled — controlled server-side.

**Native error triggers (re-checked 2026-09-28; both agents are wired for handled errors):**
- **iOS.** `SessionReplayManager.onError` (mode `.error → .full` +
  `transitionToFullModeOnError` to flush the buffer) is driven by
  `NewRelicAgentInternal.sessionReplayOnError:`, called from `logError`,
  `logErrorObject`, `recordHandledException` (both overloads),
  `recordHandledExceptionWithStackTrace`, and `recordError` (both overloads) in
  `NewRelic.m`; plus crash restore of the disk-persisted buffer. Since July, the
  switch to full happens before the error event is added, so the error carries
  `hasReplay` (`8bcde1f1`).
- **Android.** `SessionReplay.onError()` → `switchModeOnError()` is called from
  `recordHandledException`, `recordJavaScriptError`, `logError`, and
  `log(ERROR)` in `NewRelic.java` (wired since Feb 2026, `b7c92f34`). **Only the
  network-request-error trigger** in `onEventAdded()` is still commented out
  ("Uncomment when NetworkRequestErrorEvent Filter Functionality is available").
  Crash: `CrashSessionReplayHandler` + `SessionReplayOrphanRecoverer`.
  - *Correction:* the July version of this note said all non-crash Android
    triggers were a TODO. That came from reading only `onEventAdded`, and it
    was wrong.
- **Flutter errors reach both.** Dart `recordError` → iOS native `recordError`;
  → Android plugin → `NewRelic.recordHandledException`. So a Flutter error
  already flips each agent to FULL natively.

**The gap in the other direction:** errors raised on the native side (a host app's
native `recordHandledException`, a native crash) never reach Dart. With the Dart
buffer (§6), native may switch to FULL while Dart keeps buffering and never sends
that window.

## 5. Dart / plugin wiring (needed for either approach; done in the PoC)

- Accept **error** mode, not just full: gate capture start on
  `recordingMode in {full, error}`, in `newrelic_mobile_io.dart`
  `_initSessionReplayFromNativeConfig`.
- In error mode, start capture with `maxFullSnapshotInterval` below the buffer
  window (e.g. 10 s) via `SessionReplay.startSessionReplay(maxFullSnapshotInterval: …)`.
- Native decides buffer-vs-upload by mode; the Dart sink is unchanged
  (fire-and-forget `recordSessionReplayEvents`).

## 6. Alternative — Dart-side error buffering (RECOMMENDED)

Error mode is just "buffer a rolling window, upload on error." The native
agents already do the *upload* (`recordSessionReplayEvents`), so the **buffer +
flush can live entirely in Dart** — making error mode a single cross-platform
implementation instead of two divergent native efforts (and independent of §4's
agents' differing buffer formats).

**How:**
1. **Buffer in Dart** — in error mode, hold rrweb events in a rolling ~15 s
   in-memory buffer (prune by timestamp, always keep the most recent
   FullSnapshot, which the §2 prereq guarantees is in-window) instead of
   forwarding each event.
2. **Detect the error in Dart** — the Flutter agent already hooks errors
   (`runZonedGuarded` + `FlutterError.onError` + `recordError`). Trigger off
   those; no native error signal needed.
3. **Flush on error** — forward the buffered window via
   `recordSessionReplayEvents`, then switch to immediate forwarding (full) for
   the rest of the session.

**Only native change:** relax the ingest gate from full-only back to
`recordingMode != off` (accept error mode) — a **one-line revert** of the
Phase 1a gate on each agent. **No native buffer, no iOS parallel buffer.**

**Gaps, and the follow-ups that close them:**
- **Hard crashes.** An in-memory Dart buffer can't survive a process that dies
  before it flushes. **1b — Dart disk-persistence:** periodically persist the
  buffer (`path_provider`) and upload it on next launch when the agent reports a
  prior crash. Stays cross-platform; reimplements what the native crash handlers
  (and Android's orphan recovery) already do.
- **Native-origin errors** (§4). **1c — native "error happened" signal to Dart:**
  when an agent records an error or switches to FULL, notify the plugin (same
  pattern as the session-reset callback) and Dart flushes. Both agents already
  have the native event (`sessionReplayOnError` / `SessionReplay.onError`), so
  this is plumbing, not new detection.

**Why recommended:** one implementation for both platforms, only a trivial gate
change per agent, reuses existing Dart error hooks, and avoids the iOS
parallel-buffer work. The native-buffer paths (§3) remain the fallback if exact
native parity (crash context, every native trigger) becomes a hard requirement;
with Android's orphan recovery, 2A is now the stronger half of that fallback.

## 7. Open questions for the agent teams

- **iOS:** parallel external-rrweb buffer (iOS-A) or refactor the buffer to
  rrweb-level (iOS-B)? Determines whether iOS is a self-contained plugin-era
  addition or a native-core change.
- **Android (only if going native-buffer):** preferred external-append entry —
  parse JSON → `RRWebEvent` and call `addFrameToFile`, or add a raw-JSON file
  append?
- **Both:** would you accept a native→plugin "error happened" signal (1c)?
- ~~**Both:** confirm Flutter `recordError` reaches the native error→full
  transition~~ — **confirmed in source (2026-09-28):** it does on both agents (§4).

## 8. Recommendation / sequencing

**Preferred: the Dart-side buffer (§6).** One cross-platform implementation, a
one-line gate relaxation per agent, no iOS parallel buffer. Sequence:
1. ✅ (PoC) Relax the ingest gate to `recordingMode != off` on both agents.
2. ✅ (PoC) Dart rolling buffer + flush-on-error; accept `error` mode in the Dart
   config gate; `maxFullSnapshotInterval` < window. E2E on iOS 2026-07-14;
   Android E2E pending.
3. Add 1c (native error signal) so native-origin errors also flush; add 1b
   (disk persistence) only if crash context is required.

**Fallback: native-side buffers (§3)** — if exact native parity is required.
Then: Android via file-join (2A; triggers + orphan recovery already there), iOS
via iOS-A/iOS-B with the agent team.

**Full-only (treat `error` as off)** remains the safe fallback if error mode is
cut from v1 scope.
