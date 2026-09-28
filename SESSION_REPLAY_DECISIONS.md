# Session Replay (Flutter) — Status & Open Decisions

A snapshot of what's built, what's decided, and the open questions to settle
with the team before going further. Companion docs: `SESSION_REPLAY_DEV.md`
(dev loop), `SESSION_REPLAY_MASKING.md` (masking spec).

---

## 1. What we have today (built, tested, live-validated)

The Flutter agent now produces **real rrweb session replay from the Dart
side** and streams it to a live viewer.

- **Capture**: walks Flutter's `RenderObject` tree → an intermediate rep (IR)
  → rrweb. Per-render-type "thingies" (text, image, box, icon, editable)
  extract content/styles. Offstage + previous-route subtrees are filtered.
- **Stable ids**: same `RenderObject` keeps the same rrweb id across frames
  (Expando-keyed), enabling diffs.
- **Incremental diff**: a Meta + FullSnapshot once, then minimal rrweb
  IncrementalSnapshot mutations per frame (adds/removes/text/attributes,
  per-parent minimal reorder, subtree moves). Validated by an apply-invariant
  test battery + a 1500-seed fuzzer, and **live-validated against the real
  rrweb player** (headless replay confirmed correctness).
- **FrameProcessor**: first-frame full, then incrementals; full resync on
  resize or when a diff is too churny.
- **Touch capture**: pointer events as rrweb interactions.
- **Perf**: ~1.8 ms p95 end-to-end at ~190 nodes (iOS sim; ~2× on Android
  emulator) — well within frame budget at 1 fps.
- **Verified on both iOS and Android.** ~189 tests passing.
- **Dev tooling**: live streaming to the team's `rrweb-live-streaming` viewer
  (kept in a git stash; debug-only).

**Not yet built**: masking/privacy, production transport, image pixels, icon
glyphs, true scroll events.

---

## 2. Decisions already made — alternatives considered & rationale

Five decisions, recorded with the rejected options so the team can challenge
them: three were genuine choices among live alternatives (2.1, 2.3, 2.5); two
were effectively *given/forced* by the goal or by an earlier decision (2.2,
2.4). The strategic native-backed-vs-standalone axis — formerly the big open
question in §3.0 — was resolved by the team on **2026-06-25** and is now
recorded as **2.5**.

### 2.1 Dart-side render-tree capture — **genuine choice (3 options)**

How do we capture what's on screen?

- **Native view-tree capture** (what iOS/Android/RN do) — *rejected.* Flutter
  renders its whole UI into a single canvas (`FlutterView`); the native agent
  sees one opaque rectangle. RN can delegate to native only because RN renders
  real native views. This is the blocker that started the investigation.
- **Screenshot per frame** (`RenderRepaintBoundary.toImage()` → `<img>`) —
  *rejected as the base mechanism.* Huge payloads, no semantic DOM (no text,
  no masking granularity, no real incremental diffs — every frame is a full
  image), heavy encode cost. **Not dead**, though: it's the likely fallback
  for opaque subtrees (CustomPaint / PlatformView) — see open question G3.
- **Semantics / accessibility tree** — *rejected.* Too lossy: only accessible
  elements, no precise layout or styling.
- **Render-tree walk** — **chosen.** Semantic rrweb DOM, per-widget masking
  granularity, small diffable payloads. Cost: per-widget mappers ("thingies")
  and blindness inside PlatformViews.

### 2.2 rrweb wire format — **given, not a deliberation**

