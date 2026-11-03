# Session Replay — Native-Backed Architecture: Status & Remaining Work

Coordinating doc for the native-backed session-replay path: Flutter produces
masked rrweb and **forwards it to the native iOS/Android agents**, which upload
it through their existing SR pipeline (gzip / batch / offline / retry / endpoint)
and **own sampling + remote config**. Player = the existing NR1 session-replay
UI. This is a **proposal backed by a PoC on unmerged branches**, not shipped
work. See also `SESSION_REPLAY_DECISIONS.md`, `SESSION_REPLAY_MASKING.md`,
`SESSION_REPLAY_ERROR_MODE_DESIGN.md`, and `SESSION_REPLAY_NATIVE_TEST_SETUP.md`.
The Confluence "Native Agent Roadmap" page mirrors §3 (phases) for the agent teams.

Repos/branches (all unmerged):
- Plugin: `newrelic-flutter-agent` @ `feature/session-replay` (local commits, not pushed).
  Latest: `40e6fc8` (class rules by widget class, type API, built-in keys),
  `1806ac6` (PoC plugin hooks: config push, native error buffer, native graft — DO NOT MERGE).
- iOS agent: worktree `../newrelic-ios-agent-sr-v2`
  - `feature/session-replay-flutter-ingest-v2` (on `origin/develop` `94ae898c`): ingest APIs
    `533e0dcc`/`ae369d2b`/`72e36bac`/`44893ae4`, capture-handoff test patch `d7a18e05` (DO NOT MERGE).
  - `poc/native-error-buffer-push` = the above + `45e8c510` (native error buffer + config push).
    **Pushed to origin** for a draft PR (DO NOT MERGE).
  - `flutter-graft-on-webview-msr` (pushed): WebView PoC #910 + Flutter graft, draft PR #912.
  - Local only: `poc/flutter-graft-v2` (graft + debug logging), `poc/ios-accessibility-identifier-rules`
    (local patch for identifier rule parsing).
- Android agent: worktree `../newrelic-android-agent-sr-v2`
  - `feature/session-replay-flutter-ingest-v2` (on `origin/develop` `33321892`): `8811603a`/`dee21993`,
    capture-handoff test patch `7bf8f362` (DO NOT MERGE).
  - `poc/native-error-buffer-push` = the above + `4ff90536` (native error buffer + config push). Local only.
  - Published locally as `7.8.3-flutter-sr`.

---

## 1. Current status (PoC)

**Player-verified on both platforms (staging):** full mode; session reset after background and
`setUserId`; masking; error mode with the Dart-side buffer; **error mode with native buffers + config
push** (see §2); crash recovery of an error-mode buffer; NR1 identifier/tag and class override rules
reaching Flutter widgets. Android only: offline.
**Hybrid apps:** capture handoff on both platforms, native graft on iOS (§6).

Tests: 124 plugin SR tests pass. iOS agent SR tests pass on the v2 branch. Android Robolectric tests
can't run locally on JDK 21 (fails identically on untouched `develop`); need JDK 17 / CI.

Release order, when merged: agent ships the new APIs first, then the plugin pins the minimum agent
version. On an older agent the Dart calls no-op (`MissingPluginException`).

**Decisions assumed for the plan** (proposed, pending agent-team confirmation): config **push**
(not poll); Android **agent ingest entry** that builds the upload attributes; **all ingest extras**
(status return, per-session caps, `rrwebVersion`). Error mode is leaning to **Option 2, native
buffers** (CDD "Error mode: options"); Product still decides whether error mode is in v1.

---

## 2. PoC: native error buffer + config push (2026-10-08)

Built to check that error mode can live in the native agents (Option 2) and that the config can be
pushed instead of polled. Dart side is behind two debug flags (`debugSrConfigPush`,
`debugSrNativeErrorBuffer`); with them off the plugin behaves as before.

**Config push**
- iOS: the harvester posts `com.newrelic.sessionReplayConfigResolved` at the end of
  `handleSessionReplayConfigurationUpdate` (saved-config and network `/connect` paths). The plugin
  observes it and forwards `onSessionReplayConfigResolved` with the getter's config.
- Android: `SessionReplay.addConfigListener` fires on initialize, error → full and pause; the plugin
  forwards `buildSessionReplayConfiguration()`.
- Dart reads the getter once at startup (the config may resolve first), then follows pushes:
  start / stop / re-mode, duplicates ignored. On a fresh install: startup read `off`, push 250 ms later.

