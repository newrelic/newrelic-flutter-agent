/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/session_replay.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_walker.dart';
import 'package:newrelic_mobile/src/session_replay/masking/config_source.dart';
import 'package:newrelic_mobile/src/session_replay/masking/mask_resolver.dart';
import 'package:newrelic_mobile/src/session_replay/masking/privacy_context.dart';
import 'package:newrelic_mobile/src/session_replay/masking/session_replay_local_config.dart';
import 'package:newrelic_mobile/src/session_replay/rrweb/full_snapshot_builder.dart';

Widget _ltr(Widget child) =>
    Directionality(textDirection: TextDirection.ltr, child: Center(child: child));

Widget _app(Widget child) => MaterialApp(home: Scaffold(body: Center(child: child)));

IRNode? _find(IRNode n, bool Function(IRNode) test) {
  if (test(n)) return n;
  for (final c in n.children) {
    final r = _find(c, test);
    if (r != null) return r;
  }
  return null;
}

int _countRenderType(IRNode n, String renderType) {
  var c = n.renderType == renderType ? 1 : 0;
  for (final ch in n.children) {
    c += _countRenderType(ch, renderType);
  }
  return c;
}

const _privacyOn = SessionReplayMaskingConfig.privacyOnByDefault;
const _unmasked = SessionReplayMaskingConfig.unmasked;

SessionReplayMaskingConfig _custom({
  bool maskApplicationText = false,
  bool maskUserInputText = false,
  bool maskAllImages = false,
  Set<String> maskedClasses = const {},
  Set<String> unmaskedClasses = const {},
  Set<String> maskedKeys = const {},
  Set<String> unmaskedKeys = const {},
}) =>
    SessionReplayMaskingConfig(
      mode: SessionReplayMaskingMode.custom,
      maskApplicationText: maskApplicationText,
      maskUserInputText: maskUserInputText,
      maskAllImages: maskAllImages,
      maskedClasses: maskedClasses,
      unmaskedClasses: unmaskedClasses,
      maskedKeys: maskedKeys,
      unmaskedKeys: unmaskedKeys,
    );

// A resolver that always throws, to prove the walker fails closed.
class _ThrowingResolver extends MaskResolver {
  _ThrowingResolver() : super(SessionReplayMaskingConfig.unmasked);
  @override
  MaskDecision resolve({
    required RenderObject node,
    required String irType,
    required String renderType,
    required PrivacyContext ctx,
  }) =>
      throw StateError('boom');
}

