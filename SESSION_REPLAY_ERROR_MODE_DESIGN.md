# Session Replay — Error-Mode Buffering for Flutter (design note for the agent teams)

**Status (updated 2026-11-03):** a proposal backed by PoCs on unmerged branches —
nothing here is shipped. Two buffer designs have been built and player-checked:
the **Dart-side buffer** (§6, Option 1; E2E on both platforms) and **native
buffers** (§7, Option 2; error flush, session reset and crash recovery on both
platforms, 2026-10-08). The current lean is **Option 2 (native buffers)**, pending
the agent teams. Native facts in §3–§4 were re-checked against each agent's
`origin/develop` (iOS `94ae898c`, Android `33321892`). The option comparison is
also in the CDD ("Error mode: options"). See also `SESSION_REPLAY_NATIVE_ROADMAP.md`
and `SESSION_REPLAY_NATIVE_TEST_SETUP.md`.

## 1. Goal

In **error mode**, session replay must not upload continuously. It keeps a
rolling ~15 s buffer of recent activity and uploads it **only when an error
occurs** (or on crash), so you get the lead-up context for problem sessions
without paying for every session.

Flutter forwards **already-serialized rrweb** to the native agent via
`recordSessionReplayEvents`. Without a buffer that call uploads **immediately**,
so *someone* has to hold `error` sessions back: Dart (Option 1) or the agent
(Option 2).

## 2. Shared enabler (DONE): periodic FullSnapshots

rrweb is only renderable from a **FullSnapshot** base + incrementals. A rolling
buffer that prunes by age will drop the session-start FullSnapshot, leaving
orphaned incrementals. So the capture must keep a **recent** FullSnapshot inside
the window.

Implemented in the Flutter capture: `FrameProcessor.maxFullSnapshotIntervalMs`
(default off) forces a fresh **Meta + FullSnapshot** once the base ages past a
configurable window; error-mode capture sets it below the buffer window (10 s for
a 15 s window). Full snapshots are rrweb `type == 2`, Meta `type == 4`. Every
buffer (Dart, Android file, iOS) prunes by timestamp, so all options need this.

## 3. The platforms are asymmetric

### iOS — the live buffer holds native view-trees; the disk copy is already rrweb
`NRMASessionReplay.swift` keeps **two copies** of the error-mode buffer:
- **In memory:** `rawFrames: [SessionReplayFrame]` (l.24) — **native view-tree
  frames** (`SessionReplayFrame.views` is the captured UIKit/SwiftUI tree), pruned
  by `frame.date` in `pruneRawFrames()` (l.260). This is what the **live** upload
  reads: `getSessionReplayFrames()` (l.338) converts the frames to rrweb **at
  upload** via `sessionReplayFrameProcessor.processFrame(frame)`, then the frame
  files are cleared (`getAndClearFrames`, l.286).
- **On disk:** on every captured frame, `processFrameToFile()` (l.415) converts it
  to **rrweb right away** (`processFrame` at l.433), prepends a Meta before full
  snapshots, and writes `frame_N.json` + `<sessionId>_upload_url.txt` (+ the
  `.errorMode` marker in error mode); `pruneBufferedFiles` trims it. This copy is
  used **only for crash recovery** (`SessionReplayManager.checkForPreviousSessionFiles`
  / `processSessionReplayFile` on the next launch). On a clean launch after an
  error-mode session, `NRMAExceptionHandlerManager` sees the marker and clears it.

So Flutter's rrweb **can't join the in-memory buffer** (nothing to convert, and
the prune runs on frames), which is what the live error flush uses — but the
**disk format is rrweb**, and Flutter's events can share it. Options:
- **(iOS-A) Parallel external-rrweb buffer** next to `rawFrames`, flushed on
  `onError`, persisted in the existing frame-file layout for crash recovery.
  Built in the PoC (§7).
- **(iOS-A′) Use the rrweb frame files as Flutter's buffer** and flush them live on
  error through the existing `processSessionReplayFile` path (the crash-recovery
  code, run on error). Drops the in-memory parallel buffer. Next PoC step (§10).
- **(iOS-B) Make rrweb the native buffer's source of truth** — native and Flutter
  share one buffer; the live upload reads the files instead of re-converting
  `rawFrames` (today every native frame is converted twice). Cleaner long-term,
  bigger change to native's main path. **Agent-team call.**

### Android — buffer is rrweb in a file → external rrweb can **join** it
`SessionReplay.java` / `SessionReplayFileManager.java`:
- The error buffer is the **working file of rrweb events** (`addFrameToFile`,
  l.130; `readEventsAsJsonArray`, l.337).
- `startSlidingWindowTimer()` (l.514, 15 s) → `handleSlidingWindowTick` (l.552) →
  `pruneEventsOlderThan` (l.383) keeps events **by `timestamp`**, source-agnostic
  (purely time-based — it does not keep a Meta at the slice start).
