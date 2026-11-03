# Session Replay — Masking / Privacy Spec

How the native iOS/Android agents implement session-replay masking, and the
plan to mirror it in the Flutter agent. Derived from reading the native
sources (iOS `newrelic-ios-agent`, Android `newrelic-android-agent`, plus the
React Native widget pattern). This is the gathered spec; implementation
follows the sequenced plan at the end.

## Two orthogonal "modes" — don't conflate

- **Recording mode** = `off | error | full`, computed from sampling rates.
  **Owned entirely by the native agent.** Flutter does not recompute it; it
  consumes the native-resolved mode to decide *whether to run the capture
  loop at all*. Governs WHEN frames are sent.
- **Masking mode** = `"default" | "custom"` (config string). Governs WHAT is
  redacted. This is the subject of this doc.

## Two-layer architecture

- **Native owns**: server-config resolution (from the `/connect` harvest
  response), sampling + recording-mode, and blob upload.
- **Dart owns**: the RenderObject-tree walk and per-widget masking
  application (redaction happens in Dart before events leave the device).
- **Bridge**: carries the native-resolved masking config + recording mode
  from native → Dart at `startAgent` and on each harvest update.

## Server-driven config (resolved natively, delivered to Dart)

All of these come from `configuration.session_replay` in the harvest
response (iOS `NRMAHarvesterConfiguration`; Android
`SessionReplayConfiguration`). Until the first `/connect` response, replay is
**off**.

| field | default | meaning |
|---|---|---|
| `enabled` | `false` | master on/off; gates everything |
| `sampling_rate` | 100 (iOS) / 10 (Android) | % of sessions in FULL mode (native-owned) |
| `error_sampling_rate` | 100 | % eligible for ERROR mode (native-owned) |
| `mode` | `custom` (std.) | masking mode: `default` vs `custom` |
| `mask_application_text` | `true` | mask static text (RenderParagraph) |
| `mask_user_input_text` | `true` | mask input text (RenderEditable) |
| `mask_all_images` | `true` | mask images (RenderImage) |
| `mask_all_user_touches` | `false` (std.) | suppress touch points |
| `custom_masking_rules` | `[]` | server class/key mask/unmask rules → expanded to four sets |

The native bridge returns, in one map: the four booleans, `enabled`, `mode`,
`recordingMode`, and the four resolved sets `maskedClasses` /
`unmaskedClasses` / `maskedKeys` / `unmaskedKeys` (custom rules already
expanded and unioned with the local programmatic lists).

NR1 override rules arrive in `custom_masking_rules` as
`{identifier: tag|class, name: [...], operator: equals, type: mask|unmask}`.
The agents already merge them into the four lists (`tag` → keys, `class` →
classes), so Dart needs no rule mapping of its own. Seen working end to end
from NR1 on both platforms in the PoC.

## Programmatic API (native → Flutter mapping)

| native | Flutter |
|---|---|
| `addSessionReplayMaskViewClass(String)` | `NewrelicMobile.instance.addSessionReplayMaskViewClass(widgetTypeName)` — forwards to native + Dart-local `maskedClasses` |
| `addSessionReplayUnmaskViewClass(String)` | `addSessionReplayUnmaskViewClass(...)` (custom mode only) |
| — (Flutter-only) | `addSessionReplayMaskViewType(Type)` / `addSessionReplayUnmaskViewType(Type)` — match by Dart `Type`, so they survive `--obfuscate`; Dart-only, nothing forwarded |
| `addSessionReplayMaskedAccessibilityIdentifier` / Android `addSessionReplayMaskViewTag` | `addSessionReplayMaskViewKey(String)` |
| `addSessionReplayUnmaskedAccessibilityIdentifier` / `addSessionReplayUnmaskViewTag` | `addSessionReplayUnmaskViewKey(String)` |
| `recordReplay` / `pauseReplay` | passthrough to native (recording control, not masking) |
| iOS per-view `maskApplicationText`/… associated objects (inherit from superview) | `NRMaskedRegion(maskApplicationText:, maskUserInputText:, maskAllImages:, maskAllUserTouches:, block:, nrKey:, child:)` |
| `nr-mask` / `nr-unmask` / `nr-block` view tag (Android) / accessibilityIdentifier (iOS) / Compose modifier; RN `NewRelicMask`/`Unmask`/`Block` | widgets `NRMaskedRegion` / `NRUnmaskedRegion` / `NRBlock` / `NRMaskKey`; built-in keys `NRMaskKey(nrKey: 'nr-mask')` / `'nr-unmask'` (see *Built-in keys*) |

