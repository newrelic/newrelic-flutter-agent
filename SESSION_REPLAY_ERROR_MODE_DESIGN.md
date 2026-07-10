# Session Replay — Error-Mode Buffering for Flutter (design note for the agent teams)

**Status:** design / scoping. The self-contained pieces (full-mode transport,
config gating, native-capture suppression, session-reset, and the periodic
FullSnapshot prereq) are **done and verified on both platforms**. This note
scopes the one remaining piece — **error-mode buffering of Flutter-forwarded
rrweb** — which requires work in the iOS and Android agents. See also
`SESSION_REPLAY_NATIVE_ROADMAP.md` and `SESSION_REPLAY_NATIVE_TEST_SETUP.md`.

## 1. Goal

In **error mode**, session replay must not upload continuously. It keeps a
rolling ~15 s buffer of recent activity and uploads it **only when an error
occurs** (or on crash), so you get the lead-up context for problem sessions
without paying for every session.

Flutter forwards **already-serialized rrweb** to the native agent via
`recordSessionReplayEvents`. Today that path uploads **immediately** and is
gated to **full mode only** (error/off are dropped — see
`SESSION_REPLAY_NATIVE_ROADMAP.md`). This note is about making the `error`
path buffer-then-flush like native capture does.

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

So Flutter rrweb can go into the **same** buffer. Approach:
- **(Android)** Extend the ingest path so that **in error mode**,
  `recordSessionReplayEvents` writes the incoming rrweb into the working file
  (via `addFrameToFile`, or a raw-JSON append matching the file format) instead
  of the immediate `SessionReplayReporter.reportSessionReplayData`. The existing
  sliding-window prune, `error→full` flush, and crash handler then operate on it
  unchanged. Effort: **modest** — one branch in the agent ingest method + a
  file-append entry that accepts external rrweb.

## 4. How error mode is entered, and its trigger maturity (asymmetric)

**Entered by sampling, not a toggle.** The remote config carries `sampling_rate`
(full) and `error_sampling_rate`. On connect each agent generates per-session
seeds; `determineRecordingMode` picks **full-sampled → FULL**, else
**error-sampled → ERROR**, else **OFF**. A session lands in ERROR when SR is
enabled, not full-sampled, but error-sampled — controlled server-side.

**Native error-mode maturity differs:**
- **iOS — fully wired.** `SessionReplayManager.onError` (mode `.error → .full` +
  `transitionToFullModeOnError` to flush the buffer) is driven by
  `NewRelicAgentInternal.sessionReplayOnError:`, called from the error-recording
  public APIs (`NewRelic.m` l.49/143/182/195/208/222/236 — the `recordError`/
  `recordHandledException` family), plus the 15 s buffer and crash restore
  (`NRMAExceptionHandlerStartupManager` loads last-session events on crash). So
  **handled errors and crashes both trigger upload.**
- **Android — partial.** Buffer (file sliding-window) + **crash→upload**
  (`CrashSessionReplayHandler.handleCrashSessionReplay` → `reportSessionReplayData`,
  l.165) are wired, but the **non-crash `error→full`** transition is a **TODO**:
  `switchModeOnError()` exists yet its only caller in `onEventAdded()` is
  **commented out** ("Uncomment when NetworkRequestErrorEvent Filter
  Functionality is available"). So handled-exception/network-error uploads
  **don't fire yet** — only crashes do.

So native error mode is **not uniformly complete** — a further reason to consider
the Dart-side option (§6), which is uniform and independent of this.

## 5. Dart / plugin wiring (small, once the agents buffer)

- Accept **error** mode, not just full: gate capture start on
  `recordingMode in {full, error}` (currently `== 'full'`), in
  `newrelic_mobile_io.dart` `_initSessionReplayFromNativeConfig`.
- In error mode, start capture with `maxFullSnapshotInterval` below the buffer
  window (e.g. 10 s) via `SessionReplay.startSessionReplay(maxFullSnapshotInterval: …)`.
- Native decides buffer-vs-upload by mode; the Dart sink is unchanged
  (fire-and-forget `recordSessionReplayEvents`).

## 6. Alternative — Dart-side error buffering (RECOMMENDED)

Error mode is just "buffer a rolling window, upload on error." The native
agents already do the *upload* (`recordSessionReplayEvents`), so the **buffer +
flush can live entirely in Dart** — making error mode a single cross-platform
implementation instead of two divergent native efforts (and independent of §4's
native maturity gap).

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
Phase 1a gate on each agent. **No native buffer, no iOS parallel buffer, no
Android `switchModeOnError` TODO dependency.**

**Trade-off — hard crashes.** An in-memory Dart buffer can't survive a process
that dies (native crash / hard Dart crash) before it flushes. Options:
- **v1: accept it** — cover handled-exception/network-error mode (the common
  case); no pre-crash context. Simplest, fully self-contained.
- **later: Dart disk-persistence** — periodically persist the buffer to a file
  (`path_provider`) and upload it on next launch when the agent reports a prior
  crash. Keeps everything Dart-side; re-implements what the native crash handler
  does, in Dart.

**Why recommended:** one implementation for both platforms, only a trivial gate
change per agent, reuses existing Dart error hooks, and avoids the iOS
parallel-buffer work *and* the Android TODO. The native-buffer paths (§3) remain
the fallback if crash-context parity becomes a hard requirement.

## 7. Open questions for the agent teams

- **iOS:** parallel external-rrweb buffer (iOS-A) or refactor the buffer to
  rrweb-level (iOS-B)? Determines whether iOS is a self-contained plugin-era
  addition or a native-core change.
- **Android:** preferred external-append entry — parse JSON → `RRWebEvent` and
  call `addFrameToFile`, or add a raw-JSON file append? And **timeline for the
  `switchModeOnError` TODO**, which error mode depends on for non-crash uploads.
- **Both:** confirm Flutter `recordError` reliably reaches the native
  error→full transition (handled exceptions), not just crashes.

## 8. Recommendation / sequencing

**Preferred: the Dart-side buffer (§6).** One cross-platform implementation, a
one-line gate relaxation per agent, no iOS parallel buffer, no dependency on the
Android `switchModeOnError` TODO. Sequence:
1. Relax the ingest gate to `recordingMode != off` on both agents (revert the
   Phase 1a full-only gate).
2. Implement the Dart rolling buffer + flush-on-error (hook the existing
   `runZonedGuarded`/`FlutterError.onError`/`recordError` path); accept `error`
   mode in the Dart config gate and set `maxFullSnapshotInterval` < window.
3. Ship covering handled/network errors; add Dart disk-persistence for
   hard-crash context only if required.

**Fallback: native-side buffers (§3)** — only if hard-crash pre-error context
must match native parity. Then: Android first (file-join, + finish the
`switchModeOnError` TODO), iOS via iOS-A/iOS-B with the agent team.

Until either lands, **full mode is fully supported and verified**; error-mode
configs simply don't record for Flutter (fail-safe) — the current shipped behavior.