The original goal was parity with the native agents ("send it in rrweb like
the other agents"), and the New Relic backend + NR1 player already speak
rrweb. A custom/proprietary format would require new ingest + a new player —
never realistic. The only real sub-choices were rrweb *event-shape* details
(e.g. inline vs standalone text nodes on incremental adds — which we initially
got wrong and fixed during live validation).

### 2.3 Transport-agnostic capture — **genuine (low-controversy) choice**

- **Hardcode the transport into the capture layer** — *rejected.* The
  transport decision (B1) is still open; coupling to it would block progress.
- **Callback/sink abstraction** — **chosen.** `startSessionReplay(onEvent:)`
  injects the transport, so socket / native-bridge / HTTP swap freely with no
  change to capture. Separation of concerns; lets us build before transport
  is decided.

### 2.4 Redact (mask) in Dart — **forced by 2.1**

- **Redact natively / at the bridge** — *rejected.* Raw PII (unmasked text and
  pixels) would cross the Dart→native boundary and sit in native memory before
  redaction — a worse privacy posture — and native lacks the Flutter widget
  context to decide what to mask.
- **Redact at the backend / ingest** — *rejected.* Sending raw PII off-device
  defeats the purpose of masking.
- **Redact in Dart** — **chosen (forced).** Capture is in Dart, so the raw
  content is in Dart; redaction must happen there, before serialization, so
  nothing sensitive ever leaves the device.

### 2.5 Native-backed architecture — genuine choice, **decided 2026-06-25**

The strategic axis (formerly the big open question in §3.0): does Flutter lean
on the native agents, or stand alone?

- **Flutter-standalone** (Dart owns transport, sampling, and config fetch) —
  *rejected.* Would duplicate proven native infrastructure in Dart
  (gzip/batching/offline-store/retry, the `sessionreplay` ingest endpoint +
  auth, and sampling + recording-mode resolution) and diverge from how every
  other New Relic agent ships. Its only advantage was shipping with no
  cross-team dependency.
- **Native-backed** — **chosen (team decision, 2026-06-25).** Reuse what the
  native iOS/Android agents already do "as best we can," and **expose the
  public APIs Flutter needs**: a session-replay **config getter** and a
  **`recordSessionReplayEvent`-style ingest hook** that feeds the existing
  native uploader. Consistent with every other agent; native keeps ownership of
  sampling + recording-mode + upload, and Dart only captures, masks, and
  forwards events. Cost: cross-team API work — chiefly the iOS public getter
  (see §C).

This resolves the pivotal question **B1** (**yes** — native will accept and
upload Flutter rrweb blobs, via the API we expose) and settles transport,
config source, and sampling ownership in one stroke. **No DACI needed** — the
decision was clear once the team chose to reuse native infra. We have repo
access to the native agents and will land the API additions ourselves.

---

## 3. Open decisions — grouped by who needs to weigh in

### 3.0 The axis that drove most of this — **RESOLVED: native-backed (2026-06-25)**

Masking and transport looked like two questions but **collapsed into a single
strategic axis: how much does Flutter lean on the native agent vs. stand
alone?** The team resolved it on **2026-06-25 → native-backed** (see §2.5):
reuse the native agents' proven infrastructure and expose the public APIs
Flutter needs. The reasoning that led there:

- **Masking is always done in Flutter** — fixed in every option (native can't
  see the views). Never a decision. What was pluggable is the two *edges*
  around it: where the masking **config** comes from, and how events **get
  out** (transport).
- **Transport choice cascades into config + sampling ownership:**
  - **native uploads our events** *(chosen)* → native also owns sampling +
    recording-mode, and Flutter just *reads* the resolved masking config.
  - ~~Flutter uploads its own events~~ *(rejected)* → Flutter would have to
    *also* own sampling/recording-mode and fetch/define config itself.

The two end-states that were on the table (✅ = chosen):

| | ✅ **Native-backed** (lean on native) | ~~Flutter-standalone~~ |
|---|---|---|
| Masking config | read native-resolved via a bridge | app-provided flags (± own fetch) |
| Transport | native `recordSessionReplayEvent()` → native uploader | Flutter gzip/endpoint/offline/retry |
| Sampling / recording mode | native owns it | Flutter must replicate |
| Reuses proven infra | yes (all of it) | no (rebuild it) |
| Cross-team dependency | yes (esp. iOS) | no (ships solo) |

**Pivotal question B1 — *will the native iOS/Android agents accept and upload
Flutter-produced rrweb blobs?* — is answered YES:** we will expose the two
native additions that make it so (a config *getter* and an event *ingest*
API). That settles transport, config source, and sampling ownership together.

**What remains genuinely open is now API *design*, not architecture** — the
exact shape of the native config getter + ingest API (the "Native API surface"
CDD), plus the masking details in §E/§F. The masking *engine* (Flutter-side
redaction — widgets, marker, resolver, redaction rendering, touch-drop, tests)
is unaffected by any of this: it was always pure Dart and can be built
independently. See §4.

### A. Product / Strategy

- **A1. Is this targeting a shipped release, and on what timeline?** Drives
  how aggressively to kick off native-team coordination (see C/D).
- **A2. Scope of v1 fidelity.** Minimum bar to ship: is masked-but-correct
  structure enough, or are image pixels + icons required for v1?
- **A3. Web?** Session replay is mobile-only here (Flutter web → browser
  agent). Confirm we're not expected to cover Flutter web.

### B. Transport — **DECIDED: native-backed (2026-06-25)**

We produce correct rrweb events in Dart; how they reach New Relic is now
settled (see §2.5).

- **B1. Will the native iOS/Android agents accept and upload Flutter-produced
  rrweb blobs? — DECIDED: yes.** We will add a public native API like
  `recordSessionReplayEvent(json, timestamp)` that feeds the existing native
  uploader (gzip, batching, offline storage, the `sessionreplay` endpoint,
  retry); Flutter just forwards events, and Dart fully defers sampling to
  native. **Requires native-agent-team work** (no such API exists today) — now
  in scope rather than hypothetical, and the subject of the "Native API
  surface" CDD. The rejected alternative (a Flutter-side uploader that
  duplicates native infra and replicates sampling) is recorded in §2.5.
