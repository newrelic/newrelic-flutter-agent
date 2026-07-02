import 'session_replay_local_config.dart';
import 'session_replay_masking_config.dart';

/// Builds the resolved [SessionReplayMaskingConfig] the engine reads, from its
/// pluggable sources.
///
/// - [fromHints] turns app/native startup hints into a base config. Per
///   SESSION_REPLAY_DECISIONS.md §F, Flutter applies its OWN standardized
///   defaults for omitted fields (mode=custom, touches=false) — encoded as the
///   parameter defaults — rather than inheriting a per-platform native default.
/// - [effective] unions the base with the programmatic `add*` lists
///   ([SessionReplayLocalConfig]) so runtime mask/unmask calls take effect on
///   the next capture without re-installing the base.
///
/// A future native config bridge swaps only the *base* (via [fromHints]-style
/// resolution); [effective] and the engine stay unchanged.
class SessionReplayConfigSource {
  SessionReplayConfigSource._();

  static SessionReplayMaskingConfig fromHints({
    SessionReplayMaskingMode mode = SessionReplayMaskingMode.custom,
    bool maskApplicationText = true,
    bool maskUserInputText = true,
    bool maskAllImages = true,
    bool maskAllUserTouches = false,
  }) =>
      SessionReplayMaskingConfig(
        mode: mode,
        maskApplicationText: maskApplicationText,
        maskUserInputText: maskUserInputText,
        maskAllImages: maskAllImages,
        maskAllUserTouches: maskAllUserTouches,
      );

  /// Builds the base config from the native agent's resolved session-replay
  /// configuration dictionary (the `getSessionReplayConfiguration` bridge).
  /// Maps the native `mode` string (`"default"` → privacy-by-default, else
  /// `custom`), the four mask booleans, and the server-resolved
  /// masked/unmasked class + key lists. Missing fields fail closed (masked).
  static SessionReplayMaskingConfig fromNative(Map<dynamic, dynamic> dict) {
    final modeStr = (dict['mode'] as String?)?.toLowerCase();
    final mode = modeStr == 'default'
        ? SessionReplayMaskingMode.default_
        : SessionReplayMaskingMode.custom;
    Set<String> strSet(String key) {
      final v = dict[key];
      return v is List ? v.map((e) => e.toString()).toSet() : const <String>{};
    }

    return SessionReplayMaskingConfig(
      mode: mode,
      maskApplicationText: dict['maskApplicationText'] as bool? ?? true,
      maskUserInputText: dict['maskUserInputText'] as bool? ?? true,
      maskAllImages: dict['maskAllImages'] as bool? ?? true,
      maskAllUserTouches: dict['maskAllUserTouches'] as bool? ?? false,
      maskedClasses: strSet('maskedClasses'),
      unmaskedClasses: strSet('unmaskedClasses'),
      maskedKeys: strSet('maskedKeys'),
      unmaskedKeys: strSet('unmaskedKeys'),
    );
  }

  static SessionReplayMaskingConfig effective(SessionReplayMaskingConfig base) {
    final local = SessionReplayLocalConfig.instance;
    if (local.maskedClasses.isEmpty &&
        local.unmaskedClasses.isEmpty &&
        local.maskedKeys.isEmpty &&
        local.unmaskedKeys.isEmpty) {
      return base; // fast path — nothing set programmatically
    }
    return SessionReplayMaskingConfig(
      mode: base.mode,
      maskApplicationText: base.maskApplicationText,
      maskUserInputText: base.maskUserInputText,
      maskAllImages: base.maskAllImages,
      maskAllUserTouches: base.maskAllUserTouches,
      maskedClasses: <String>{...base.maskedClasses, ...local.maskedClasses},
      unmaskedClasses: <String>{
        ...base.unmaskedClasses,
        ...local.unmaskedClasses
      },
      maskedKeys: <String>{...base.maskedKeys, ...local.maskedKeys},
      unmaskedKeys: <String>{...base.unmaskedKeys, ...local.unmaskedKeys},
    );
  }
}