**Cross-platform adaptation:** RN can tag a real native view because RN
renders to native views; Flutter renders to a canvas with no per-widget
native view to tag, so the marker must propagate **in the Dart tree**. The
marker widgets insert a private `NRPrivacyMarker` that the RenderObject
walker detects.

## Precedence model (per node, during the walk)

```
BLOCK (any mode)                              ← node/ancestor nr-block
> PASSWORD/obscureText (any mode)             ← always masked
> [MODE GATE: if "default", skip the rest;    ← privacy-by-default
   mask purely by forced type globals:
   text=true, input=true, image=true, touch=false]
> nr-mask marker            (custom mode)
> masked key  (built-in nr-mask, or local ∪ server)
> masked class (local ∪ server; widget match covers its subtree)
> nr-unmask marker
> unmasked key (built-in nr-unmask, or local ∪ server)
> unmasked class (widget match covers its subtree)
> inherited ancestor mask state
> per-widget type bool (own, else inherited NRMaskedRegion)
> global server type bool
> true (mask)                                 ← safe fallback
```

Mask beats unmask at the same tier (first-match, mask checked first).
Local + server lists **union** (standardized — Android-style).

## Masked rendering (rrweb output)

- **Text**: replace content char-for-char with `'*' * length` (preserves
  length + layout); the div keeps its real font/color CSS. No
  `data-nr-masked` on text nodes. Empty stays empty.
- **Image**: no `src`, append `background:#CCCCCC;` to style, attribute
  `data-nr-masked="image"`. On unmask transition, clear to
  `data-nr-masked=""`.
- **Block**: childless `div`, `background-color:#000000`,
  `data-nr-masked="block"`, no children captured.
- **Touch**: masked/blocked touch is **dropped** (not emitted), not redacted.

## Flutter application plan

`MaskResolver` runs **during** `RenderWalker._walk`, producing a
`MaskDecision { masked, blocked }` per node that the thingies + encoder
consume.