- **B2. ~~If a Dart uploader is needed~~ — moot on the native-backed path.**
  The Dart-uploader fallback, and its open question of the exact session-replay
  ingest endpoint + auth header, is only revisited if we ever need to ship
  before the native API lands.

### C. Native-agent teams (iOS + Android)

*Now committed work items on the chosen native-backed path (§2.5/§B1), not
contingent explorations: **C2** is the transport/ingest API, **C1** the config
bridge. We have repo access and will implement both; the remaining "decision"
is API design, captured in the Native API surface CDD.*

- **C1. Masking **config bridge****: a MethodChannel
  `getSessionReplayConfiguration` returning the resolved
  `{enabled, mode, recordingMode, 4 mask booleans, maskedClasses[],
  unmaskedClasses[], maskedKeys[], unmaskedKeys[]}`, plus a harvest-update
  push. No such bridge exists in the Flutter plugin today. **Readability is
  asymmetric** (verified in source):
  - **Android — self-serviceable now.** `AgentConfiguration.getSessionReplayConfiguration()`
    is `public` on a public class (`AgentConfiguration.java:436`), returning
    the resolved `SessionReplayConfiguration`. The plugin already depends on
    the android-agent, so this is a **plugin-only addition, no agent-team
    work** (one detail to confirm: obtaining the live `AgentConfiguration`
    instance). Prototypable immediately.
  - **iOS — blocked on the agent team.** The public `NewRelic.h` exposes only
    the mask/record APIs — **no config getter.** The resolved config lives in
    `NRMAHarvesterConfiguration` / `NRMAHarvestController`, which are **not in
    the public umbrella header**, so a released-framework consumer can't reach
    them. iOS needs a new public getter (e.g. `+ (NSDictionary*) sessionReplayConfiguration`).
  - So C1 is the real iOS long-lead item, while Android can validate
    end-to-end server config early.
- **C2. The `recordSessionReplayEvent` ingest API** (the transport half of the
  axis; same as B1). Required only on the native-backed path; needed on both
  platforms.

### D. Recording mode & sampling ownership

- **D1. CONFIRMED.** Recording mode (`off`/`error`/`full`) and sampling are
  **owned by native** — Dart just consumes the resolved mode to decide whether
  to run the capture loop. This holds because native uploads the blobs (B1
  decided **yes**, §2.5); the "Flutter replicates sampling" branch is off the
  table.

### E. Masking / privacy (detail in `SESSION_REPLAY_MASKING.md`)

- **E1. Build order:** build the **Dart masking engine first**
  (widgets + resolver + redaction + tests, driven by startup-config flags,
  **privacy-on by default**) and wire the native server-config bridge (C1)
  after? Or require the bridge up front? *Recommendation: Dart engine first —
  it's pure Dart, fully testable now, and unblocks privacy-by-default without
  waiting on native.*
- **E2. TextField (input) when explicitly *unmasked* in custom mode:** emit
  the real typed text (matches native), or always withhold user input for
  safety? *Recommendation: withhold unless explicitly unmasked.*
