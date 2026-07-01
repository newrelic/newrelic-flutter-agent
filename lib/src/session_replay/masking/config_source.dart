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