- **Marker detection** — the recommended approach (resolves the "no
  RenderObject→Element back-pointer in release" problem): `NRMaskedRegion`
  /`NRUnmaskedRegion`/`NRBlock`/`NRMaskKey` are backed by a **custom
  `RenderObject`** (a `RenderProxyBox` subclass, e.g. `RenderNRPrivacy`)
  carrying the privacy flags. The walker detects it **by type** directly in
  the tree and threads an accumulated `PrivacyContext` down the recursive
  `_walk` — giving ancestor inheritance for free (mirrors iOS superview /
  Android ancestor walks) with no Element lookups.
- **Class matching** is by widget class (see *Class rules* below): a pass over
  the Element tree maps each matching widget to its render object, and the
  walker applies the rule to that whole subtree. Render class names
  (`RenderParagraph`) still match the node itself.
- **Apply**: add `IRNode.masked` + `IRNode.blocked`; masked paragraph/icon →
  `'*'×len` (keeps the textId invariant); masked editable → `'*'×len` (real
  text only when explicitly unmasked); masked image → `#CCCCCC` +
  `data-nr-masked`; block → leaf node type `'block'`.
- **Incremental diff**: a mask-state flip is just a text/attribute change (or
  a `forceReplace` for box→block) — handled by the existing diff phases, no
  diff changes needed.
- **Touch**: in `startTouchCapture`, hit-test `event.position` against the
  latest EmittedTree; drop the event when the resolved node/ancestor is
  touch-masked or blocked.

## Class rules (by widget class)

Customers name widget classes (`CreditCardForm`), but the walker visits render
objects, which widgets aren't. `masking/class_rule_targets.dart` bridges that:

- Runs only when there are class rules (or registered types), once per
  capture, over the Element tree from the root.
- For each widget whose class matches, records the render object it produced
  (for a component widget, the nearest render object below it) as mask or
  unmask. Mask wins when both hit the same render object.
- `RenderWalker` pushes `PrivacyContext.classMask` at that render object, so
  the rule covers the widget's whole subtree, like a marker. The resolver
  checks it at the masked-class and unmasked-class tiers.
- Exact class name; a generic `Foo<int>` also matches `Foo`. No subclass
  matching (unlike native's superclass walk). Framework widgets (`Text`) match
  too.
- Render class names (`RenderParagraph`, the old behavior) still match the
  node's own `runtimeType`.

## Built-in keys

`nr-mask` and `nr-unmask` work as keys with no rule configured, like the
native agents (iOS accessibilityIdentifier, Android view tag / privacy tag,
Compose constants). Exact match or a dotted suffix (`checkout.nr-mask`).
Custom mode only, at the masked-key / unmasked-key tiers. Set through
`NRMaskKey(nrKey: 'nr-mask', child: …)`.

## Password and sensitive fields

Always masked, in any mode and over any unmask: any `TextField` with
`obscureText: true` (its `RenderEditable.obscureText`). That covers passwords,
PINs and CVVs, and matches native's `isSecureTextEntry` / Android password
input types. Other sensitive input (a card number in a plain field) relies on
input masking (on by default) or markers/rules. Treating `autofillHints` such
as `creditCardNumber` as always-masked is an optional follow-up.

## Masked text and diffs

Masked text is `*` × length, so a change that keeps the length produces no
diff. A masked counter with fixed-width digits records nothing between
snapshots (on Android's Roboto, for example); proportional digits can still
emit a layout change. Expected, not a capture stall.

## Obfuscated builds (`--obfuscate`)

Obfuscation renames widget and framework classes (`RenderParagraph` → `JT`,
`_RenderTheater` → `_Wfa`), so name-based class rules, local or from NR1,
can't match there. `addSessionReplayMaskViewType(Type)` /
`addSessionReplayUnmaskViewType(Type)` match by Dart `Type` and still work;
markers and keys are unaffected. Document this and steer obfuscated apps to
markers, keys or types.

**Open item:** `RenderWalker._isNavigatorOverlay` detects the navigator's
overlay by the name `_RenderTheater`. Under obfuscation that check fails and
previous routes still alive in the stack can be captured under the top route.
Needs a name-free check.

## Native bridge

Proposed; prototyped in the PoC (plugin commit `1806ac6` plus `poc/` agent
branches, all unmerged):

1. MethodChannel `getSessionReplayConfiguration` on `newrelic_mobile`:
   iOS → a new public `NewRelic.sessionReplayConfiguration()` getter (agent
   PoC branch); Android → `AgentConfiguration.getSessionReplayConfiguration()`
   + `SessionReplayModeManager`. Returns the unified map, with NR1 rules
   already merged into the lists.
2. Config delivery. Default today: Dart polls the getter (1 s, up to 30 tries)
   until the mode leaves `off`. Push, behind `debugSrConfigPush`: iOS posts
   `com.newrelic.sessionReplayConfigResolved`, Android calls
   `SessionReplay.addConfigListener`; the plugin forwards it as
   `onSessionReplayConfigResolved`. Dart reads the getter once at startup,
   then follows the callback.
3. `SessionReplay.startSessionReplay` gated on `enabled && recordingMode != off`.
4. The four `add*` APIs forward to native AND populate Dart-local sets
   immediately (no round-trip needed for the Dart walker). The two `…ViewType`
   APIs are Dart-only.

## Cross-platform inconsistencies — standardized for Flutter

These are **default-only**: when the server sends a field, both platforms use
it and converge. Each platform is internally inconsistent on the *default*
(verified — see `SESSION_REPLAY_DECISIONS.md` §F for cites), so Flutter picks
one standard:

- Masking mode default → **`custom`** (iOS leans custom; Android `SessionReplayConfiguration` defaults `default` while `MobileSessionReplayConfiguration` defaults `custom`).
- `mask_all_user_touches` default → **`false`** (touches recorded unless opted in; iOS and Android both split between `false` and `true` across code paths).

Local + server mask/unmask lists **union** on both platforms (the iOS
"replace" code comment is stale — `addUnmasked*` appends with dedup). Custom
rule type strings are `"mask"`/`"unmask"` on both (no `un-mask` typo exists —
an earlier research claim that was refuted in source). So neither of those is
a real divergence to reconcile.

Each Flutter default deviation documented in code where it applies.

## Open questions (need product / design / native-team input)

1. **~~Will the native agents upload Flutter-produced rrweb blobs?~~ —
   RESOLVED 2026-06-25: yes (native-backed).** Dart fully defers sampling to
   native and *reads* the native-resolved masking config; it does not run its
   own uploader or sampling. See `SESSION_REPLAY_DECISIONS.md` §2.5 / §B1.
2. **Marker mechanism** — built with the custom-RenderObject approach
   (`NRPrivacyMarker`). Class rules add one Element-tree pass, only when
   class rules exist (see *Class rules*). Confirm in API review.
3. **`nrKey`** is a dedicated NR field (`NRMaskKey(nrKey:)`), not Flutter's
   `Widget.key` (avoid clobbering app keys) — confirm in API review.
4. **Editable when explicitly unmasked**: emit real input text (matches native
   unmask) or keep withholding input for safety?
5. **Config push vs poll** — leaning push (cleaner; a poll can miss later
   config updates). Prototyped behind `debugSrConfigPush`; needs a "config
   resolved" callback from each agent.
6. Confirm the intended single defaults for `mask_all_user_touches` /
   `error_sampling_rate` with the backend team (native code paths disagree).
7. **Class rules under `--obfuscate`** — document the limit and steer to
   markers, keys or `…ViewType`, or find a name-free match? Subclass matching
   is also not supported.

## Sequenced implementation plan

Status: steps 2–7 are built on `feature/session-replay` (unmerged), with class
rules by widget class, the `…ViewType` APIs and the built-in keys added in
`40e6fc8`. Step 1 is prototyped (getter + push behind a flag) on unmerged PoC
branches. Tests: 124 in `test/session_replay`, including
`class_masking_test.dart` (12) and the built-in key group in
`masking_test.dart` (5).

1. **Native bridge** — `getSessionReplayConfiguration` + push + `Config` SR
   startup-hint fields forwarded in `startAgent`.
2. **Dart config models** — `SessionReplayConfig` (resolved),
   `SessionReplayLocalConfig` (programmatic lists), `SessionReplayMaskingMode`.
3. **Privacy widgets + marker** — `NRPrivacyMarker` (custom RenderObject) +
   `NRMaskedRegion`/`NRUnmaskedRegion`/`NRBlock`/`NRMaskKey`.
4. **MaskResolver + PrivacyContext** threaded through `RenderWalker._walk`.
5. **Apply masking** in IR/encoder (`IRNode.masked`/`blocked`, `'*'×len`,
   `#CCCCCC`, block node).
6. **Touch masking** — drop events over masked/blocked subtrees.
7. **Tests** — precedence, default-mode short-circuit, redaction rendering,
   touch-drop, incremental mask-flip, class rules by widget class and type,
   built-in keys.
8. **Reconcile** the standardized cross-platform deviations in code + docs.

### Decoupling note

Steps 2–7 (the **masking engine**: widgets, resolver, redaction, tests) are
**pure Dart** and can be built/tested now, driven by `Config` startup-hint
flags + the programmatic APIs, defaulting to privacy-on. Step 1 (the native
**server-config bridge**) can land after — it swaps the config *source* from
startup-hints to native-resolved. This unblocks privacy-by-default without
waiting on native-team coordination.