- **E3. Marker mechanism:** back the `NRMaskedRegion`/`NRUnmaskedRegion`/
  `NRBlock`/`NRMaskKey` widgets with a **custom `RenderObject`** the walker
  detects by type (vs an Element-tree side-map). *Recommendation: custom
  RenderObject — robust, no Element back-pointer needed.*
- **E4. `nrKey`** = a dedicated NR field, **not** Flutter's `Widget.key`
  (avoid clobbering app keys). Confirm in API review.
- **E5. Class matching** can only match the **concrete widget runtimeType**
  (Flutter has no cheap runtime supertype chain). Native walks the superclass
  chain. Acceptable limitation? Document it.
- **E6. Config delivery:** native→Dart **push** on harvest update (cleaner,
  more native plumbing) vs Dart **polls** at startAgent + timer.

### F. Backend team — confirm intended *defaults*

Important framing (verified in source): **these disagreements are
default-only.** When the server's `session_replay` block *contains* a field,
both platforms use the server value (iOS reads it at
`NRMAHarvesterConfiguration.m:209/242/196`; Android deserializes present keys
via GSON) — so they **converge once the server speaks.** The defaults bite
only in two windows: before the first `/connect` response, or when a server
response omits a specific field. Worth pinning the intended value anyway,
because each platform is **internally inconsistent**:

- **F1. Masking `mode` default.** iOS: present-block-without-`mode` →
  `"default"` (`m:212`); no-config / hardcoded-default paths → `"custom"`
  (`m:303`, `m:354`). Android: `SessionReplayConfiguration.java:75` = `"default"`
  but `MobileSessionReplayConfiguration.java:77` = `"custom"`. Both platforms
  split.
- **F2. `maskAllUserTouches` default.** iOS: present-block-without-key →
  `false` (`m:246`); no-config/default paths → `true` (`m:306/358`). Android:
  `SessionReplayConfiguration.java:78` = `false` vs
  `MobileSessionReplayConfiguration.java:80` = `true`. Both platforms split.
- **F3. `error_sampling_rate` default.** All config objects default `100.0`;
  the divergence is iOS-only at *read* time — `isSessionReplayErrorSampled`
  starts `0.0` and overwrites only if config isn't nil
  (`NewRelicAgentInternal.m:1486-1488`), so error sampling is effectively 0
  before the first harvest. (Related: full `samplingRate` defaults also differ
  — Android `10.0` vs `0.0` across its two config classes.)

*Our plan standardizes Flutter to: mode=`custom`, touches=`false`. Confirm.*

**Note for Flutter specifically:** because Flutter *reads* the
native-resolved config (C1) rather than resolving the server response itself,
for an *omitted* field it would **inherit whichever default the underlying
native agent picked** — i.e. it would reproduce the per-platform split, not
fix it. To be consistent across platforms regardless, Flutter must apply its
*own* standardized default for those fields instead of trusting the
native-resolved value when the field was absent.

*(Removed from an earlier draft after source verification: a claimed
"union vs replace" unmask divergence — iOS's `addUnmasked*` actually appends
with dedup, seeded from local, so both platforms effectively **union**; the
iOS "replace" code comment is stale. And a claimed `unmask` vs legacy
`un-mask` typo — no such literal exists; the research conflated the
`"nr-unmask"` view-tag with the `"unmask"` rule-type key.)*

### G. Visual fidelity (design choices, deferrable)

- **G1. Images**: rasterize `RenderImage` → PNG → base64 `<img src>` (exactly
  how native does it), default-masked, hash-cached. Accept the "blank for one
  frame while the async encode completes" tradeoff?
- **G2. Icons**: native **rasterizes** icon glyphs (treats them as images)
  rather than embedding fonts. Do the same (rasterize the glyph), or embed the
  Material/Cupertino font? *Recommendation: rasterize — font-agnostic, matches
  native, generalizes to CustomPaint.*