**Native error buffer**
- Dart, in error mode: forward immediately (like full) and keep the 10 s Meta + FullSnapshot.
- Android (`4ff90536`): in `ERROR`, external events are appended to the existing working file
  (`SessionReplayFileManager`). The 15 s prune keeps the slice starting at a Meta for external
  sources. On error → full the file is uploaded once, before any direct upload (single-thread
  executor; the file executor has two threads), and `onHarvest` skips the file for external
  sources. Crash: the existing orphan recovery uploads the `.tmp` file on the next launch.
- iOS (`45e8c510`): the native buffer (`rawFrames`) holds view-tree frames, so a **parallel rrweb
  buffer** in `SessionReplayManager` (15 s, pruned to start at a Meta, 20k-event cap), keyed off
  the agent's config-derived mode (`recordSessionReplayEvents:bufferForErrorMode:`), uploaded once in
  `onError`. Crash: the buffer is mirrored to disk in the **native frame-file layout**
  (`frame_0.json` + `<sid>_upload_url.txt` + `.errorMode`), so `checkForPreviousSessionFiles`
  uploads it after a crash and a clean exit clears it.

**Verified (player):** no uploads while buffering; one flush with `isFirstChunk=true` starting at a
Meta + FullSnapshot; the new session after `setUserId` buffers again; a crash during buffering is
recovered on relaunch, credited to the crashed session. Sessions: Android `72a88d36…`, `f7e1541f…`,
`e6b5ec19…` (crash); iOS `88C2EEF1…`, `9656ED87…` (crash).

**Size:** both agents cap one upload at 1,000,000 bytes after gzip and drop (not split) anything
larger. Dart batches every 1 s or at ~600 KB pre-gzip, so normal uploads stay well under. The error
flush uploads the whole window in one upload; a real version should chunk it.

