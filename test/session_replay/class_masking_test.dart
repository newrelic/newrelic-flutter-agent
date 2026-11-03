import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/session_replay.dart';
import 'package:newrelic_mobile/src/session_replay/masking/session_replay_local_config.dart';

/// An app widget, the kind of class a customer names in a class rule.
class SecretCard extends StatelessWidget {
  const SecretCard({Key? key, this.child}) : super(key: key);

  final Widget? child;

  @override
  Widget build(BuildContext context) => Container(
        decoration: const BoxDecoration(color: Colors.amber),
        padding: const EdgeInsets.all(8),
        child: child ?? const Text('card 4242'),
      );
}

class PremiumSecretCard extends SecretCard {
  const PremiumSecretCard({Key? key}) : super(key: key);
}

class Holder<T> extends StatelessWidget {
  const Holder({Key? key, required this.child}) : super(key: key);

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

IRNode? _find(IRNode n, bool Function(IRNode) test) {
  if (test(n)) return n;
  for (final c in n.children) {
    final r = _find(c, test);
    if (r != null) return r;
  }
  return null;
}

SessionReplayMaskingConfig _custom({
  bool maskApplicationText = false,
  Set<String> maskedClasses = const {},
  Set<String> unmaskedClasses = const {},
}) =>
    SessionReplayMaskingConfig(
      mode: SessionReplayMaskingMode.custom,
      maskApplicationText: maskApplicationText,
      maskUserInputText: false,
      maskAllImages: false,
      maskedClasses: maskedClasses,
      unmaskedClasses: unmaskedClasses,
    );

Widget _app(Widget child) =>
    MaterialApp(home: Scaffold(body: Center(child: child)));

bool _masked(SessionReplayMaskingConfig c, String text) {
  final ir = SessionReplay.captureCurrentFrame(maskingConfig: c)!;
  final p = _find(ir, (n) => n.type == 'paragraph' && n.text == text);
  expect(p, isNotNull, reason: 'paragraph "$text" not captured');
  return p!.masked;
}

void main() {
  setUp(() => SessionReplayLocalConfig.instance.clear());
  tearDown(() => SessionReplayLocalConfig.instance.clear());

  group('class rules by widget class name', () {
    testWidgets('masks an app widget and everything inside it', (t) async {
      await t.pumpWidget(_app(const SecretCard()));
      expect(_masked(_custom(maskedClasses: {'SecretCard'}), 'card 4242'), isTrue);
    });

    testWidgets('leaves text outside the matched widget alone', (t) async {
      await t.pumpWidget(_app(const Column(children: [
        SecretCard(),
        Text('outside'),
      ])));
      final c = _custom(maskedClasses: {'SecretCard'});
      expect(_masked(c, 'card 4242'), isTrue);
      expect(_masked(c, 'outside'), isFalse);
    });

    testWidgets('matches framework widgets such as Text', (t) async {
      await t.pumpWidget(_app(const SecretCard()));
      expect(_masked(_custom(maskedClasses: {'Text'}), 'card 4242'), isTrue);
    });

    testWidgets('unmasks an app widget when app text is masked', (t) async {
      await t.pumpWidget(_app(const SecretCard()));
      expect(
          _masked(
              _custom(maskApplicationText: true, unmaskedClasses: {'SecretCard'}),
              'card 4242'),
          isFalse);
    });

    testWidgets('matches a generic widget by its base name', (t) async {
      await t.pumpWidget(_app(const Holder<int>(child: Text('held'))));
      expect(_masked(_custom(maskedClasses: {'Holder'}), 'held'), isTrue);
    });

    testWidgets('does not match subclasses (exact class only)', (t) async {
      await t.pumpWidget(_app(const PremiumSecretCard()));
      expect(_masked(_custom(maskedClasses: {'SecretCard'}), 'card 4242'), isFalse);
    });

    testWidgets('a nested unmask class wins over an outer mask class',
        (t) async {
      await t.pumpWidget(_app(const SecretCard(
          child: Holder<int>(child: Text('inner')))));
      expect(
          _masked(
              _custom(
                  maskedClasses: {'SecretCard'}, unmaskedClasses: {'Holder'}),
              'inner'),
          isFalse);
    });

    testWidgets('mask class beats an NRUnmaskedRegion inside it', (t) async {
      await t.pumpWidget(_app(const SecretCard(
          child: NRUnmaskedRegion(child: Text('inner')))));
      expect(_masked(_custom(maskedClasses: {'SecretCard'}), 'inner'), isTrue);
    });

    testWidgets('unmask class cannot reveal a password field', (t) async {
      await t.pumpWidget(_app(SecretCard(
          child: TextField(
              controller: TextEditingController(text: 'hunter2'),
              obscureText: true))));
      final ir = SessionReplay.captureCurrentFrame(
          maskingConfig: _custom(
              maskApplicationText: true, unmaskedClasses: {'SecretCard'}))!;
      final field = _find(ir, (n) => n.type == 'editable')!;
      expect(field.masked, isTrue);
    });
  });

  group('render class names (existing behavior)', () {
    testWidgets('RenderParagraph still masks all text', (t) async {
      await t.pumpWidget(_app(const SecretCard()));
      expect(
          _masked(_custom(maskedClasses: {'RenderParagraph'}), 'card 4242'), isTrue);
    });
  });

  group('class rules by Dart type (obfuscation-safe)', () {
    testWidgets('addSessionReplayMaskViewType masks by type', (t) async {
      SessionReplayLocalConfig.instance.addMaskType(SecretCard);
      await t.pumpWidget(_app(const SecretCard()));
      expect(_masked(_custom(), 'card 4242'), isTrue);
    });

    testWidgets('addSessionReplayUnmaskViewType unmasks by type', (t) async {
      SessionReplayLocalConfig.instance.addUnmaskType(SecretCard);
      await t.pumpWidget(_app(const SecretCard()));
      expect(_masked(_custom(maskApplicationText: true), 'card 4242'), isFalse);
    });
  });
}