- **G3. PlatformViews** (maps, webviews, native ads) and **CustomPaint**
  (charts, custom drawing): rasterize the subtree, or leave as a placeholder
  box? Rasterizing arbitrary subtrees needs a `RepaintBoundary`/`PictureRecorder`
  pass (more work).

  **Verified (2026-09-17): today it's already "placeholder box," by accident,
  not by choice.** `ThingyRegistry.classify()` (`thingy_registry.dart`) has no
  mapper for `RenderAndroidView`/`RenderUiKitView`; it falls through to the
  generic `box` default. The walker still emits a correctly positioned/sized
  `IRNode`, but styleless and childless — a silent blank rectangle where the
  real native content was. Not a crash, not flagged anywhere — just missing.

  **Why "add a thingy" can't fix this:** every existing thingy reads Dart-side
  data Flutter already owns (`RenderParagraph.text`, `RenderDecoratedBox.decoration`,
  etc.) — the semantic content exists as a plain property because Flutter's own
  paint pipeline needs it to render. A PlatformView has none of that: the real
  content is a native `View`/`UIView` hierarchy composited by an entirely
  different rendering system, invisible to the Dart render tree. There's
  nothing for a thingy to read.

  **Proposed fix — a native "capture this view" API (plugin-native, not agent
  work):** at capture time, call a plugin-native method (Swift/Kotlin in
  `ios/newrelic_mobile` / `android/...` of *this* repo — no dependency on
  `newrelic-ios-agent`/`newrelic-android-agent`) keyed by the PlatformView's
  native `viewId`, which:
  1. Screenshots just that view — iOS `UIView.drawHierarchy(in:afterScreenUpdates:)`
     (uniform, since iOS PlatformViews are always true UIKit composition);
     Android `PixelCopy`/`View.draw(canvas)` (needs a per-composition-mode
     check — Texture Layer / Virtual Display / Hybrid Composition differ in
     how cheaply pixels are reachable).
  2. Returns the bytes over the existing MethodChannel.
  3. Dart splices them in as a base64 `<img>` at that node's bounds — same
     encoding path as G1 — **default-masked** (content unknown, could be
     arbitrarily sensitive) and hash-cached (screenshotting is comparatively
     expensive; must not run unconditionally on every capture tick).

  The same question extends to **CustomPaint**: `RenderCustomPaint` *is*
  Dart-owned (it has a `painter`), but replaying arbitrary custom drawing
  isn't a thingy-shaped problem either — the paint commands are a `Canvas` op
  stream, not semantic content. Likely wants the same rasterize-and-embed
  treatment as PlatformViews, not a bespoke mapper.

  **A cleaner alternative, symmetric with the hybrid-app fix in
  `SESSION_REPLAY_NATIVE_ROADMAP.md` §11:** instead of blocking the frame
  encode on an inline base64 `<img>`, the Dart walker could emit a generic
  "content recorded elsewhere — correlate by slot id" placeholder node for
  the PlatformView (mirroring the slot-id placeholder pattern verified in
  §11), while the plugin-native screenshot call tags its output with that
  same slot id. This decouples the screenshot's timing from the frame encode
  (useful since screenshotting is comparatively expensive)
  and reuses one correlation primitive for both directions of the
  native/Flutter mixing problem — content outside Flutter (§11) and native
  content inside Flutter (here) — rather than two unrelated mechanisms.

### H. Interaction fidelity (deferrable)

- **H1. True scroll (rrweb `source=3`)**: today a scroll churns many
  adds/removes and trips the full-snapshot resync repeatedly. Emit real scroll
  events instead for cheap, faithful scrolling? (Larger change.)

### I. Player conformance (low risk, worth confirming)

- **I1.** We validated incremental mutations against the live rrweb player
  (headless). Confirm the production **NR1 session-replay player** renders our
  mutations identically (it should — same rrweb engine). Specific assumptions
  to spot-check: mid-list `nextId` inserts, add-of-existing-id-as-move,
  top-of-subtree-only removes.

### J. Upstream build fixes (FYI — may warrant separate PRs)

While getting the example app to run we fixed real, pre-existing build
breakages (not session-replay-specific):

- iOS: duplicate plugin folder reference in `Runner.xcodeproj` (broke SPM);
  Pods `IPHONEOS_DEPLOYMENT_TARGET` below the supported floor.
- Android: AGP/Gradle/`compileSdk` too old for Flutter 3.44
  (`androidx.core:1.18` needs AGP ≥ 8.9.1 / compileSdk 36); a **gitignored
  `network_security_config.xml`** referenced unconditionally by the manifest
  (fresh clones fail AAPT — latent since 2022).

These are committed on the branch; the team may want them as standalone PRs
to `main`.

### K. Performance / threading — **deferrable, Dart-only**

