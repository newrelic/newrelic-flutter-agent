/// Process-global holder for the programmatic masking lists set via the public
/// `addSessionReplayMask*` / `addSessionReplayUnmask*` APIs.
///
/// These are populated synchronously so the Dart render-tree walker sees them
/// immediately, with no native round-trip. `config_source.dart` unions these
/// with any server-resolved lists into the resolved [SessionReplayMaskingConfig].
class SessionReplayLocalConfig {
  SessionReplayLocalConfig._();

  static final SessionReplayLocalConfig instance = SessionReplayLocalConfig._();

  final Set<String> maskedClasses = <String>{};
  final Set<String> unmaskedClasses = <String>{};
  final Set<String> maskedKeys = <String>{};
  final Set<String> unmaskedKeys = <String>{};

  void addMaskClass(String className) => maskedClasses.add(className);
  void addUnmaskClass(String className) => unmaskedClasses.add(className);
  void addMaskKey(String key) => maskedKeys.add(key);
  void addUnmaskKey(String key) => unmaskedKeys.add(key);

  /// Clears all lists. Test hook; also usable on agent restart.
  void clear() {
    maskedClasses.clear();
    unmaskedClasses.clear();
    maskedKeys.clear();
    unmaskedKeys.clear();
  }
}