**Ideas for the iOS team:** the per-frame disk copy (`processFrameToFile`) is already rrweb and only
read for crash recovery. Option A: drop the in-memory parallel buffer and use those frame files as
Flutter's buffer, flushing them live on error with the existing `processSessionReplayFile` logic
(Flutter's batches must register their full-snapshot frames for `pruneBufferedFiles`). Option B: make
the files native's source of truth too (no second conversion at upload) — the 2B-ii refactor.

---

## 3. Work plan, in order (Flutter + native)

Owners: **Flutter**, **iOS agent**, **Android agent**, **both agents**. Status: *built in PoC*
(unmerged) / *design only* / *not started*. Flutter items are listed as work to do, the PoC is
reference. Numbers match the Confluence Roadmap; the local ticket drafts
(`~/Desktop/newrelic/flutter-sr-tickets/tickets.md`) cite them.

### Phase 1A — Capture, encode, mask (Flutter)
1.1 Render-tree walker + IR · 1.2 extractors · 1.3 stable node ids · 1.4 rrweb encoder (Meta +
FullSnapshot, minimal incrementals; full snapshot on resize or when a diff exceeds 50% of nodes) ·
1.5 masking engine (fail-closed, precedence) · 1.6 masking API (marker widgets, `NRMaskKey`, class/key
lists, type API) · 1.7 touch capture · 1.8 tests (fuzzer, headless player) · 1.9 real-device perf budget.

### Phase 1B — Integration with the agents
| # | Item | Owner | Status |
|---|---|---|---|
| 1.10 | Config getter | iOS (Android: none, public API) | built in PoC |
| 1.11 | Config-resolved callback | both agents | built in PoC (`45e8c510`/`4ff90536`) |
| 1.12 | Read config + follow pushes | Flutter | — |
| 1.13 | rrweb ingest entry (agent builds attributes) | both agents | built in PoC |
| 1.14 | Ingest gate on config-derived mode (`!= off`) | both agents | built in PoC |
| 1.15 | Native-capture suppression | both agents | built in PoC |
| 1.16 | Transport (batching, Meta-first, `MissingPluginException`) | Flutter | — |
| 1.17 | Session-reset signal | both agents | built in PoC |
| 1.18 | Session-reset handling | Flutter | — |
| 1.19 | App lifecycle (pause, drop pre-background frame, flush) | Flutter | — |
| 1.20 | NR1 override rules → Dart | Flutter | rules already arrive in the getter's class/key lists on both agents; Flutter now matches widget classes and `nrKey` |
| 1.21 | Ingest extras (status, caps, `rrwebVersion`) | both agents + Flutter | not started |
| new | Pause/record state in config + ingest gate | iOS (Android reflects it) | not started — see §5.4 |

### Phase 2 — Error mode (Product scope + buffer choice)
- Native buffers (leaning): 2.5 Android working-file buffer — built in PoC; iOS rrweb buffer —
  built in PoC as a parallel buffer, Option A/B above for the real version. Flutter: forward
  immediately in error mode.
- Dart buffer (alternative): 2.1 buffer + triggers — built earlier; 2.3 native error signal to
  Dart (1c) — not started; 2.4 Dart disk persistence (1b) — not started.

### Phase 3 — Hybrid / add-to-app (follows the WebView DACI; §6)
3.1 two-way suppression flag (capture handoff) — built as test-only patches · 3.2 handoff detection +
resync — built in PoC · 3.4 capture per Flutter engine — not started · 3.5 player-side stitching —
design only · 3.6 native graft — iOS draft #912, Android not started · 3.7 graft Flutter side — built in PoC.

### Phase 4 — Fidelity (Product's fidelity bar)
Image rasterization, icon rasterization, CustomPaint, true scroll events, NR1 player conformance.

### Phase 5 — Release
Agent releases, plugin release behind a flag with version pins, example-app cleanup, NR1 "framework
not supported" gate (AppExp), docs, dogfood/preview then default-on.

---

## 4. Upload contract (timestamps / isFirstChunk / rrweb version)

**The native agent owns every upload attribute; Dart sends only the rrweb JSON array.** On iOS,
`SessionReplayReporter.uploadURL(...)` stamps `isFirstChunk`, `rrweb.version` (native constant
`^2.0.0-alpha.17`) and `replay.firstTimestamp`/`lastTimestamp` (from the events); our ingest reuses
the shared `compressReplayPayload` + `buildUpload(payload:…)` tail. On Android,
`reportSessionReplayData(byte[], Map)` needs the caller to build the attributes, so the ingest is a
thin agent entry (`SessionReplay.recordSessionReplayEvents`) that builds them, mirroring iOS.

Caveat: `rrweb.version` is native's constant applied to Dart's rrweb; the `rrwebVersion` ingest
param (1.21) fixes that if the encoder diverges.

---

## 5. Native behavior reference

### 5.1 Error model
`OFF` / `ERROR` / `FULL`, chosen natively from remote config + a per-session sample seed
(`determineRecordingMode` on iOS, `SessionReplayModeManager` on Android). Flutter makes no sampling
decision. Both agents switch error → full on errors, including Flutter errors reported through
`recordError` (Android: `MobileCrash`/`MobileHandledException`). Buffers: iOS keeps view-tree frames in memory (`rawFrames`) for
the live upload plus an rrweb copy on disk per frame for crash recovery; Android keeps a working file
of rrweb events. Defaults differ (iOS `sampling_rate` 100, Android 10).

### 5.2 Full-snapshot triggers
Native: first frame / each upload chunk, size change, screen structure change (iOS root view
controller, navigation push/pop; Android harvest and new session), every 15 s in error mode. Flutter:
first frame, viewport size change, diff larger than 50% of nodes (`fullSnapshotOpRatio`, stands in for
"new screen", not tuned on real apps), every 10 s in error mode.

### 5.3 Masking rules from NR1
Rules arrive as `{identifier, name[], operator: "equals", type: "mask"|"unmask"}` and both agents
merge them into their class and tag/identifier lists, which the plugin getter already exposes as
`maskedClasses`/`maskedKeys`. Flutter:
- Class rules match **widget** class names (exact; generic base name too; no subclasses) through a
  widget-tree pass that only runs when class rules exist, applied to the matched subtree. Render class
  names still work. Under `--obfuscate` widget names are scrambled; `addSessionReplayMaskViewType(Type)`
  is the obfuscation-safe alternative.
- `nrKey` matches identifier/tag rules; `nr-mask`/`nr-unmask` (and a `.nr-mask` suffix) work with no
  rule, like the native built-ins (custom mode only).
- Open: `render_walker._isNavigatorOverlay` compares to `'_RenderTheater'`, which `--obfuscate`
  renames, so covered routes could be captured in obfuscated builds (not yet tested end to end).

### 5.4 Manual pause
Native `pauseReplay()` sets the mode to off on both agents, and an error afterwards doesn't restart
recording (`onError` / `switchModeOnError` only act in error mode). Android's getter reflects it; the
iOS getter and ingest gate use the config-derived mode, so Flutter would keep recording on iOS after a
native pause (gap, 1.22). `pauseReplay`/`recordReplay` aren't public Dart APIs yet.

---

## 6. Hybrid / add-to-app apps and PlatformViews

`externalCaptureSource` is one process-wide flag set at `startAgent()`, so once a Flutter screen has
been visited, native-only screens get no replay; PlatformViews inside Flutter are the mirror image.
Same class of problem as AppExp's
[\[DACI\] Mobile SR — WebView Support Approach](https://newrelic.atlassian.net/wiki/spaces/APPEXP/pages/5587108409/DACI+Mobile+SR+WebView+Support+Approach)
(player-side vs agent-side stitching; decision extended). Flutter follows with player-side stitching
or the native graft.

| Hybrid shape | Capture handoff | Player-side stitching | Native graft |
| --- | --- | --- | --- |
| Full-screen native ↔ Flutter | Works (both) | Design only | Works (iOS) |
| Partial native over Flutter | No | Design only | Works (iOS) |
| PlatformView in Flutter | No | Design only (native records it) | Works (iOS) |
| Embedded Flutter in a native screen | No | Design only (per-engine capture) | Works (iOS) |
| Error mode | Dart buffer | All streams flushed together | Not yet |
| Player / backend change | No | Yes | No |

**Capture handoff (2026-09-29, both platforms, player-verified).** Native records while a full-screen
native screen shows, Flutter otherwise, switched from Flutter's lifecycle (`paused` while the app is
foregrounded = native on top). Needs a two-way flag (`true` uploads native's segment and stops,
`false` restarts in the config-derived mode, native never restarts on its own while Flutter is
showing) and a fresh Flutter Meta + FullSnapshot on every return. Test-only patches iOS `d7a18e05`,
Android `7bf8f362`. Runs: iOS `92195609…` (no resync, blank), `6EFDAA40…` (resync recovers),
`4F6A10A8…` / Android `45402127…` (real native screens). The existing `recordReplay()`/`pauseReplay()`
can't be reused (iOS forces full; Android's full branch is a no-op and pause drops Flutter uploads).
Doesn't cover partial overlays, PlatformViews or embedded Flutter. The full run tables and the
lifecycle detection probe (S1–S6) are in this doc's history (`d947126`, `c7fa3c5`).

