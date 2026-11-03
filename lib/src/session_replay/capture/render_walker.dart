import 'package:flutter/rendering.dart';

import '../ir/ir_node.dart';
import '../ir/ir_style.dart';
import '../masking/mask_resolver.dart';
import '../masking/privacy_context.dart';
import '../masking/privacy_widgets.dart';
import '../masking/session_replay_masking_config.dart';
import 'node_id_registry.dart';
import 'thingy/thingy_registry.dart';

class RenderWalker {
  final ThingyRegistry registry;
  final NodeIdRegistry idRegistry;
  final MaskResolver resolver;

  /// Global-coordinate bounds of nodes whose touches must be suppressed
  /// (blocked subtrees + explicit touch-mask regions), collected during the
  /// walk for the pointer handler to hit-test. Global sampling
  /// (`maskAllUserTouches`) is handled directly in touch capture, not here, to
  /// keep this list small.
  final List<IRRect> touchBlockRects = <IRRect>[];

  /// Render objects produced by widgets that match a class rule, from
  /// `classRuleTargets` (`true` = mask, `false` = unmask). Applied to the
  /// whole subtree below each one.
  final Map<RenderObject, bool> classTargets;

  RenderWalker({
    ThingyRegistry? registry,
    NodeIdRegistry? idRegistry,
    MaskResolver? resolver,
    this.classTargets = const <RenderObject, bool>{},
  })  : registry = registry ?? ThingyRegistry.defaults(),
        idRegistry = idRegistry ?? NodeIdRegistry(),
        // Fail-closed: with no resolver wired, everything is privacy-on.
        resolver = resolver ??
            const MaskResolver(SessionReplayMaskingConfig.privacyOnByDefault);

  IRNode? walk(RenderObject root) => _walk(root, PrivacyContext.root);

  IRNode? _walk(RenderObject node, PrivacyContext ctx) {
    if (node is RenderOffstage && node.offstage) return null;

    final classRule = classTargets[node];
    if (classRule != null) ctx = ctx.push(classMask: classRule);

    // Privacy marker: fold its flags into the context and treat it as a
    // passthrough. We never allocate an IRNode for the marker itself — a
    // RenderProxyBox shares its child's bounds, so emitting one would duplicate
    // the child's box.
    if (node is RenderNRPrivacy) {
      final childCtx = ctx.push(
        block: node.block,
        mask: node.mask,
        nrKey: node.nrKey,
        maskApplicationText: node.maskApplicationText,
        maskUserInputText: node.maskUserInputText,
        maskAllImages: node.maskAllImages,
        maskAllUserTouches: node.maskAllUserTouches,
      );
      final kids = <IRNode>[];
      node.visitChildren((child) {
        final ir = _walk(child, childCtx);
        if (ir != null) kids.add(ir);
      });
      if (kids.isEmpty) return null;
      if (kids.length == 1) return kids.first;
      return IRNode(
        type: 'passthrough',
        renderType: node.runtimeType.toString(),
        children: kids,
        id: idRegistry.idFor(node),
      );
    }

    final bounds = _boundsOf(node);
    final result = registry.classify(node);
    final irType = bounds == null ? 'passthrough' : result.type;

    // Resolve masking, fail-closed: any error masks (blocks if under a block).
    MaskDecision decision;
    try {
      decision = resolver.resolve(
        node: node,
        irType: irType,
        renderType: node.runtimeType.toString(),
        ctx: ctx,
      );
    } catch (_) {
      decision =
          MaskDecision(masked: true, blocked: ctx.blocked, touchMasked: true);
    }

    // A blocked node is an opaque leaf — do not descend into it.
    final children = <IRNode>[];
    if (!decision.blocked) {
      if (_isNavigatorOverlay(node)) {
        // Navigator's overlay stack — keep only the topmost entry. Avoids
        // capturing previous routes still alive in the stack (e.g., kept on
        // for Cupertino back-swipe parallax). Misses transparent-barrier
        // overlays and snackbars layered above the top route; revisit when
        // those cases appear.
        RenderObject? topmost;
        node.visitChildren((c) {
          topmost = c;
        });
        if (topmost != null) {
          final ir = _walk(topmost!, ctx);
          if (ir != null) children.add(ir);
        }
      } else {
        node.visitChildren((child) {
          final ir = _walk(child, ctx);
          if (ir != null) children.add(ir);
        });
      }
    }

    if (bounds == null && children.isEmpty) return null;

    // Allocate a textId iff a text child is emitted, based on the RAW text
    // (never the masked string) so masking a node stays a pure text-content
    // change in the diff, not an add/remove. 'editable' is included now that
    // masking exists: input is masked to '*'×len by default, with real text
    // emitted only when explicitly unmasked.
    final isTextBearing = bounds != null &&
        (result.type == 'paragraph' ||
            result.type == 'icon' ||
            result.type == 'editable') &&
        (result.text?.isNotEmpty ?? false);

    // Clipping render objects (scroll viewports, clip rects) must emit
    // overflow:hidden so their content can't paint outside the box — e.g. a
    // scrolled list over the app bar.
    final style = bounds == null
        ? IRStyle.empty
        : (_clips(node)
            ? result.style.copyWith(overflow: 'hidden')
            : result.style);

    // Record touch-suppression rects for blocked subtrees + explicit
    // touch-mask regions (the global flag is checked in touch capture).
    if (bounds != null && (decision.blocked || (ctx.typeTouch ?? false))) {
      touchBlockRects.add(bounds);
    }

    // An id is allocated for every walked node, including passthroughs the
    // encoder later flattens away; the content id space is deliberately
    // sparse and traversal-ordered, not output-contiguous.
    return IRNode(
      type: irType,
      renderType: node.runtimeType.toString(),
      bounds: bounds,
      text: result.text,
      style: style,
      children: children,
      id: idRegistry.idFor(node),
      textId: isTextBearing ? idRegistry.textIdFor(node) : null,
      masked: decision.masked,
      blocked: decision.blocked,
    );
  }

  bool _clips(RenderObject node) =>
      node is RenderClipRect ||
      node is RenderClipRRect ||
      node is RenderClipOval ||
      node is RenderClipPath ||
      node is RenderViewport;

  bool _isNavigatorOverlay(RenderObject node) {
    final name = node.runtimeType.toString();
    return name == '_RenderTheater' || name == '_RenderTheatre';
  }

  IRRect? _boundsOf(RenderObject node) {
    if (node is! RenderBox) return null;
    if (!node.hasSize || !node.attached) return null;
    try {
      final origin = node.localToGlobal(Offset.zero);
      return IRRect(origin.dx, origin.dy, node.size.width, node.size.height);
    } catch (_) {
      return null;
    }
  }
}
