/// Immutable accumulated privacy state threaded down the render-tree walk.
///
/// Each time the walker descends through a privacy marker (`RenderNRPrivacy`)
/// it calls [push] to produce a new context for the subtree, giving ancestor
/// inheritance for free (mirrors the native iOS superview / Android ancestor
/// walks). [push] takes primitives rather than the marker object so this file
/// stays free of any widget/rendering import.
class PrivacyContext {
  /// True if this subtree is inside an `NRBlock` (sticky — never un-set).
  final bool blocked;

  /// Nearest ancestor mask marker: `true` = `NRMaskedRegion`,
  /// `false` = `NRUnmaskedRegion`, `null` = none.
  final bool? maskMarker;

  /// Nearest ancestor widget matched by a class rule: `true` = masked class,
  /// `false` = unmasked class, `null` = none. Set from the widget-tree pass
  /// (see `class_rule_targets.dart`), since widgets aren't render objects.
  final bool? classMask;

  /// Nearest ancestor `NRMaskKey` value (deeper overrides shallower).
  final String? nrKey;

  /// Per-region type overrides from `NRMaskedRegion` (null = inherit).
  final bool? typeText;
  final bool? typeInput;
  final bool? typeImage;
  final bool? typeTouch;

  const PrivacyContext({
    this.blocked = false,
    this.maskMarker,
    this.classMask,
    this.nrKey,
    this.typeText,
    this.typeInput,
    this.typeImage,
    this.typeTouch,
  });

  /// The empty root context (nothing masked/blocked by ancestry).
  static const PrivacyContext root = PrivacyContext();

  /// Returns a new context accumulating the flags of a marker descended into.
  ///
  /// - [block] is sticky (OR-ed): once blocked, always blocked.
  /// - [mask]/[nrKey]/type overrides are "nearest wins" (the descended marker
  ///   overrides the inherited value when non-null).
  PrivacyContext push({
    bool block = false,
    bool? mask,
    bool? classMask,
    String? nrKey,
    bool? maskApplicationText,
    bool? maskUserInputText,
    bool? maskAllImages,
    bool? maskAllUserTouches,
  }) {
    return PrivacyContext(
      blocked: blocked || block,
      maskMarker: mask ?? maskMarker,
      classMask: classMask ?? this.classMask,
      nrKey: nrKey ?? this.nrKey,
      typeText: maskApplicationText ?? typeText,
      typeInput: maskUserInputText ?? typeInput,
      typeImage: maskAllImages ?? typeImage,
      typeTouch: maskAllUserTouches ?? typeTouch,
    );
  }
}