**Native graft (2026-10-01, iOS, full mode).** Built on the WebView PoC #910 (ID remapper, chunk
builder, payload budget); our additions in draft #912: a `FlutterView` recognizer (class-name match)
recorded as `<div>` + empty `<iframe>`; `recordSessionReplayEvents:forView:` (one channel per view);
a fresh-snapshot request after each harvest; PlatformView containers (`ChildClippingView`,
`FlutterTouchInterceptingView`) recorded after the iframe; a full snapshot when a grafted view enters
the tree. Not yet: error mode, Android, a PlatformView masking rule, a shipping API for capture
in a second engine, and turning off Flutter's own touch capture inside the graft to avoid duplicates.

**Player-side stitching** needs a slot id on the ingest call, `isFirstChunk` per stream, capture per
engine, all streams flushed together in error mode, and backend/player support for several streams.
Flutter can snapshot on demand, so it can meet any alignment rule.

---

## 7. Agent issues found along the way (not Flutter-specific)

- **iOS — first session after a cold launch ignores near-zero full sampling:** `makeSampleSeeds` only
  runs in `sessionStartInitialization`, so the first session reads seed 0 and `seed <= rate` resolves
  to full (confirmed in upstream `develop`). Later sessions are sampled correctly.
- **Android — first launch after install records no replay:** `PayloadController` only creates the SR
  reporter at startup if SR is already enabled in the saved config (`68a4d31b`).
- **Android — native's last segment is lost on background** (iOS uploads it). Suspected: the working
  file is cleared before harvest; not code-verified.
- **Android — `hasReplay=true` on sessions with no replay:** set whenever SR is enabled, before
  anything uploads.

---

## 8. Next actions

1. Raise Phase 1B with both agent teams (push, ingest entry, extras), with capture handoff as the
   near-term hybrid path; share the native-buffer PoC (`poc/native-error-buffer-push`) for Phase 2.
2. Wait for the WebView DACI, then pick player-side stitching or the native graft.
3. Report the agent issues in §7.
4. Before real PRs: reverse the local scaffolding (`SESSION_REPLAY_NATIVE_TEST_SETUP.md`), drop the
   DO NOT MERGE commits, fix the invalid attribute name `"Flutter Agent Version"` (spaces →
   `nr.invalidAttributeCount:1`), and harden the shared test harness (14 `"agent should start"`
   tests red since `650aeb7`).