- `onHarvest()` (l.202) skips upload while in `ERROR`; after `switchModeOnError()`
  (l.570) the next harvest uploads the file.
- Crash: `CrashSessionReplayHandler` (via `CrashReporter`) and
  `SessionReplayOrphanRecoverer` (buffer `.tmp` files of a session that died
  abnormally are uploaded on the next launch, credited to that session).

So Flutter's rrweb goes into the **same** file. Built in the PoC (§7).

## 4. How error mode is entered, and its triggers

**Entered by sampling, not a toggle.** Remote config carries `sampling_rate`
(full) and `error_sampling_rate`. Each agent picks per session:
**full-sampled → FULL**, else **error-sampled → ERROR**, else **OFF**
(`determineRecordingMode` on iOS).

**Native error triggers (both wired for handled errors):**
- **iOS.** `SessionReplayManager.onError` (`.error → .full` +
  `transitionToFullModeOnError`) via `NewRelicAgentInternal.sessionReplayOnError:`,
  called from `logError`, `logErrorObject`, `recordHandledException` (both
  overloads), `recordHandledExceptionWithStackTrace` and `recordError` in
  `NewRelic.m`; plus crash restore of the disk copy.
- **Android.** `SessionReplay.onError()` → `switchModeOnError()` from
  `recordHandledException`, `recordJavaScriptError`, `logError` and `log(ERROR)`
  in `NewRelic.java`. Non-crash error → full **is wired**; only the
  **network-request-error trigger** in `onEventAdded()` is still a commented-out
  TODO. Crash: `CrashSessionReplayHandler` + `SessionReplayOrphanRecoverer`.
- **Flutter errors reach both.** Dart `recordError` → plugin →
  `recordHandledException` on **both** platforms (iOS:
  `recordHandledExceptionWithStackTrace`). Uncaught Flutter errors
  (`FlutterError.onError`, `runZonedGuarded`) go the same way, marked fatal, but
  only when the app starts the agent with `NewrelicMobile.instance.start(config, runApp)`.

**Pause.** On both agents `pauseReplay()` sets the mode to OFF, and the error
trigger only acts in ERROR — so after a pause, a later error records nothing
(native behavior). On Android the plugin's getter and the PoC config listener
reflect the pause. **Gap on iOS:** the getter and the ingest gate use the
config-derived mode (sampling only), so Dart keeps capturing after a native
pause and the PoC buffer would still flush on error. Pause/record state needs to
be reflected in the iOS getter/push and ingest gate.

## 5. Which errors each option catches

| | 1 Dart buffer | 1 + 1b + 1c | 2 Native buffers | 3 Full-only |
|---|---|---|---|---|
| Handled Dart errors (`recordError`) | ✅ | ✅ | ✅ | — |
| Uncaught Dart errors | ✅ only with `start(config, runApp)` | ✅ same | ✅ same | — |
| Logged Dart errors (`logError`, `log(ERROR)`) | ❌ | ✅ via 1c | ✅ | — |
| Native-origin errors | ❌ | ✅ | ✅ | — |
| Crash context | ❌ | ✅ (1b) | ✅ | — |
| Network request failures | ❌ | ❌ | ❌ (Android trigger is a TODO) | — |
| App hangs / ANRs | ❌ | ❌ | ❌ | — |
| Same behavior on iOS and Android | ✅ | ✅ | ❌ (different buffers) | ✅ |

(Logged errors under 1c/2 follow Android's `log(ERROR)` trigger; iOS `logError`
also calls `sessionReplayOnError:`. Not separately tested.)

## 6. Option 1 — Dart-side buffer (built; no longer the lean)

The buffer + flush live in Dart: in error mode Dart holds a rolling ~15 s window
(`SessionReplayErrorBuffer`, prune to a Meta + FullSnapshot checkpoint), flushes it
through `recordSessionReplayEvents` when Flutter's error hooks fire
(`recordError`, `FlutterError.onError`, `runZonedGuarded`), then forwards
immediately for the rest of the session. **Only native change:** the ingest gate
accepts `recordingMode != off`.

- **Pros:** one implementation for both platforms; tiny agent change.
- **Gaps:** lost on a crash (in-memory) → **1b**, Dart disk persistence +
  next-launch upload, re-implementing what native already has; blind to
  native-origin errors → **1c**, a native → Dart "error happened" signal.
- **Verified:** iOS 2026-07-14; Android 2026-09-30 (player-checked).

## 7. Option 2 — Native buffers (PoC built 2026-10-08; current lean)

Flutter forwards events immediately in error mode too (keeping the 10 s Meta +
FullSnapshot), and **the agent buffers and flushes**. Plugin side: behind the
`debugSrNativeErrorBuffer` flag; local branches `poc/native-error-buffer-push`
in the `-sr-v2` agent worktrees.

