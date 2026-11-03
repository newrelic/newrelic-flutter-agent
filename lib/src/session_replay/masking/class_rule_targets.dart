import 'package:flutter/widgets.dart';

import 'session_replay_local_config.dart';
import 'session_replay_masking_config.dart';

/// [classRuleTargets] for a resolved config, plus the widget types registered
/// in code. Empty (and no element walk) when there are no class rules.
Map<RenderObject, bool> classRuleTargetsFor(
    Element root, SessionReplayMaskingConfig config) {
  final local = SessionReplayLocalConfig.instance;
  return classRuleTargets(
    root,
    maskedClasses: config.maskedClasses,
    unmaskedClasses: config.unmaskedClasses,
    maskedTypes: local.maskedTypes,
    unmaskedTypes: local.unmaskedTypes,
  );
}

/// Maps class rules onto the render tree.
///
/// Class rules name widget classes (`CreditCardForm`), but the capture walks
/// render objects, which widgets aren't. This pass walks the element tree once,
/// finds widgets whose class matches a rule, and records the render object each
/// one produced. The render walk then applies the rule to that render object's
/// whole subtree, like a privacy marker.
///
/// Names match the widget's concrete `runtimeType` (a generic `Foo<int>` also
/// matches `Foo`); there is no subclass matching. Names are scrambled in
/// `--obfuscate` builds, so [maskedTypes] / [unmaskedTypes] (Dart `Type`s
/// registered in code) are the obfuscation-safe alternative.
///
/// Returns render object → `true` (mask) / `false` (unmask). Mask wins when
/// both rules hit the same render object.
Map<RenderObject, bool> classRuleTargets(
  Element root, {
  required Set<String> maskedClasses,
  required Set<String> unmaskedClasses,
  Set<Type> maskedTypes = const <Type>{},
  Set<Type> unmaskedTypes = const <Type>{},
}) {
  final targets = <RenderObject, bool>{};
  if (maskedClasses.isEmpty &&
      unmaskedClasses.isEmpty &&
      maskedTypes.isEmpty &&
      unmaskedTypes.isEmpty) {
    return targets;
  }

  void visit(Element e) {
    final type = e.widget.runtimeType;
    final name = type.toString();
    final generic = name.indexOf('<');
    final baseName = generic > 0 ? name.substring(0, generic) : name;

    final bool mask = maskedTypes.contains(type) ||
        maskedClasses.contains(name) ||
        maskedClasses.contains(baseName);
    final bool unmask = unmaskedTypes.contains(type) ||
        unmaskedClasses.contains(name) ||
        unmaskedClasses.contains(baseName);

    if (mask || unmask) {
      // For a component widget this is the nearest render object below it.
      final ro = e.renderObject;
      if (ro != null) targets[ro] = (targets[ro] ?? false) || mask;
    }
    e.visitChildren(visit);
  }

  visit(root);
  return targets;
}