- **K1. Offload the processor stage to a background isolate.** Verified
  (2026-09-18): `SessionReplay.startSessionReplay`'s tick loop
  (`session_replay.dart`) runs the entire pipeline — `RenderWalker.walk`,
  `FrameProcessor`'s diff, and `FullSnapshotBuilder`/`IncrementalDiffGenerator`
  encode, plus `jsonEncode` — synchronously on the main isolate, once per
  tick (default 1/s). No `Isolate.spawn`/`compute()` anywhere in
  `lib/src/session_replay/`.

  The *walk* is unavoidably main-isolate for anyone — `RenderObject`s can't
  be touched off the UI thread. An alternative Flutter session-replay
  implementation's public source documents the same constraint on its own
  walk step ("called on the main thread"). The difference is what happens
  *after* the walk: that implementation hands the raw snapshot to a
  persistent background isolate for the wireframe-build/serialize step
  (confirmed by inspecting its public source — see
  `SESSION_REPLAY_NATIVE_ROADMAP.md` §11's research trail); ours does that
  step inline, on the main isolate, every tick.

  **Current risk is low but unmeasured at scale.** At the baseline in §1
  (~190 nodes, 1.8ms p95 iOS / ~3.6ms Android), this is small against a
  16.67ms frame budget and fires once per second, not every frame — unlikely
  to be visible today. Unmeasured: screens with far more nodes (long lists,
  deep trees), where the diff+encode+JSON cost scales up and could start
  eating a meaningful slice of that one frame's budget each second — a
  periodic micro-stutter, worse on low-end devices.

  **Recommendation:** move the diff/encode/JSON stage (not the walk) to a
  persistent background isolate, mirroring that same pattern. The `IRNode`
  tree the walk produces is plain data (bounds, strings, style, children) —
  should cross an isolate boundary cleanly. Deferred until the scaling case
  is actually measured; this is a known *unverified risk*, not a known
  problem today.

### L. Capture tree choice — RenderObject vs Element tree (open, revisit-worthy)

- **L1.** We walk the `RenderObject` tree (§2.1); an alternative Flutter
  session-replay implementation walks the `Element` tree instead, matching
  on the real widget instance (`element.widget`) rather than the concrete
  `RenderObject` subtype. This wasn't a deliberated sub-choice when §2.1 was
  decided — "render-tree walk" was compared against native-capture/
  screenshot/semantics-tree as the four top-level options; which *Flutter*
  tree to walk within that choice was never itemized.
- **What Element-tree access would fix:** the exact problem
  `SESSION_REPLAY_MASKING.md`'s marker mechanism had to work around — "no
  RenderObject→Element back-pointer in release" — is native to
  RenderObject-tree walking. Element-tree walking has that data for free
  (`element.widget`), and additionally exposes full widget-level properties
  never present on a RenderObject (that implementation's Material-widget
  recorder reads `Material.elevation`/`surfaceTintColor` directly —
  properties `RenderPhysicalShape` doesn't carry).
- **What it would cost:** the Element tree is denser (every composing/wrapper
  widget gets a node, most contributing nothing visual) — more traversal
  overhead per frame; and geometry still has to come from the associated
  `RenderObject` when one exists, so Element-tree walking doesn't remove the
  RenderObject dependency, it adds a second tree on top of it.
- **Not a blocking question.** Our marker-RenderObject workaround
  (`RenderNRPrivacy`) already ships and works; this is a "would a rewrite buy
  us enough" question, not something gating current work. Worth revisiting
  only if a future capability specifically needs widget-level data no
  RenderObject carries — e.g. recognizing named Material/Cupertino
  components as first-class types rather than by their generic backing
  RenderObject.

---

## 4. Suggested immediate path

1. **Build the Dart masking engine now** (E1) — privacy-on by default, fully
   testable, no native dependency.
2. **In parallel, design + land the native API surface** (§B1/§C1/§C2): the
   public config getter (iOS especially) and the `recordSessionReplayEvent`
   ingest hook. This is the "Native API surface for Flutter Session Replay" CDD
   and the long-lead cross-team work — now decided (native-backed, §2.5), so it
   moves from *conversation* to *implementation*.
3. **Defer** image/icon rasterization (G) and true scroll (H) until after
   masking lands.
