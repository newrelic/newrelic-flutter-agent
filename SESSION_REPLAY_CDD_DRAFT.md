# Flutter Session Replay — Change Design Document

> **Local draft (2026-09-28, updated 2026-11-03)** for replacing Confluence page 5794890223. Structured
> per the [New CDD Format (April 2026)](https://newrelic.atlassian.net/wiki/spaces/~ashley/pages/5403508780/New+CDD+Format+April+2026).
> Everything below is a **proposal**. A proof-of-concept exists and is cited only as
> evidence of feasibility (see *Early PoC results*); nothing described here is built,
> merged, reviewed, or shipped.

---

| | |
| --- | --- |
| **Status** | DRAFT |
| **Date** | 2026-09-28 (updated 2026-11-03) |
| **Effort to reverse** | MEDIUM — capture internals are freely changeable, but the public surface (Dart masking widgets/APIs + four new native agent APIs: ingest, config getter, suppression flag, session-reset signal) becomes a one-way door once released. |
| **Impact** | MEDIUM — adds session replay to Flutter apps using the existing native SR ingest + NR1 player; four additive native-agent APIs; no new backend or player. |
| **Risk Level** | MEDIUM (proposed) — see *Risk level reasoning*. Security may reasonably elevate this given on-screen PII. |
| **Jira Link to the CDD and SLCRev** | *TBD* — SLCRev review required before default-on. |
| **Team** | Mobile Agents |
| **Driver** | *TBD* |
| **Designer** | Diego Martinez |
| **Product Manager** | *TBD* |
| **Repos** | `newrelic/newrelic-flutter-agent`, `newrelic/newrelic-ios-agent`, `newrelic/newrelic-android-agent` |
| **3rd Parties** | rrweb (wire format + player engine used by NR1) |
| **Reviewers and dates reviewed** | *TBD* — Mobile Agents tech lead; iOS agent tech lead; Android agent tech lead; SR backend/ingest owner; NR1 SR player owner; PM; Security (SLCRev). |
| **Final Approver** | *TBD* |

**Reference docs.** Build status, commit-level detail, and the full list of open
questions live outside this CDD and are not duplicated here:
[Native Agent Roadmap](https://newrelic.atlassian.net/wiki/spaces/APM/pages/6154322128/Flutter+Session+Replay+Native+Agent+Roadmap) (status),
[Open Decisions](https://newrelic.atlassian.net/wiki/spaces/APM/pages/6154256605/Flutter+Session+Replay+Open+Decisions) (everything undecided),
[Decision Log](https://newrelic.atlassian.net/wiki/spaces/APM/pages/5794562069/Flutter+Session+Replay+Decision+Log) (decided, with rejected alternatives),
and `SESSION_REPLAY_MASKING.md` / `SESSION_REPLAY_ERROR_MODE_DESIGN.md` in the plugin repo.
This CDD captures the design, its rationale, and its risks. It builds on
[CDD: Mobile Session Replay Agent](https://newrelic.atlassian.net/wiki/spaces/APM/pages/3118498613/CDD+Mobile+Session+Replay+Agent).

## Context / Problem Statement

New Relic offers session replay for native iOS, native Android, and React Native,
but not for Flutter. The native agents capture by walking the platform view tree.
A Flutter app renders its whole UI into one GPU surface behind a single
`FlutterView`, so that walk sees one opaque rectangle: no widgets, text, or layout.
React Native works only because it renders real native views. Flutter doesn't.

Flutter customers therefore get no session replay (or an empty one). That's a
competitive gap and an inconsistency across New Relic's mobile agents. The goal is
Flutter session replay that emits the **same rrweb format** the native agents emit,
so the existing ingest pipeline and NR1 player work unchanged.

## Design

Capture the UI **in Dart** by walking Flutter's `RenderObject` tree, **mask in Dart**
before anything is serialized, encode as rrweb, and **forward the events to the
native agent**, which uploads them through its existing SR pipeline. The native
agent keeps ownership of remote config, sampling, recording mode, session identity,
and upload. Flutter only captures, masks, and forwards. This is the *native-backed*
architecture chosen by the team on 2026-06-25 (Decision Log §2.5).

### Architecture and data flow

```text
 Flutter app process
 ┌───────────────────────────────────────────────────────────────────────────┐
 │  Dart (UI isolate)                                                        │
 │  ┌──────────────┐   ┌────────────┐   ┌──────────────┐   ┌───────────────┐ │
 │  │ RenderObject │──▶│ Mask       │──▶│ rrweb encode │──▶│ Batch / error │ │
 │  │ tree walk    │   │ (in Dart)  │   │ full + diffs │   │ buffer        │ │
 │  │ ~1 fps       │   │ fail-closed│   │              │   │               │ │
 │  └──────────────┘   └─────▲──────┘   └──────────────┘   └───────┬───────┘ │
 │                           │ masking config                      │ rrweb   │
 │                           │ + recording mode                    │ JSON    │
 ├───────────────────────────┼─────────── MethodChannel ───────────┼─────────┤
 │  Native agent (iOS / Android)                                   ▼         │
 │  ┌─────────────────────────────┐                  ┌─────────────────────┐ │
 │  │ SR config getter            │                  │ recordSessionReplay-│ │
 │  │ (remote config + sampling → │                  │ Events (ingest)     │ │
 │  │  off | error | full)        │                  │ stamps upload attrs │ │
 │  └─────────────────────────────┘                  └──────────┬──────────┘ │
 │  native view-tree capture: suppressed (would record a blank  │            │
 │  FlutterView)                            existing SR uploader: gzip,      │
 │                                          batch, offline store, retry      │
 └──────────────────────────────────────────────────────────────┼────────────┘
                                                                 │ TLS
                                                                 ▼
                                        existing sessionreplay ingest → NRDB → NR1 player
```

Data enters the system only as on-screen Flutter content. It leaves the device only
after Dart masking, and only through the native agent's existing uploader.

### Proposed / Leading Solution

**1. Capture (Dart).** A `RenderWalker` walks the `RenderObject` tree once per tick
(default 1 s) into an intermediate representation. Per-render-type extractors
("thingies": text, image, box, icon, editable) pull content and style. Offstage and
previous-route subtrees are skipped. Each `RenderObject` keeps a stable rrweb node id
across frames (`Expando`-keyed), which makes real incremental diffs possible. The
walk is framework-level, above Skia/Impeller, so it's engine-agnostic.

**2. Encode (Dart).** `FrameProcessor` emits Meta + FullSnapshot first, then minimal
`IncrementalSnapshot` mutations per changed frame (nothing for an unchanged frame).
It re-snapshots on resize or when a diff gets too large. In error mode it also forces
a FullSnapshot at least every 10 s so any buffered slice has a renderable base.
Pointer events are captured as rrweb interactions.

**3. Masking (Dart, before serialization).**
- Privacy-on by default and **fail-closed**: an unknown node type, an unclassified text-bearing node, a masking error, or a missing masking flag ⇒ masked.
  *Exception:* an absent `maskAllUserTouches` defaults to `false` (touches recorded), matching the cross-platform standard proposed on Open Decisions. Backend to confirm.
- App controls: marker widgets `NRMaskedRegion`, `NRUnmaskedRegion`, `NRBlock`, `NRMaskKey` (backed by a custom `RenderObject` the walker detects), plus programmatic class/key mask and unmask lists. `nrKey` is a dedicated field, not Flutter's `Widget.key`. The keys `nr-mask` and `nr-unmask` work with no rule configured, as on native (custom mode only).
- NR1 override rules (`custom_masking_rules`, by tag or class) are already merged by the agents into the class/key lists Dart reads, so they need no extra mapping.
- Precedence, highest first: `block` > password/`obscureText` > default-mode type globals > mask marker/key/class > unmask marker/key/class > inherited ancestor state > per-widget bool > server bool > mask. Block and password can never be unmasked. Password means any field with `obscureText: true` (passwords, PINs, CVVs), like native's secure-entry and password input types.
- Rendering: masked text → `*` × length (layout kept); masked image → grey box; block → childless node.
- Class rules match **widget classes**: a pass over the Element tree (only when class rules exist) maps each matching widget to its render object, and the rule covers that subtree. Exact class name (a generic `Foo<int>` also matches `Foo`), no subclass matching, unlike native. Render class names (`RenderParagraph`) also work. `--obfuscate` scrambles class names, so name rules can't match there; `addSessionReplayMaskViewType(Type)` / `…UnmaskViewType(Type)` match by Dart type and still work.

**4. Config and recording mode (native-owned, read by Dart).** At `startAgent`, Dart
reads the native agent's resolved SR config: enabled, masking mode, recording mode
(`off | error | full`), four masking flags, and four class/key lists. Recording mode
only resolves after `/connect`, so Dart polls (1 s interval, up to 30 attempts) until
the mode leaves `off`. **Dart makes no sampling decision of its own.** A native→Dart
push is a proposed follow-up.

**5. Upload modes.**
- `full`: Dart batches events (flushed every 1 s or at ~600 KB before gzip) and forwards them to the native ingest. Every capture run's first chunk must start with Meta, since the player rejects one that doesn't. Touch capture can emit before the first frame, so anything before the run's first Meta is dropped.
- `error`: keep a rolling ~15 s window and upload it only when an error happens, then switch to `full` for the rest of the session. Where that buffer lives is the main open design choice for error mode, because the two agents are built differently. See *Error mode: options* below. **Leaning: Option 2 (native buffers).**

**6. Transport (native-owned).** The native agent owns every upload attribute:
`isFirstChunk`, `replay.firstTimestamp` / `lastTimestamp` (derived from the events),
`rrweb.version`, session id, and app metadata. Dart sends only the rrweb JSON array.
This keeps the upload contract in one place per platform.

**7. Native-capture suppression.** A Flutter app's native capture would upload a blank
`FlutterView` into the same replay. The plugin tells the agent to suppress its own
view-tree capture while still accepting forwarded events. The native ingest gate keys
off the **config-derived** recording mode (`!= off`), not whether the native capture
loop is running.
*For hybrid apps (see* Unknowns*): capture handoff switches suppression on and off as
the user moves between Flutter and native screens; under player-side stitching or the
native graft, suppression is removed.*

**8. Session lifecycle.** When the native session rolls over (background timeout,
4-hour restart, `setUserId`), the agent resets `isFirstChunk`. A new native→plugin
callback notifies Dart, which drops the pending batch, re-reads the recording mode,
and restarts capture with a fresh FullSnapshot and a fresh id registry. Without this,
every session after the first is unrenderable.

### Error mode: options

**What error mode is.** Remote config carries `sampling_rate` (full) and
`error_sampling_rate`. Each agent picks per session: full-sampled → `full`, else
error-sampled → `error`, else `off`. An `error` session keeps a rolling window of
recent activity and uploads it only if an error happens, so problem sessions come
with lead-up context and unerrored sessions cost nothing. Flutter must honor this
mode; it can't just upload `error` sessions, because that would upload sessions the
customer asked not to keep.

**Why there's a choice to make: the two native agents are built differently.**
*(Checked on 2026-09-28 against each agent's `origin/develop`: Android includes
releases 7.8.0 and 7.8.1; iOS is at 7.7.7+.)*

| | iOS agent | Android agent |
| --- | --- | --- |
| Where the buffer lives | In memory, `rawFrames` in `NRMASessionReplay`. A disk copy is written as rrweb on every frame (`processFrameToFile`) and used only for crash recovery. | A working file of events (`SessionReplayFileManager`) |
| What the buffer holds | In memory: native **view-tree frames**, converted to rrweb only at upload. On disk: rrweb. | **rrweb events** |
| How it prunes | By frame date; tracks full-snapshot frame indices | By event `timestamp` (doesn't care where an event came from) |
| Can Flutter's rrweb join it? | **Not the in-memory buffer.** Nothing to convert, and the pruning logic runs on frames. Needs a parallel rrweb buffer, the rrweb frame files, or a refactor. | **Yes.** Append to the same file; existing prune and flush work unchanged. |
| Handled error → upload | Wired: `recordError`, `recordHandledException`, `recordHandledExceptionWithStackTrace`, `logError`, and `logErrorObject` call `sessionReplayOnError` → switch to full + flush | Wired: `recordHandledException`, `recordJavaScriptError`, `logError`, and `log(ERROR)` call `SessionReplay.onError()` → switch to full. Only the network-request-error trigger is still a TODO. |
| Does a Flutter error reach it? | Yes: Dart `recordError` → plugin → `recordHandledExceptionWithStackTrace` | Yes: Dart `recordError` → plugin → `NewRelic.recordHandledException` |
| Crash → upload | Wired (restored from disk on next launch) | Wired (`CrashSessionReplayHandler`), plus `SessionReplayOrphanRecoverer`: buffer files left by a session that died abnormally are uploaded on next launch, credited to the dead session |

**Prerequisite for every option:** capture must emit a fresh FullSnapshot more
often than the window length (proposed: every 10 s for a 15 s window). Both agents
and the Dart buffer prune by age, so without it a buffered slice would start with
incrementals that can't be rendered.

#### Option 1 — Dart-side buffer
Dart holds the rolling window in memory. It flushes through the normal ingest call
when Flutter's error hooks fire (`runZonedGuarded`, `FlutterError.onError`,
`recordError`), then switches to `full`. The only native change is that each
agent's ingest gate accepts `error` as well as `full`.
- **Pros:** One implementation for both platforms. Avoids the iOS buffer mismatch entirely. Agent work is tiny.
- **Cons:**
  - **Lost on a hard crash:** a native crash or process kill means no pre-crash context, which native SR does provide.
  - **Blind to native-origin errors:** handled exceptions recorded from the host app's native code, and native crashes, never reach Dart, so the buffer isn't flushed. Worse, native may switch its own mode to `full` while Dart keeps buffering.
  - Holds up to ~2 MB in Dart memory.

Follow-ups that close Option 1's gaps without moving the buffer native:
- **1b — Disk persistence (Dart).** Periodically write the buffer to app-private storage and upload it on next launch if the agent reports a crash. Restores crash context; stays cross-platform; reimplements what the native crash handlers already do.
- **1c — Native "error happened" signal to Dart.** When the agent records an error or switches to `full` for any reason, notify the plugin (same pattern as the session-reset callback), and Dart flushes. Keeps Dart and native from disagreeing about the mode. Small agent change per platform.

#### Option 2 — Native buffers, per platform (leaning)
Route Flutter's rrweb into each agent's own error buffer and reuse its triggers and
crash handling. Dart forwards immediately in `error` mode and keeps the 10 s
Meta + FullSnapshot cadence.
- **Android (2A):** in `error` mode, the ingest call appends to the working file instead of uploading. Modest agent work. The existing sliding-window prune, error→full flush, crash handler, and orphan recovery would then cover Flutter's events unchanged.
- **iOS, either:**
  - **(2B-i) Parallel rrweb buffer:** pruning, full-snapshot tracking, disk persistence, and flush for rrweb alongside `rawFrames`. The rrweb frame files the agent already writes for crash recovery could serve as this buffer, flushed live on error.
  - **(2B-ii) Refactor the buffer to hold rrweb:** native capture and Flutter share one buffer (for example, the rrweb frame files become the source of truth). Cleanest long term; a core agent change and the agent team's call.
- The error flush must be chunked under the agent's 1 MB per-upload cap; larger uploads are dropped, not split.
- **Pros:** Crash context and every native error trigger come for free; behaves exactly like native SR.
- **Cons:** Two different implementations; the most agent-team work; ships only when both agents are ready.

#### Option 3 — Full-only for v1
Treat `error` as `off` for Flutter: record only full-sampled sessions.
- **Pros:** No buffering at all; never uploads an unerrored session.
- **Cons:** Error-sampled Flutter sessions silently record nothing. That hurts most on Android, whose defaults favor error mode.
- Useful as the fallback if error mode is out of v1 scope.

#### Rejected — upload `error` sessions immediately
**Rejected.** It uploads every error-sampled session whether or not an error
happens, which contradicts the customer's config and costs them ingest.

| | 1 Dart buffer | 1 + 1b + 1c | 2 Native buffers | 3 Full-only |
| --- | --- | --- | --- | --- |
| Handled Dart errors | ✅ | ✅ | ✅ | — |
| Uncaught Dart errors | ✅* | ✅* | ✅* | — |
| Logged Dart errors | ❌ | ✅ via 1c | ✅ | — |
| Native-origin errors | ❌ | ✅ | ✅ | — |
| Crash context | ❌ | ✅ | ✅ | — |
| Network request failures | ❌ | ❌ | ❌ (not a native trigger; Android's is a TODO) | — |
| App hangs/ANRs | ❌ | ❌ | ❌ | — |
| Same behavior on iOS and Android | ✅ | ✅ | ❌ | ✅ |
| Agent-team work | Gate change | Gate + error signal | Large (iOS) / modest (Android) | None |

\* Only if the app starts the agent with `start(config, runApp)`, which installs
Flutter's error hooks.

Note that both agents already switch to `full` natively when a Flutter error is
recorded. What Option 1 lacks is the reverse direction: Dart doesn't learn about
errors raised on the native side. So 1c is mostly plumbing an existing native event
back to Dart, not new detection logic.

If a hybrid-app approach is adopted (see *Unknowns*): under player-side stitching,
Option 1 stays. Each side buffers its own stream, and the two must flush together,
which makes 1c required (and 1b needed for crash context). Under the native graft,
error mode moves native. Flutter forwards immediately and native buffers both
together, which replaces Option 1 and needs an iOS buffer that can hold rrweb.

**Decision needed:** Product: is error mode in v1, and is crash context required?
Agent teams: whether they'd take on native buffering (Option 2), and on iOS, 2B-i vs
2B-ii. If Option 1 is chosen instead, whether they'd accept 1c.
Detail: `SESSION_REPLAY_ERROR_MODE_DESIGN.md`.

**Early PoC results.** A proof-of-concept on unmerged branches (the plugin plus one
branch in each agent repo, built locally) was used to test feasibility against a
staging account:
- Forwarded events uploaded and rendered in the NR1 player on both platforms.
- Incremental mutations were validated by an apply-invariant test suite, a 1,500-seed fuzzer, and a headless rrweb player.
- Option 2 with config push, on both platforms: no uploads while buffering, one flush on error starting at Meta + FullSnapshot, then `full`. Sessions without an error uploaded nothing. A crash in `error` mode was recovered on next launch (Android with no agent change; iOS by persisting the buffer in the agent's frame-file layout). All checked in the NR1 player.
- Class rules by widget class and NR1 override rules (tag and class) masked Flutter content on both platforms.
- ~1.8 ms p95 per tick at ~190 nodes on an iOS simulator (roughly 2× on the Android emulator). **Not measured on real devices.**
- Hybrid apps: native ↔ Flutter capture handoff with real native screens, triggered automatically from Flutter's lifecycle, rendered correctly in the NR1 player on both platforms, including a session that starts on a native screen after a background (with test-only agent patches; see *Unknowns*).

The PoC isn't reviewed by either agent team and isn't evidence of production readiness.

### Considerations and Consequences

| Dimension | Consideration |
| --- | --- |
| **Data classification** | On-screen app content, which can include end-user PII. Masked in Dart before it leaves the device. The upload is the existing SR event stream; no new data classes. |
| **Performance** | The walk must be on the UI thread. Diff, encode, and JSON currently run there too; they could move to a background isolate. Needs a real-device budget (low-end Android + a range of iOS) as a default-on gate. |
| **Scalability** | Cost scales roughly linearly with node count. Very large trees (long lists) are unmeasured. |
| **Supportability** | Missing native APIs (older agent) are detected as `MissingPluginException` and replay stays off. |
| **Compatibility** | The plugin and the native agent release separately. The agent has to ship the new APIs before the plugin can use them; the plugin then pins a minimum agent version. |
| **Billing / metering** | Same per-byte model as native SR. Adds replay volume from Flutter apps. No new billing events. |
| **One-way doors** | The Dart masking API and the four native APIs (ingest, config getter, suppression flag, session-reset signal). Capture internals are not. |
| **What customers see** | Flutter sessions appear in the existing NR1 replay UI, with masked text/images and placeholder boxes for PlatformViews. |
| **Impact on other teams** | Both agent teams take on the four additive APIs, plus native error buffering if Option 2 is chosen. No backend or player changes expected (to confirm). |

#### Pros

- Same rrweb format → reuses the NR ingest and NR1 player unchanged.
- Reuses native upload, offline storage, retry, sampling, and config. Consistent with every other NR mobile agent.
- Semantic DOM → small diffable payloads and per-widget masking, not an image per frame.
- Masking in Dart → raw content never crosses the Dart→native boundary or the network.

#### Cons

- Extractors have to track Flutter's render-object types as the framework evolves.
- Blind inside CustomPaint, and inside PlatformViews while native capture is suppressed.
- Native suppression is process-wide, which breaks hybrid apps (see *Unknowns*).
- Cross-team dependency: nothing ships until both agents release the new APIs.
- Real-device performance is unproven.

#### Rollout

1. Agent teams review and land the native APIs (ingest, config getter, suppression, session-reset callback, plus native error buffering if Option 2); agents release.
2. Plugin release pins the minimum agent versions. No plugin flag: session replay only runs when it's turned on in NR1.
3. Internal dogfood (see *Customer Zero*).
4. Open to customers only after: real-device performance budget met, masking verified on both platforms, error mode tested end-to-end on both platforms, SLCRev sign-off, and hybrid/add-to-app either supported or explicitly excluded.

Testing: Dart unit tests (capture, diff, masking, error buffer), the fuzzer, headless
rrweb replay, and manual E2E per platform against staging.

### Security & Compliance Posture

| Security Control | Implementation Details |
| --- | --- |
| Authentication | Inherited from the native agent's existing app-token authenticated upload and `/connect`. No new credentials. |
| Encryption at rest | Only in the native agent's existing offline SR store and, under Option 2, its error-mode buffer files (app-private storage). Dart buffers are in memory only. Confirm TTL and clear-on-opt-out with agent teams. |
| Encryption in transit | TLS via the native agent's existing uploader. Dart↔native is in-process. |
| Secret management | None added. |
| Regions | Whatever the native agent's collector configuration uses (US, EU, FedRAMP), unchanged. |
| Data access | Masked rrweb in NRDB, accessed through the existing NR1 session replay UI and its permissions. |

### Threats Posed by the Proposed Solution

**Risk level reasoning (MEDIUM, proposed).** No new endpoint, auth, infrastructure, or
backend; it inherits the native SR pipeline. It is customer-facing, handles on-screen
content that may contain PII, and adds public APIs. Security may treat PII capture as
grounds for HIGH.

Assets: **A1** captured rrweb (may contain PII) · **A2** resolved masking config ·
**A3** Dart↔native channel · **A4** native ingest API · **A5** upload in transit ·
**A6** native offline store.

| Asset | STRIDE | Threat Description | Proposed Control | Control Description |
| --- | --- | --- | --- | --- |
| A4 | S | Another in-app SDK calls the public ingest API to inject fabricated frames into the user's real session. | Mitigation | Ingest accepts events only while SR is enabled and the session is sampled; native payload-size and per-session rate caps. |
| A2 / A3 | T | Masking config is tampered with in transit or in process to turn masking off. | Mitigation | Config arrives only over the agent's authenticated `/connect`. Dart is fail-closed: missing config or flags ⇒ maximum masking. A server flag can't override block or password. |
| A1 | T | A render-tree or privacy-marker manipulation bypasses redaction. | Mitigation | Masking in Dart before serialization; the more-masking rule wins ties; unknown nodes are masked. |
| A1 | R | Replays can't be trusted as a record, or events get attributed to the wrong session. | Mitigation | Native stamps session id at ingest; capture restarts on session reset; node ids are per-session. |
| A1 | I | Unmasked static text, input, or images are uploaded. | Mitigation | Mask-by-default; password/`obscureText` always masked; images masked; fail-closed. |
| A1 | I | Sensitive content captured during a background transition or app-switcher snapshot. | Mitigation | Pause capture on `inactive`/`paused` and drop the last pre-background frame. |
| A1 | I | PlatformView content (WebViews, payment SDKs, maps) exposed. | Elimination | Not captured in v1; opaque placeholder only. Any future capture needs its own SLCRev review. |
| A1 | I | OS overlays (keyboard, autofill, notifications) captured. | Elimination | Not in the Flutter render tree, so not captured. Verify per platform. |
| A1 | I | Deep-link parameters (tokens, reset links) show up as app text. | Mitigation | Masked as app text by default; documented risk if an app unmasks text in custom mode. |
| A1 | I | Stable node ids let sessions be correlated with each other. | Mitigation | Ids are per-session, reset on session change, and never derived from device or user identifiers. |
| A5 / A6 | I | PII in transit or in the offline store. | Mitigation | Inherits native TLS and app-private offline storage. Confirm pinning, TTL, and clear-on-opt-out. |
| Device | D | A churning UI tree drives up CPU/battery usage. | Mitigation | 1 fps cap; full re-snapshot instead of huge diffs; capture runs only when the native mode is `!= off`. |
| A4 / ingest | D | The ingest API is flooded, exhausting device resources or ingest quota. | Mitigation | Native rate and payload caps; bounded buffers with drop-oldest. |
| A4 | E | Dart uses the new APIs to change sampling, mode, or config. | Elimination | The APIs are read-only for config; Dart can't set sampling or mode. |
| A1 | E | Unmask APIs are misused to strip masking from block/password content. | Elimination | Precedence never lets unmask override block or password. |

Attach to an SLCRev ticket (TBD).

### Other Solutions Considered

#### Option A — Native view-tree capture
Let the native agents capture as they do for native apps.
- **Pros:** No new code.
- **Cons:** Flutter is one opaque surface; the result is a blank replay. **Rejected.**

#### Option B — Screenshot per frame
`RenderRepaintBoundary.toImage()` → `<img>` each frame.
- **Pros:** Pixel-accurate, covers everything including PlatformViews.
- **Cons:** Large payloads, no semantic DOM, no per-widget masking, no incremental diffs, heavy encode cost. **Rejected as the base mechanism**; kept as a possible fallback for opaque subtrees.

#### Option C — Semantics (accessibility) tree
- **Pros:** Stable, already maintained by Flutter.
- **Cons:** Too lossy: accessible elements only, imprecise layout, no styling. **Rejected.**

#### Option D — Flutter-standalone transport
Dart owns upload, sampling, and config fetch.
- **Pros:** No cross-team dependency.
- **Cons:** Rebuilds gzip, batching, offline storage, retry, endpoint auth, and sampling in Dart, and diverges from every other NR agent. **Rejected** (Decision Log §2.5).

*Error-mode alternatives are compared in* Error mode: options *above.*

### APIs

**Native agent APIs (new, both platforms).** The contract the PoC used, then the
extensions proposed for agent-team review.

| API | As prototyped | Proposed additions (for review) |
| --- | --- | --- |
| `recordSessionReplayEvents(eventsJSON: String) → Bool` | Accepts a JSON array of rrweb events; hands off to the existing uploader on a background queue and returns immediately. Returns `true` if accepted by the mode gate. | Return a status (`accepted` / `dropped_disabled` / `dropped_backpressure`) so Dart can throttle; per-session rate and payload caps; optional `rrwebVersion` param so the tag reflects Flutter's encoder. |
| `sessionReplayConfiguration` (getter) | Returns the resolved config as a dictionary (shape below). Android can reuse the public `AgentConfiguration.getSessionReplayConfiguration()`; iOS needs a new public getter. | Immutable snapshot, safe from any thread; versioned key schema. |
| `setSessionReplayExternalCaptureSource(Bool)` | Process-wide: suppresses native view-tree capture while ingest stays on. | Make it bidirectional for hybrid apps: `true` uploads native's segment and stops capture, `false` restarts it in the config-derived mode, never changing the mode (PoC-proven), or replace it with the WebView DACI's mechanism (see *Unknowns*). |
| Session-start notification | iOS notification / Android listener fired when the SR session resets. | — |
| Config-resolved notification | iOS notification `com.newrelic.sessionReplayConfigResolved` / Android `SessionReplay.addConfigListener`; on each, the plugin reads the getter and forwards the config to Dart. | Push when `/connect` resolves SR config and on every later update, replacing the Dart poll. |
| Error-mode buffering (Option 2) | In `error` mode the ingest call buffers instead of uploading (Android: the working file; iOS: an rrweb buffer persisted in the frame-file layout), flushed by the agent's own error triggers. | Chunk the flush under the 1 MB per-upload cap; iOS 2B-i vs 2B-ii. |

**Plugin MethodChannel (`newrelic_mobile`).** `recordSessionReplayEvents`
(Dart→native, `{eventsJSON}`), `getSessionReplayConfiguration` (Dart→native),
`onSessionReplaySessionReset` (native→Dart), `onSessionReplayConfigResolved`
(native→Dart, proposed).

**Dart public API (new, plugin).** Marker widgets `NRMaskedRegion`, `NRUnmaskedRegion`,
`NRBlock`, `NRMaskKey`; `addSessionReplayMaskViewClass` / `…UnmaskViewClass`,
`addSessionReplayMaskViewType` / `…UnmaskViewType` (by Dart type, obfuscation-safe),
`addSessionReplayMaskViewKey` / `…UnmaskViewKey`; built-in keys `nr-mask` /
`nr-unmask`; local masking config on `Config`.

**Object definitions.**

*SessionReplayConfiguration* (native → Dart dictionary)

| Attribute | Type | Description |
| --- | --- | --- |
| `enabled` | bool | SR enabled by remote config. |
| `mode` | string | Masking mode: `default` (mask everything) or `custom`. |
| `recordingMode` | string | `off` \| `error` \| `full`, resolved natively from config + sampling. |
| `maskApplicationText` / `maskUserInputText` / `maskAllImages` | bool | Global masking flags. Absent ⇒ `true`. |
| `maskAllUserTouches` | bool | Absent ⇒ `false`. |
| `maskedClasses` / `unmaskedClasses` / `maskedKeys` / `unmaskedKeys` | string[] | Resolved mask/unmask lists. |

**NRDB.** No new event types or attributes. Flutter replays use the existing SR
events and upload attributes (`isFirstChunk`, `replay.firstTimestamp`,
`replay.lastTimestamp`, `rrweb.version`), stamped by the native agent. The `hasReplay`
session attribute must be set when Flutter drives capture. That's confirmed on iOS in
the PoC; Android isn't verified.

**Unknowns** (full list on [Open Decisions](https://newrelic.atlassian.net/wiki/spaces/APM/pages/6154256605/Flutter+Session+Replay+Open+Decisions)):

- **Hybrid / add-to-app apps.** Native suppression is process-wide, so after a user visits any Flutter screen, native-only screens get no replay for the rest of the process. The same class of problem (opaque region + separately captured content) is being decided for WebViews in AppExp's [WebView Support DACI](https://newrelic.atlassian.net/wiki/spaces/APPEXP/pages/5587108409/DACI+Mobile+SR+WebView+Support+Approach) (proposed: player-side stitching by `slotId`). We should join that decision rather than invent a separate mechanism; the open question is whether it will be generic enough to cover Flutter. **A second approach, proven in the PoC (2026-09-29, player-verified on both platforms), now automatic:** hand capture between native and Flutter as the user navigates. The plugin watches Flutter's own lifecycle plus app state: Flutter `paused` while the app stays in the foreground means a full-screen native screen is on top, so Flutter suspends and native records; `resumed` hands back, with a fresh Flutter Meta + FullSnapshot (without it the replay goes blank from the handoff on). Each agent needs a bidirectional `externalCaptureSource` that never changes the recording mode. This covers alternating full-screen native and Flutter screens. It does **not** cover partial native overlays (no lifecycle signal on iOS, only `inactive` on Android), PlatformViews, or Flutter embedded in part of a native screen (the embedded engine has no capture and native sees its surface as opaque); those need the DACI's approach. If that approach is used, it stays one session with several streams linked by a slot id: no new transport, but a stream id on each upload, `isFirstChunk` per stream, capture per Flutter engine, and a player that joins the streams. Full results: Native Agent Roadmap, Phase 3.
- **PlatformViews inside Flutter.** The mirror image of the above. Under either native graft or player-side stitching, native keeps recording and records the PlatformView like any other native view, so no screenshots are needed. Only if native capture stays suppressed would the plugin need to capture an image of the view.
- **Native API shape.** Whether the agent teams accept the contract above, including an attribute-owning Android ingest entry.
- **Backend defaults.** `mode`, `maskAllUserTouches`, and `error_sampling_rate` defaults differ between and within platforms. Also whether Flutter SR needs its own entitlement.
- **Product scope.** v1 fidelity bar, timeline, whether error mode is in v1, whether hybrid apps are in scope.
- **Real-device performance** and whether diff/encode needs to move to a background isolate.
- **NR1 player conformance** for specific mutation shapes (mid-list inserts, add-as-move, subtree-only removes).

**Customer Zero.** *TBD.* Needs an internal Flutter app (or a partner team's) to
dogfood behind the flag. Open question for Product.

### Known gaps to disclose

These controls or behaviours are part of the design above but were **not in the PoC**:

- Pause capture on `inactive`/`paused` and send the last batch when the app goes to the background (threat I-lifecycle).
- Native ingest status codes, rate caps, and payload caps (threats S and D on A4).
- Minimum-agent-version check at `startAgent`; today only a missing method is handled.
- Config push is behind a debug flag; the default path still polls for up to 30 s.
- Option 1 follow-ups 1b (disk persistence) and 1c (native error signal); Option 2 was prototyped instead.
- Chunking the Option 2 error flush under the 1 MB per-upload cap.
- Pause: after a native `pauseReplay`, an error doesn't restart recording, and on iOS the config getter and ingest gate don't reflect the pause. No public Dart `pauseReplay` / `recordReplay` yet.
- Obfuscated builds: name-based class rules can't match, and the walker finds the navigator overlay by its class name (`_RenderTheater`), which obfuscation renames. Needs a name-free check.
- **Android: no replay on the first launch after install** (upstream, not Flutter-specific). The agent only creates its SR reporter at startup when SR is already enabled in the persisted config (`68a4d31b`), so when `/connect` enables SR on a fresh install, every upload (native and Flutter) fails for that process. To report to the Android agent team.
- **Android: native's last segment is lost when the app goes to the background** (seen in the hybrid PoC; iOS uploads it). Suspected: the SR working file is cleared on background before it's harvested. Likely affects native-only apps too.
- **iOS sampling seed.** `isSessionReplaySampled` compares `seed <= rate`, and the seed defaults to 0 until it's generated. At a near-zero rate, reading the mode before the seed exists wrongly gives `full`. Native iOS generates the seed before its own mode check, so the PoC most likely hit this because its config getter is polled early. Proposed fix: the getter waits for, or forces, seed generation, plus a defensive upstream guard.

### Teams

| Team Name | Work | Jira Epic/Feature |
| --- | --- | --- |
| Mobile Agents — Flutter | Plugin (capture, masking, transport, error mode) | *TBD* |
| iOS agent | Ingest API, public config getter, config push, suppression, session-reset notification, ingest gate; rrweb error buffer if Option 2 | *TBD* |
| Android agent | Attribute-owning ingest entry, config listener, suppression, session-reset listener, ingest gate; working-file buffering if Option 2 | *TBD* |
| AppExp | Remove the "Your framework is not supported" gate for Flutter in NR1; player conformance; coordinate on the WebView DACI's stitching mechanism | *TBD* |
| Docs | Flutter session replay setup, masking widgets and their limits | *TBD* |

## Decision

*To be filled in after review.* Already decided (Decision Log): Dart render-tree
capture, rrweb wire format, masking in Dart, and the native-backed architecture
(team decision, 2026-06-25). Still needed from this review: agent-team agreement on
the native APIs, Product scope, and SLCRev sign-off.

## Reviewers

Listed in the header table: Mobile Agents tech lead; iOS and Android agent tech leads;
SR backend/ingest owner; NR1 player owner; PM; Security (SLCRev).
