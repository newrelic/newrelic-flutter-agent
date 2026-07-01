import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Render object backing the NR privacy marker widgets.
///
/// Metadata-only: it is a transparent proxy (paints its child unchanged). The
/// session-replay render-tree walker detects it **by type** and reads these
/// flags to accumulate a `PrivacyContext` for the subtree — giving ancestor
/// inheritance for free. The walker never emits an rrweb node for the marker
/// itself (it is treated as a passthrough).
class RenderNRPrivacy extends RenderProxyBox {
  RenderNRPrivacy({
    this.block = false,
    this.mask,
    this.nrKey,
    this.maskApplicationText,
    this.maskUserInputText,
    this.maskAllImages,
    this.maskAllUserTouches,
    RenderBox? child,
  }) : super(child);

  /// `NRBlock`: opaque, capture nothing inside (sticky down the subtree).
  bool block;

  /// `true` = `NRMaskedRegion`, `false` = `NRUnmaskedRegion`, `null` = neither.
  bool? mask;

  /// `NRMaskKey` value for the subtree (a dedicated NR field, not `Widget.key`).
  String? nrKey;

  /// Per-type overrides (null = inherit / no override).
  bool? maskApplicationText;
  bool? maskUserInputText;
  bool? maskAllImages;
  bool? maskAllUserTouches;
}

/// Single backing widget for every marker; the public widgets below are thin
/// wrappers over it. A [SingleChildRenderObjectWidget] so it contributes a
/// [RenderNRPrivacy] to the render tree (the only thing the walker sees).
class _NRPrivacyWidget extends SingleChildRenderObjectWidget {
  const _NRPrivacyWidget({
    Key? key,
    required Widget child,
    this.block = false,
    this.mask,
    this.nrKey,
    this.maskApplicationText,
    this.maskUserInputText,
    this.maskAllImages,
    this.maskAllUserTouches,
  }) : super(key: key, child: child);

  final bool block;
  final bool? mask;
  final String? nrKey;
  final bool? maskApplicationText;
  final bool? maskUserInputText;
  final bool? maskAllImages;
  final bool? maskAllUserTouches;

  @override
  RenderNRPrivacy createRenderObject(BuildContext context) => RenderNRPrivacy(
        block: block,
        mask: mask,
        nrKey: nrKey,
        maskApplicationText: maskApplicationText,
        maskUserInputText: maskUserInputText,
        maskAllImages: maskAllImages,
        maskAllUserTouches: maskAllUserTouches,
      );

  @override
  void updateRenderObject(BuildContext context, RenderNRPrivacy renderObject) {
    renderObject
      ..block = block
      ..mask = mask
      ..nrKey = nrKey
      ..maskApplicationText = maskApplicationText
      ..maskUserInputText = maskUserInputText
      ..maskAllImages = maskAllImages
      ..maskAllUserTouches = maskAllUserTouches;
  }
}

/// Masks its subtree in the session replay (custom mode).
///
/// By default masks all content types in the subtree. The optional per-type
/// flags scope it (e.g. `NRMaskedRegion(maskAllImages: false, child: ...)`
/// masks text/input but leaves images). [maskAllUserTouches] drops touch points
/// over the subtree.
class NRMaskedRegion extends StatelessWidget {
  const NRMaskedRegion({
    Key? key,
    required this.child,
    this.maskApplicationText,
    this.maskUserInputText,
    this.maskAllImages,
    this.maskAllUserTouches,
  }) : super(key: key);

  final Widget child;
  final bool? maskApplicationText;
  final bool? maskUserInputText;
  final bool? maskAllImages;
  final bool? maskAllUserTouches;

  @override
  Widget build(BuildContext context) => _NRPrivacyWidget(
        mask: true,
        maskApplicationText: maskApplicationText,
        maskUserInputText: maskUserInputText,
        maskAllImages: maskAllImages,
        maskAllUserTouches: maskAllUserTouches,
        child: child,
      );
}

/// Unmasks its subtree in the session replay (custom mode). Note: `NRBlock`,
/// password/obscured fields, and default-mode masking still win over an
/// unmask (see the masking precedence).
class NRUnmaskedRegion extends StatelessWidget {
  const NRUnmaskedRegion({Key? key, required this.child}) : super(key: key);

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      _NRPrivacyWidget(mask: false, child: child);
}

/// Blocks its subtree entirely: emitted as an opaque childless box; no content
/// or descendants are captured, and touches over it are dropped. Wins over
/// everything.
class NRBlock extends StatelessWidget {
  const NRBlock({Key? key, required this.child}) : super(key: key);

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      _NRPrivacyWidget(block: true, child: child);
}

/// Tags its subtree with an [nrKey] so server/programmatic mask/unmask key
/// rules can target it. [nrKey] is a dedicated New Relic field and never
/// touches Flutter's `Widget.key` machinery.
class NRMaskKey extends StatelessWidget {
  const NRMaskKey({Key? key, required this.nrKey, required this.child})
      : super(key: key);

  final String nrKey;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      _NRPrivacyWidget(nrKey: nrKey, child: child);
}
