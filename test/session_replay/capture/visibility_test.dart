/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';

import 'capture_test_utils.dart';

/// Whether the frame holds the render object of the widget keyed [key], onstage or not.
bool captured(CaptureFrame frame, Key key) {
  final renderObject = find.byKey(key, skipOffstage: false).evaluate().single.renderObject;
  return flatten(frame.root).any((node) => identical(node.renderObject, renderObject));
}

int paintIndex(CaptureFrame frame, Key key) {
  final renderObject = find.byKey(key, skipOffstage: false).evaluate().single.renderObject;
  return flatten(frame.root).indexWhere((node) => identical(node.renderObject, renderObject));
}

const _a = Key('a');
const _b = Key('b');

void main() {
  testWidgets('an Offstage subtree is skipped', (tester) async {
    await tester.pumpWidget(const Directionality(
      textDirection: TextDirection.ltr,
      child: Column(children: [
        Offstage(child: SizedBox(key: _a, width: 10, height: 10)),
        Offstage(offstage: false, child: SizedBox(key: _b, width: 10, height: 10)),
      ]),
    ));

    final frame = RenderTreeWalker().capture()!;

    expect(captured(frame, _a), isFalse);
    expect(captured(frame, _b), isTrue);
  });

  testWidgets('hidden IndexedStack children are skipped', (tester) async {
    const keys = [Key('0'), Key('1'), Key('2')];
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: IndexedStack(index: 1, children: [for (final key in keys) SizedBox(key: key, width: 10, height: 10)]),
    ));

    final frame = RenderTreeWalker().capture()!;

    expect(keys.map((key) => captured(frame, key)), [false, true, false]);
  });

  testWidgets('a route under an opaque route is skipped', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox(key: _a, width: 10, height: 10)));
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(
      builder: (_) => const SizedBox(key: _b, width: 10, height: 10),
    ));
    await tester.pumpAndSettle();

    final frame = RenderTreeWalker().capture()!;

    expect(captured(frame, _a), isFalse);
    expect(captured(frame, _b), isTrue);
  });

  testWidgets('a route behind a dialog is kept', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox(key: _a, width: 10, height: 10)));
    showDialog<void>(
      context: tester.element(find.byKey(_a)),
      builder: (_) => const Center(child: SizedBox(key: _b, width: 10, height: 10)),
    );
    await tester.pumpAndSettle();

    final frame = RenderTreeWalker().capture()!;

    expect(captured(frame, _a), isTrue);
    expect(captured(frame, _b), isTrue);
    expect(paintIndex(frame, _b), greaterThan(paintIndex(frame, _a)));
  });

  testWidgets('both routes are kept mid-transition', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox(key: _a, width: 10, height: 10)));
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(
      builder: (_) => const SizedBox(key: _b, width: 10, height: 10),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    final frame = RenderTreeWalker().capture()!;

    expect(captured(frame, _a), isTrue);
    expect(captured(frame, _b), isTrue);
  });

  testWidgets('content Visibility hides but keeps the size of is skipped', (tester) async {
    const sliverContent = Key('sliver content');
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Column(children: [
        const Visibility(
          visible: false,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: SizedBox(key: _a, width: 10, height: 10),
        ),
        const Visibility(
          visible: false,
          replacement: SizedBox(key: _b, width: 10, height: 10),
          child: SizedBox(width: 10, height: 10),
        ),
        Expanded(
          child: CustomScrollView(slivers: [
            const SliverVisibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              sliver: SliverToBoxAdapter(child: SizedBox(key: sliverContent, height: 50)),
            ),
          ]),
        ),
      ]),
    ));

    final frame = RenderTreeWalker().capture()!;

    expect(captured(frame, _a), isFalse);
    expect(captured(frame, _b), isTrue, reason: 'a replacement is what Visibility shows');
    expect(captured(frame, sliverContent), isFalse);
  });

  Widget list() => Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          itemCount: 100,
          itemExtent: 50,
          itemBuilder: (_, index) => SizedBox(key: Key('item $index'), height: 50),
        ),
      );

  testWidgets('list items in the cache but off screen are skipped', (tester) async {
    await tester.pumpWidget(list());
    tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(2000);
    await tester.pump();

    final frame = RenderTreeWalker().capture()!;

    // item 38 is 100 px above the screen, inside the default 250 px cache, so it's built and laid out
    expect(captured(frame, const Key('item 38')), isFalse);
    expect(captured(frame, const Key('item 45')), isTrue);
  });

  testWidgets('a half-visible list item keeps its full rect', (tester) async {
    await tester.pumpWidget(list());
    tester.state<ScrollableState>(find.byType(Scrollable)).position.jumpTo(2025);
    await tester.pump();

    final frame = RenderTreeWalker().capture()!;

    expect(nodeFor(frame, find.byKey(const Key('item 40'))).rect, const Rect.fromLTWH(0, -25, 800, 50));
  });
}
