/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';

import 'capture_test_utils.dart';

Widget topLeft(Widget child) =>
    Directionality(textDirection: TextDirection.ltr, child: Align(alignment: Alignment.topLeft, child: child));

void main() {
  testWidgets('the frame root is the view, sized in logical pixels', (tester) async {
    await tester.pumpWidget(topLeft(const SizedBox(width: 10, height: 10)));

    final frame = RenderTreeWalker(clock: () => 1234).capture()!;

    expect(frame.viewportSize, const Size(800, 600));
    expect(frame.root.rect, const Rect.fromLTWH(0, 0, 800, 600));
    expect(frame.timestampMs, 1234);
  });

  testWidgets('a box gets its global rect in logical pixels', (tester) async {
    const box = Key('box');
    await tester.pumpWidget(topLeft(const Padding(
      padding: EdgeInsets.only(left: 10, top: 20),
      child: SizedBox(key: box, width: 50, height: 30),
    )));

    final frame = RenderTreeWalker().capture()!;

    expect(nodeFor(frame, find.byKey(box)).rect, const Rect.fromLTWH(10, 20, 50, 30));
  });

  testWidgets('a scaled box gets its scaled rect', (tester) async {
    const box = Key('box');
    await tester.pumpWidget(topLeft(Transform.scale(
      scale: 2,
      alignment: Alignment.topLeft,
      child: const SizedBox(key: box, width: 50, height: 30),
    )));

    final frame = RenderTreeWalker().capture()!;

    expect(nodeFor(frame, find.byKey(box)).rect, const Rect.fromLTWH(0, 0, 100, 60));
  });

  testWidgets('nodes nest under their nearest emitted render ancestor', (tester) async {
    await tester.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: ListView(children: [for (var i = 0; i < 3; i++) SizedBox(height: 50, child: Text('item $i'))]),
    ));

    final frame = RenderTreeWalker().capture()!;
    final viewport = nodeFor(frame, find.byType(Viewport));

    expect(flatten(frame.root).any((node) => node.renderObject is RenderSliver), isFalse);
    expect(viewport.children, hasLength(3));
    expect(viewport.children.every((node) => node.renderObject.parent is RenderSliver), isTrue);
  });

  testWidgets('overlay portal content paints above its route', (tester) async {
    const portal = Key('portal');
    const sibling = Key('sibling');
    final controller = OverlayPortalController();
    await tester.pumpWidget(MaterialApp(
      home: Column(children: [
        OverlayPortal(
          controller: controller,
          overlayChildBuilder: (_) => const Align(
            alignment: Alignment.topLeft,
            child: SizedBox(key: portal, width: 10, height: 10),
          ),
          child: const SizedBox(width: 10, height: 10),
        ),
        const SizedBox(key: sibling, width: 20, height: 20),
      ]),
    ));
    controller.show();
    await tester.pump();

    final frame = RenderTreeWalker().capture()!;
    final order = flatten(frame.root);

    expect(order.indexOf(nodeFor(frame, find.byKey(portal))),
        greaterThan(order.indexOf(nodeFor(frame, find.byKey(sibling)))));
  });

  testWidgets('an empty leaf is dropped', (tester) async {
    const empty = Key('empty');
    await tester.pumpWidget(topLeft(const Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(key: empty),
      SizedBox(width: 10, height: 10),
    ])));
    final emptyBox = tester.renderObject(find.byKey(empty));

    final frame = RenderTreeWalker().capture()!;

    expect(flatten(frame.root).where((node) => identical(node.renderObject, emptyBox)), isEmpty);
  });

  testWidgets('a box with no size yet is skipped', (tester) async {
    const parent = Key('parent');
    const child = Key('child');
    await tester.pumpWidget(topLeft(const _NeverLaysOutChild(
      key: parent,
      child: SizedBox(key: child, width: 10, height: 10),
    )));
    final childBox = tester.renderObject(find.byKey(child));

    final frame = RenderTreeWalker().capture();

    expect(frame, isNotNull);
    expect(nodeFor(frame!, find.byKey(parent)).rect, const Rect.fromLTWH(0, 0, 40, 40));
    expect(flatten(frame.root).where((node) => identical(node.renderObject, childBox)), isEmpty);
  });

  testWidgets('a box that is not painted is skipped', (tester) async {
    const cutOff = Key('cut off');
    await tester.pumpWidget(topLeft(const SizedBox(
      width: 60,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // the ellipsis cuts the inline box off, so its paint transform is zero
        Text.rich(
          TextSpan(children: [
            TextSpan(text: 'a line too long to fit'),
            WidgetSpan(child: SizedBox(key: cutOff, width: 10, height: 10)),
          ]),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ]),
    )));
    final cutOffBox = tester.renderObject(find.byKey(cutOff));

    final nodes = flatten(RenderTreeWalker().capture()!.root);

    expect(nodes.every((node) => node.rect.isFinite), isTrue);
    expect(nodes.any((node) => identical(node.renderObject, cutOffBox)), isFalse);
  });

  testWidgets('a walk that throws returns no frame', (tester) async {
    await tester.pumpWidget(topLeft(const _ThrowingTransform()));

    expect(RenderTreeWalker().capture(), isNull);
  });
}

/// Sizes itself to 40x40 and never lays out, paints or describes its child.
class _NeverLaysOutChild extends SingleChildRenderObjectWidget {
  const _NeverLaysOutChild({super.key, super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderNeverLaysOutChild();
}

class _RenderNeverLaysOutChild extends RenderBox with RenderObjectWithChildMixin<RenderBox> {
  @override
  void performLayout() {
    size = constraints.constrain(const Size(40, 40));
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {}
}

class _ThrowingTransform extends LeafRenderObjectWidget {
  const _ThrowingTransform();

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderThrowingTransform();
}

class _RenderThrowingTransform extends RenderBox {
  @override
  void performLayout() {
    size = constraints.constrain(const Size(10, 10));
  }

  @override
  Matrix4 getTransformTo(RenderObject? target) => throw StateError('no transform');
}
