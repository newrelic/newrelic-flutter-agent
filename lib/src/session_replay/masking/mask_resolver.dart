import 'package:flutter/rendering.dart';

import 'privacy_context.dart';
import 'session_replay_masking_config.dart';

/// The per-node masking outcome.
///
/// - [masked]: redact this node's content (text → `'*'×len`, image → grey box).
/// - [blocked]: this node becomes an opaque childless leaf (no content, no
///   descendants captured).
/// - [touchMasked]: pointer events over this node's bounds are dropped.
///   Orthogonal to [masked] — content masking never suppresses touches on its
///   own; only a block, a touch override, or the global flag does.
class MaskDecision {
  final bool masked;
  final bool blocked;
  final bool touchMasked;

  const MaskDecision({
    required this.masked,
    required this.blocked,
    required this.touchMasked,
  });
}

/// Resolves the [MaskDecision] for a single node from its accumulated
/// [PrivacyContext] and the resolved [SessionReplayMaskingConfig].
///
/// The precedence chain (SESSION_REPLAY_MASKING.md) is, first-match-wins, with
/// mask beating unmask at the same tier:
///
/// 1. BLOCK (any mode)
/// 2. password / obscureText (any mode) — always masked, cannot be unmasked
/// 3. MODE GATE: in `default_` mode, mask purely by forced per-type globals and
///    skip the rest
/// 4. mask marker · 5. masked key · 6. masked class
/// 7. unmask marker · 8. unmasked key · 9. unmasked class
/// 10. inherited ancestor mask (subsumed by 4/7 given [PrivacyContext.push])
/// 11. per-region type override · 12. global server type bool
/// 13. fallback → mask (fail-closed)
class MaskResolver {
  final SessionReplayMaskingConfig config;

  const MaskResolver(this.config);

  bool _isPassword(RenderObject node) =>
      node is RenderEditable && node.obscureText;

  /// Built-in keys honored without any rule, matching the native agents:
  /// exact (iOS and Android) or a `.nr-mask` style suffix (iOS).
  static bool _isBuiltInKey(String? key, String builtIn) =>
      key != null && (key == builtIn || key.endsWith('.$builtIn'));

  MaskDecision resolve({
    required RenderObject node,
    required String irType,
    required String renderType,
    required PrivacyContext ctx,
  }) {
    // touch is orthogonal to content masking.
    final bool touch =
        ctx.blocked ? true : (ctx.typeTouch ?? config.maskAllUserTouches);
    MaskDecision mask() =>
        MaskDecision(masked: true, blocked: false, touchMasked: touch);
    MaskDecision show() =>
        MaskDecision(masked: false, blocked: false, touchMasked: touch);

    // 1. BLOCK.
    if (ctx.blocked) {
      return const MaskDecision(masked: true, blocked: true, touchMasked: true);
    }

    // 2. PASSWORD / obscured input — always masked, beats mode gate and unmask.
    if (_isPassword(node)) return mask();

    // 3. MODE GATE — default mode masks purely by forced per-type globals.
    if (config.mode == SessionReplayMaskingMode.default_) {
      return _maskByType(irType, forced: true) ? mask() : show();
    }

    // --- custom mode: full chain ---

    // 4. mask marker.
    if (ctx.maskMarker == true) return mask();
    // 5. masked key: the built-in `nr-mask` (as on native iOS/Android) or a
    //    key on the masked list.
    if (_isBuiltInKey(ctx.nrKey, 'nr-mask') ||
        (ctx.nrKey != null && config.maskedKeys.contains(ctx.nrKey))) {
      return mask();
    }
    // 6. masked class: inside a widget matched by a masked class rule, or this
    //    render object's own concrete runtimeType.
    if (ctx.classMask == true || config.maskedClasses.contains(renderType)) {
      return mask();
    }
    // 7. unmask marker.
    if (ctx.maskMarker == false) return show();
    // 8. unmasked key: the built-in `nr-unmask` or a key on the unmasked list.
    if (_isBuiltInKey(ctx.nrKey, 'nr-unmask') ||
        (ctx.nrKey != null && config.unmaskedKeys.contains(ctx.nrKey))) {
      return show();
    }
    // 9. unmasked class (widget class rule or render runtimeType).
    if (ctx.classMask == false || config.unmaskedClasses.contains(renderType)) {
      return show();
    }
    // 10. inherited ancestor mask — kept nearest by push(), so already handled
    //     by tiers 4/7. (Intentional no-op; retained for spec fidelity.)
    // 11. per-region type override.
    final bool? override = _typeOverride(irType, ctx);
    if (override != null) return override ? mask() : show();
    // 12. global server type bool (13. fallback folds in: unknown type → mask).
    return _maskByType(irType, forced: false) ? mask() : show();
  }

  /// Whether a content type is masked by the global/forced booleans.
  /// Unknown types fail closed (masked). `forced` is unused in the result but
  /// documents that tier 3 and tier 12 share the same type→bool mapping.
  bool _maskByType(String irType, {required bool forced}) {
    switch (irType) {
      case 'paragraph':
      case 'icon':
        return config.maskApplicationText;
      case 'editable':
        return config.maskUserInputText;
      case 'image':
        return config.maskAllImages;
      case 'box':
      case 'passthrough':
        return false;
      default:
        return true; // fail-closed: unknown/unclassified content → masked
    }
  }

  bool? _typeOverride(String irType, PrivacyContext ctx) {
    switch (irType) {
      case 'paragraph':
      case 'icon':
        return ctx.typeText;
      case 'editable':
        return ctx.typeInput;
      case 'image':
        return ctx.typeImage;
      default:
        return null;
    }
  }
}