void main() {
  // The programmatic list is a process-global; keep tests isolated.
  setUp(() => SessionReplayLocalConfig.instance.clear());
  tearDown(() => SessionReplayLocalConfig.instance.clear());

  group('default mode (privacy-on)', () {
    testWidgets('masks text — rendered as stars, raw kept only in IR',
        (t) async {
      await t.pumpWidget(_ltr(const Text('secret')));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _privacyOn)!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'secret')!;
      expect(p.masked, isTrue);
      final tree = FullSnapshotBuilder().buildEmitted(ir);
      expect(tree.byId[p.textId!]!.textContent, '******'); // 6 stars
    });

    testWidgets('masks images — grey box + data-nr-masked', (t) async {
      await t.pumpWidget(
          _ltr(SizedBox(width: 50, height: 50, child: RawImage(width: 50, height: 50))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _privacyOn)!;
      final img = _find(ir, (n) => n.type == 'image')!;
      expect(img.masked, isTrue);
      final el = FullSnapshotBuilder().buildEmitted(ir).byId[img.id]!;
      expect(el.tagName, 'img');
      expect(el.attributes!['data-nr-masked'], 'image');
      expect(el.attributes!['style'], contains('#CCCCCC'));
    });

    testWidgets('leaves plain boxes unmasked', (t) async {
      await t.pumpWidget(
          _ltr(Container(width: 40, height: 40, color: const Color(0xFF00FF00))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _privacyOn)!;
      final box = _find(ir, (n) => n.type == 'box')!;
      expect(box.masked, isFalse);
    });

    testWidgets('ignores an unmask marker (privacy wins)', (t) async {
      await t.pumpWidget(_ltr(const NRUnmaskedRegion(child: Text('secret'))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _privacyOn)!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'secret')!;
      expect(p.masked, isTrue);
    });
  });

  group('custom mode', () {
    testWidgets('unmasked config shows real text', (t) async {
      await t.pumpWidget(_ltr(const Text('hello')));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _unmasked)!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'hello')!;
      expect(p.masked, isFalse);
      final tree = FullSnapshotBuilder().buildEmitted(ir);
      expect(tree.byId[p.textId!]!.textContent, 'hello');
    });

    testWidgets('NRMaskedRegion masks its subtree', (t) async {
      await t.pumpWidget(_ltr(const NRMaskedRegion(child: Text('hi'))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _unmasked)!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'hi')!;
      expect(p.masked, isTrue);
    });

    testWidgets('NRBlock captures no descendant content (opaque leaf)',
        (t) async {
      await t.pumpWidget(_ltr(NRBlock(
          child: Column(
              mainAxisSize: MainAxisSize.min,
              children: const [Text('a'), Text('b')]))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _unmasked)!;
      expect(_find(ir, (n) => n.text == 'a'), isNull);
      expect(_find(ir, (n) => n.text == 'b'), isNull);
      final blocked = _find(ir, (n) => n.blocked)!;
      final el = FullSnapshotBuilder().buildEmitted(ir).byId[blocked.id]!;
      expect(el.attributes!['data-nr-masked'], 'block');
      expect(el.childIds, isEmpty);
    });

    testWidgets('masked key masks a tagged subtree', (t) async {
      await t.pumpWidget(_ltr(const NRMaskKey(nrKey: 'ssn', child: Text('123'))));
      final ir = SessionReplay.captureCurrentFrame(
          maskingConfig: _custom(maskedKeys: {'ssn'}))!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == '123')!;
      expect(p.masked, isTrue);
    });

    testWidgets('unmasked key shows despite maskApplicationText', (t) async {
      await t.pumpWidget(_ltr(const NRMaskKey(nrKey: 'ok', child: Text('shown'))));
      final ir = SessionReplay.captureCurrentFrame(
          maskingConfig: _custom(maskApplicationText: true, unmaskedKeys: {'ok'}))!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'shown')!;
      expect(p.masked, isFalse);
    });

    testWidgets('masked class masks by concrete runtimeType', (t) async {
      await t.pumpWidget(_ltr(const Text('classified')));
      final ir = SessionReplay.captureCurrentFrame(
          maskingConfig: _custom(maskedClasses: {'RenderParagraph'}))!;
      final p =
          _find(ir, (n) => n.type == 'paragraph' && n.text == 'classified')!;
      expect(p.masked, isTrue);
    });

    testWidgets('password field is always masked, even inside an unmask region',
        (t) async {
      await t.pumpWidget(_app(NRUnmaskedRegion(
          child: TextField(
              controller: TextEditingController(text: 'hunter2'),
              obscureText: true))));
      await t.pumpAndSettle();
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _unmasked)!;
      final e = _find(ir, (n) => n.type == 'editable')!;
      expect(e.masked, isTrue);
    });
  });

  group('marker mechanics', () {
    testWidgets('marker widgets emit no extra node (no double box)', (t) async {
      await t.pumpWidget(_ltr(const NRMaskedRegion(child: Text('x'))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _unmasked)!;
      expect(_countRenderType(ir, 'RenderNRPrivacy'), 0);
    });

    testWidgets('inner unmask overrides outer mask (nearest wins)', (t) async {
      await t.pumpWidget(_ltr(const NRMaskedRegion(
          child: NRUnmaskedRegion(child: Text('shown')))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _unmasked)!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'shown')!;
      expect(p.masked, isFalse);
    });

    testWidgets('nrKey does not collide with an app Widget.key', (t) async {
      await t.pumpWidget(_ltr(
          const NRMaskKey(nrKey: 'k', child: Text('v', key: Key('k')))));
      final ir = SessionReplay.captureCurrentFrame(
          maskingConfig: _custom(maskedKeys: {'k'}))!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'v')!;
      expect(p.masked, isTrue); // masked via nrKey; app Key('k') is unrelated
    });
  });

  group('fail-closed', () {
    testWidgets('a throwing resolver masks content (never cleartext)',
        (t) async {
      await t.pumpWidget(_ltr(const Text('leak')));
      final root = WidgetsBinding.instance.rootElement!.renderObject!;
      final ir = RenderWalker(resolver: _ThrowingResolver()).walk(root)!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'leak')!;
      expect(p.masked, isTrue);
    });
  });

  group('touch masking rects', () {
    RenderWalker _walkCurrent() {
      final root = WidgetsBinding.instance.rootElement!.renderObject!;
      final w = RenderWalker(resolver: const MaskResolver(_unmasked));
      w.walk(root);
      return w;
    }

    testWidgets('NRBlock contributes a touch-block rect', (t) async {
      await t.pumpWidget(_ltr(NRBlock(
          child: Container(width: 30, height: 30, color: const Color(0xFF000000)))));
      expect(_walkCurrent().touchBlockRects, isNotEmpty);
    });

    testWidgets('a maskAllUserTouches region contributes a rect', (t) async {
      await t.pumpWidget(_ltr(
          const NRMaskedRegion(maskAllUserTouches: true, child: Text('t'))));
      expect(_walkCurrent().touchBlockRects, isNotEmpty);
    });

    testWidgets('nothing touch-masked => no rects', (t) async {
      await t.pumpWidget(_ltr(const Text('t')));
      expect(_walkCurrent().touchBlockRects, isEmpty);
    });
  });

  group('config source + programmatic lists', () {
    test('effective() unions local lists into the base', () {
      SessionReplayLocalConfig.instance.addMaskKey('k1');
      final eff =
          SessionReplayConfigSource.effective(_custom(maskedKeys: {'k0'}));
      expect(eff.maskedKeys, containsAll(<String>{'k0', 'k1'}));
    });

    testWidgets('addMaskClass masks matching content at capture', (t) async {
      SessionReplayLocalConfig.instance.addMaskClass('RenderParagraph');
      await t.pumpWidget(_ltr(const Text('local')));
      // Custom base with all type-globals off; only the programmatic class rule
      // (unioned via effective()) should mask the paragraph.
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _custom())!;
      final p = _find(ir, (n) => n.type == 'paragraph' && n.text == 'local')!;
      expect(p.masked, isTrue);
    });
  });

  group('built-in keys (nr-mask / nr-unmask, as on native)', () {
    testWidgets('nr-mask masks with no rule configured', (t) async {
      await t.pumpWidget(_ltr(const NRMaskKey(nrKey: 'nr-mask', child: Text('hidden'))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _custom())!;
      expect(_find(ir, (n) => n.type == 'paragraph' && n.text == 'hidden')!.masked, isTrue);
    });

    testWidgets('nr-unmask unmasks with no rule configured', (t) async {
      await t.pumpWidget(_ltr(const NRMaskKey(nrKey: 'nr-unmask', child: Text('shown'))));
      final ir = SessionReplay.captureCurrentFrame(
          maskingConfig: _custom(maskApplicationText: true))!;
      expect(_find(ir, (n) => n.type == 'paragraph' && n.text == 'shown')!.masked, isFalse);
    });

    testWidgets('suffix form (checkout.nr-mask) also masks', (t) async {
      await t.pumpWidget(
          _ltr(const NRMaskKey(nrKey: 'checkout.nr-mask', child: Text('total'))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _custom())!;
      expect(_find(ir, (n) => n.type == 'paragraph' && n.text == 'total')!.masked, isTrue);
    });

    testWidgets('built-ins do nothing in default mode', (t) async {
      await t.pumpWidget(_ltr(const NRMaskKey(nrKey: 'nr-unmask', child: Text('still masked'))));
      final ir = SessionReplay.captureCurrentFrame(maskingConfig: _privacyOn)!;
      expect(
          _find(ir, (n) => n.type == 'paragraph' && n.text == 'still masked')!.masked,
          isTrue);
    });

    testWidgets('nr-unmask cannot reveal a password field', (t) async {
      await t.pumpWidget(_app(NRMaskKey(
          nrKey: 'nr-unmask',
          child: TextField(
              controller: TextEditingController(text: 'hunter2'),
              obscureText: true))));
      final ir = SessionReplay.captureCurrentFrame(
          maskingConfig: _custom(maskUserInputText: false))!;
      expect(_find(ir, (n) => n.type == 'editable')!.masked, isTrue);
    });
  });
}
