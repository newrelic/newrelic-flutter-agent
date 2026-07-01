// Resolved, immutable session-replay masking configuration that the masking
// engine reads. Its *source* is pluggable: today it is folded together from
// Config startup hints + the programmatic add* lists (SessionReplayLocalConfig);
// a native config bridge will later swap only the base under the same union
// (see config_source.dart). Everything defaults privacy-on.

/// Masking mode.
///
/// `default_` is spelled with a trailing underscore because `default` is a
/// reserved word in Dart. In `default_` mode the resolver short-circuits to the
/// forced per-type globals and ignores markers/keys/classes (privacy-by-default).
/// In `custom` mode the full precedence chain applies.
enum SessionReplayMaskingMode { default_, custom }

class SessionReplayMaskingConfig {
  final SessionReplayMaskingMode mode;

  /// Mask static text (RenderParagraph / icon).
  final bool maskApplicationText;

  /// Mask user input text (RenderEditable).
  final bool maskUserInputText;

  /// Mask images (RenderImage).
  final bool maskAllImages;

  /// Suppress touch points over the whole session.
  final bool maskAllUserTouches;

  /// Resolved class/key sets (local programmatic lists unioned with any
  /// server-resolved lists). Class matching is by concrete `runtimeType`
  /// string only — Flutter has no cheap runtime supertype chain (see
  /// SESSION_REPLAY_DECISIONS.md §E5).
  final Set<String> maskedClasses;
  final Set<String> unmaskedClasses;
  final Set<String> maskedKeys;
  final Set<String> unmaskedKeys;

  const SessionReplayMaskingConfig({
    this.mode = SessionReplayMaskingMode.custom,
    this.maskApplicationText = true,
    this.maskUserInputText = true,
    this.maskAllImages = true,
    this.maskAllUserTouches = false,
    this.maskedClasses = const <String>{},
    this.unmaskedClasses = const <String>{},
    this.maskedKeys = const <String>{},
    this.unmaskedKeys = const <String>{},
  });

  /// Fail-closed pre-config state: `default_` mode with every content type
  /// masked and no unmask lists. This is what the engine uses until a real
  /// config is installed, so nothing sensitive is ever emitted in the window
  /// before the first `/connect` / startup config.
  static const SessionReplayMaskingConfig privacyOnByDefault =
      SessionReplayMaskingConfig(
    mode: SessionReplayMaskingMode.default_,
    maskApplicationText: true,
    maskUserInputText: true,
    maskAllImages: true,
    maskAllUserTouches: false,
  );

  /// Everything visible — no masking. Custom mode with all type globals off, so
  /// content falls through to "show". For tests and local dev that need to see
  /// real content; **not** a production default.
  static const SessionReplayMaskingConfig unmasked = SessionReplayMaskingConfig(
    mode: SessionReplayMaskingMode.custom,
    maskApplicationText: false,
    maskUserInputText: false,
    maskAllImages: false,
    maskAllUserTouches: false,
  );
}
