import 'package:flutter/widgets.dart';

import '../ir/ir_node.dart';
import '../masking/class_rule_targets.dart';
import '../masking/config_source.dart';
import '../masking/mask_resolver.dart';
import '../masking/session_replay_masking_config.dart';
import '../rrweb/emitted_tree.dart';
import '../rrweb/event.dart';
import '../rrweb/full_snapshot_builder.dart';
import '../rrweb/incremental_diff_generator.dart';
import 'node_id_registry.dart';
import 'render_walker.dart';

/// Turns a stream of captured IR frames into rrweb events: a Meta +
/// FullSnapshot on the first frame, then IncrementalSnapshot mutations for
/// each subsequent frame. Mirrors the native agents' SessionReplayFrameProcessor.
///
/// Re-emits a fresh FullSnapshot (rather than a diff) when the viewport size
/// changes, or when a diff would be so churny that a full resync is cheaper
/// and safer (the op-amplification escape hatch — bounds the cost of large
/// subtree moves, which rrweb has no reparent primitive for).
class FrameProcessor {
  final FullSnapshotBuilder _builder = FullSnapshotBuilder();
  final IncrementalDiffGenerator _diff = IncrementalDiffGenerator();

  final String href;

  /// If a diff's total mutation count exceeds this fraction of the frame's
  /// node count, emit a FullSnapshot instead.
  final double fullSnapshotOpRatio;

  /// Max age (ms) of the last FullSnapshot before the next frame is forced to
  /// be a fresh FullSnapshot instead of a diff. This keeps a recent base within
  /// a rolling buffer window (error mode), so the buffered events are always
  /// renderable. `<= 0` disables it (the default) — in full mode every event is
  /// uploaded, so periodic full snapshots would be pure overhead; error-mode
  /// capture sets this below the buffer window (e.g. 10 000 for a 15 s window).
  /// Independent of the size-change and churn triggers, which are always on.
  final int maxFullSnapshotIntervalMs;

  /// Resolved base masking config applied while walking. Defaults privacy-on.
  /// The programmatic `add*` lists are unioned in per-frame via
  /// [SessionReplayConfigSource.effective].
  final SessionReplayMaskingConfig maskingConfig;

  EmittedTree? _last;
  Size? _lastViewport;
  int? _lastFullTimestamp;
  List<IRRect> _touchBlockRects = const [];

  /// Global-coordinate rects (blocked / touch-masked regions) from the last
  /// captured frame, for the touch handler to hit-test.
  List<IRRect> get touchBlockRects => _touchBlockRects;

  /// Persistent across frames — owned here so callers cannot accidentally pass
  /// a fresh per-frame registry (which would make every node look new every
  /// frame). Use [idRegistry] when capturing for this processor.
  NodeIdRegistry _registry = NodeIdRegistry();
  NodeIdRegistry get idRegistry => _registry;

  FrameProcessor({
    this.href = 'flutter://app',
    this.fullSnapshotOpRatio = 0.5,
    this.maxFullSnapshotIntervalMs = 0,
    SessionReplayMaskingConfig maskingConfig =
        SessionReplayMaskingConfig.privacyOnByDefault,
  }) : maskingConfig = maskingConfig;

  /// Captures the live frame through the owned persistent registry and
  /// processes it. This is the intended driver — it makes the stable-id
  /// contract automatic.
  List<RrwebEvent> processCurrentFrame({required int timestamp}) {
    final rootElement = WidgetsBinding.instance.rootElement;
    final root = rootElement?.renderObject;
    if (root == null) return const [];
    final config = SessionReplayConfigSource.effective(maskingConfig);
    final walker = RenderWalker(
      idRegistry: _registry,
      resolver: MaskResolver(config),
      classTargets: classRuleTargetsFor(rootElement!, config),
    );
    final ir = walker.walk(root);
    if (ir == null) return const [];
    _touchBlockRects = walker.touchBlockRects;
    return processFrame(ir, timestamp: timestamp);
  }

  /// Processes one captured frame. Returns the events to emit:
  /// `[Meta, FullSnapshot]` on a full frame, `[IncrementalSnapshot]` on a
  /// diff, or `[]` when nothing changed.
  List<RrwebEvent> processFrame(IRNode ir, {required int timestamp}) {
    final emitted = _builder.buildEmitted(ir);
    final viewport = _builder.viewportOf(ir);

    final isFirst = _last == null;
    // Compare at integer-pixel resolution to match the Meta/CSS dimensions
    // (which are emitted via toInt()); sub-pixel jitter shouldn't force a
    // full resync.
    final resized = _lastViewport != null && !_sameViewport(_lastViewport!, viewport);
    if (isFirst || resized) {
      // New base + viewport → Meta + FullSnapshot.
      return _emitFull(emitted, viewport, timestamp, withMeta: true);
    }

    // Max-interval safety net: force a fresh FullSnapshot once the last one has
    // aged past the configured window, so a rolling error-mode buffer always
    // retains a renderable base. This path only runs in error mode
    // (maxFullSnapshotIntervalMs > 0); the forced full carries a Meta so any
    // checkpoint the buffer prunes down to is a renderable [Meta, FullSnapshot].
    if (maxFullSnapshotIntervalMs > 0 &&
        _lastFullTimestamp != null &&
        timestamp - _lastFullTimestamp! >= maxFullSnapshotIntervalMs) {
      return _emitFull(emitted, viewport, timestamp, withMeta: true);
    }

    final mut = _diff.generateMutations(_last!, emitted);

    if (mut != null) {
      final ops = mut.adds.length +
          mut.removes.length +
          mut.texts.length +
          mut.attributes.length;
      if (ops > emitted.byId.length * fullSnapshotOpRatio) {
        // Too churny to be worth an incremental — resync with a full snapshot.
        // In error mode (interval > 0) the resync carries a Meta so a
        // resync-anchored buffer checkpoint stays renderable; in full mode the
        // viewport is unchanged so no Meta is needed.
        return _emitFull(emitted, viewport, timestamp,
            withMeta: maxFullSnapshotIntervalMs > 0);
      }
    }

    _last = emitted;
    _lastViewport = viewport;
    if (mut == null) return const [];
    return [IncrementalSnapshotEvent.mutation(timestamp: timestamp, data: mut)];
  }

  /// Emits a FullSnapshot (optionally preceded by a Meta when the viewport
  /// changed), and records it as the new base + full-snapshot checkpoint.
  List<RrwebEvent> _emitFull(
    EmittedTree emitted,
    Size viewport,
    int timestamp, {
    required bool withMeta,
  }) {
    _last = emitted;
    _lastViewport = viewport;
    _lastFullTimestamp = timestamp;
    final full = _builder.assemble(emitted, viewport, timestamp: timestamp);
    if (!withMeta) return [full];
    return [
      MetaEvent(
        timestamp: timestamp,
        href: href,
        width: viewport.width.toInt(),
        height: viewport.height.toInt(),
      ),
      full,
    ];
  }

  /// Forget all state — the next frame becomes a fresh FullSnapshot with a
  /// fresh id namespace. Call when a new session begins.
  void reset() {
    _last = null;
    _lastViewport = null;
    _lastFullTimestamp = null;
    _touchBlockRects = const [];
    _registry = NodeIdRegistry();
  }

  bool _sameViewport(Size a, Size b) =>
      a.width.toInt() == b.width.toInt() && a.height.toInt() == b.height.toInt();
}