**Android (~100 lines, two files):**
- In ERROR with an external capture source, `recordSessionReplayEvents` appends
  Flutter's events to the **existing working file** (`appendJsonEvents`).
- The 15 s prune keeps the slice **starting at a Meta** for external sources
  (`pruneEventsOlderThan(ms, keepFromLastMeta)`), so a flushed window is always
  renderable.
- On `switchModeOnError()`, the file is uploaded **once, before any direct
  upload**: appends, the flush and post-flush uploads run on a **single-thread
  executor** (the file manager's executor has two threads, so it can't guarantee
  order). `onHarvest()` skips the file for external sources so it isn't uploaded
  twice.
- **Crash recovery needed no change:** Flutter's events are in the working
  `.tmp` file, and on relaunch `SessionReplayOrphanRecoverer` uploads it for the
  crashed session (verified: "Session Replay Blob … submitted" right after the
  exit-info harvest).

**iOS (~150 lines, mostly `SessionReplayManager.swift`) — iOS-A:**
- A parallel rrweb buffer (15 s, pruned to start at a Meta, 20k-event cap),
  flushed once in the existing `onError` as one upload with `isFirstChunk`;
  later events go straight out on the same serial queue.
- Keyed off the agent's **config-derived** mode (`recordSessionReplayEvents:bufferForErrorMode:`),
  not `sessionReplayMode`, which can stay `.off` for external sources.
- **Crash persistence** reuses the native disk layout: the buffer is mirrored to
  `<frames>/<sessionId>/frame_0.json` + `_upload_url.txt` + `.errorMode`, so
  `checkForPreviousSessionFiles` uploads it after a crash and a clean exit clears
  it. (PoC rewrites the whole file per 1 s batch; a real version would append
  per batch, like native's `frame_N` files.)

**Verified in the player (both platforms):**
- No uploads while buffering; one flush on error with `isFirstChunk=true`, the
  slice starting at Meta + FullSnapshot; direct uploads after.
- A `setUserId` session reset re-buffers and flushes on the next error.
- Crash during buffering → the window is uploaded on relaunch for the crashed
  session. The replay ends a few seconds before the crash: up to ~2 s is lost in
  Dart's 1 s tick + 1 s batch; on Android with masked text the counter's
  fixed-width digits produce no changes between the 10 s snapshots, so the last
  event was the forced snapshot (not a bug — iOS's proportional digits shift
  layout every second).

**What Flutter loses:** nothing — error mode in Dart just forwards, and 1b/1c
are not needed. **Cost:** different code per platform; ships only when both
agents have it.

## 8. Interaction with the hybrid-app approach

- **Player-side stitching** (separate Flutter stream joined by slot id): Option 1
  can stay — each side buffers its own stream and the two must flush together,
  so **1c is required** (and 1b for crash context). Native buffers also work if
  the agent keeps Flutter's stream separate (per-stream files/arrays, own
  `isFirstChunk`).
- **Native graft** (Flutter merged into native's stream): one stream, so one
  buffer — **native**. Option 1 doesn't fit.

Hybrid apps are out of v1 scope for now, so this only constrains later work.

## 9. Upload size

Both agents drop (not split) any upload over **1,000,000 bytes gzipped**
(`kNRMAMaxPayloadSizeLimit`, `Constants.Network.MAX_PAYLOAD_SIZE`). Normal Flutter
batches (1 s or ~600 KB pre-gzip) stay far below it, but the **error flush
uploads the whole buffered window at once**. Small for simple screens (~40 KB
uncompressed for ~20 s on iOS), but a real version should chunk the flush under
the cap.

## 10. Open questions / next steps

- **iOS:** keep the parallel buffer (iOS-A), use the rrweb frame files as
  Flutter's buffer with a live flush via `processSessionReplayFile` (iOS-A′, next
  PoC step), or make the files native's source of truth (iOS-B)? Agent-team call.
- **Android:** accept the external-append + ordered flush as built?
- **Both:** chunk the error flush under 1 MB; reflect pause/record state in the
  iOS getter/push and ingest gate.
- **Product:** is error mode in v1, and is crash context required? (Option 2
  gives crash context without 1b.)

## 11. Recommendation / sequencing (proposed)

**Lean: Option 2 (native buffers)** — every native trigger and crash context for
free, Flutter side simpler. Sequence: land the Android file-join and the iOS
buffer (iOS-A′ if the iOS team agrees), then chunked flush and the pause fix.

**Fallback: Option 1 (Dart buffer)**, already built, with 1c (+1b if crash
context is required) — if the agent work can't make the release.

**Full-only (treat `error` as off)** remains the safe fallback if error mode is
cut from v1 scope — the CDD's phased-delivery option, since most of Option 2
rides on agent releases.
