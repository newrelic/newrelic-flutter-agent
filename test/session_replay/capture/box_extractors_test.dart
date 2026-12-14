/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';

import 'capture_test_utils.dart';

Widget topLeft(Widget child) =>
    Directionality(textDirection: TextDirection.ltr, child: Align(alignment: Alignment.topLeft, child: child));

const _box = SizedBox(width: 20, height: 20);

Future<CaptureNode> capture(WidgetTester tester, Widget widget, Finder finder) async {
  await tester.pumpWidget(topLeft(widget));
  return nodeFor(RenderTreeWalker().capture()!, finder);
}

void main() {
  testWidgets('a BoxDecoration gives color, border and radius', (tester) async {
    final node = await capture(
      tester,
      DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF0000FF),
          border: Border.all(color: const Color(0xFF00FF00), width: 2),
          borderRadius: BorderRadius.circular(8),
        ),
        child: _box,
      ),
      find.byType(DecoratedBox),
    );

    expect(node.kind, CaptureKind.box);
    expect(node.style.color, 0xFF0000FF);
    expect(node.style.borderColor, 0xFF00FF00);
    expect(node.style.borderWidth, 2);
    expect(node.style.cornerRadius, 8);
    expect(node.style.isCircle, isFalse);
  });

  testWidgets('a circle decoration is a circle', (tester) async {
    final node = await capture(
      tester,
      const DecoratedBox(decoration: BoxDecoration(color: Color(0xFF000000), shape: BoxShape.circle), child: _box),
      find.byType(DecoratedBox),
    );

    expect(node.style.isCircle, isTrue);
  });

  testWidgets('a gradient takes its first color', (tester) async {
    final node = await capture(
      tester,
      const DecoratedBox(
        decoration: BoxDecoration(gradient: LinearGradient(colors: [Color(0xFFAA0000), Color(0xFF0000AA)])),
        child: _box,
      ),
      find.byType(DecoratedBox),
    );

    expect(node.style.color, 0xFFAA0000);
  });

  testWidgets('Container(color:) gives the ColoredBox color', (tester) async {
    final node = await capture(
      tester,
      Container(color: const Color(0xFF123456), width: 20, height: 20),
      find.byType(ColoredBox),
    );

    expect(node.style.color, 0xFF123456);
  });

  testWidgets('a Material card gives a shape', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Align(
        alignment: Alignment.topLeft,
        child: Card(
          color: const Color(0xFFEEEEEE),
          surfaceTintColor: Colors.transparent,
          elevation: 4,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          child: _box,
        ),
      ),
    ));

    final node = flatten(RenderTreeWalker().capture()!.root).singleWhere((node) => node.kind == CaptureKind.shape);

    expect(node.renderObject, isA<RenderPhysicalShape>());
    expect(node.style.color, 0xFFEEEEEE);
    expect(node.style.elevation, 4);
    expect(node.style.cornerRadius, 12);
  });

  testWidgets('PhysicalModel gives a shape', (tester) async {
    final node = await capture(
      tester,
      PhysicalModel(
        color: const Color(0xFF333333),
        shadowColor: const Color(0xFF111111),
        borderRadius: BorderRadius.circular(6),
        elevation: 2,
        child: _box,
      ),
      find.byType(PhysicalModel),
    );

    expect(node.kind, CaptureKind.shape);
    expect(node.style.color, 0xFF333333);
    expect(node.style.shadowColor, 0xFF111111);
    expect(node.style.cornerRadius, 6);
    expect(node.style.elevation, 2);
  });

  testWidgets('a stadium shape uses half the short side', (tester) async {
    final node = await capture(
      tester,
      const PhysicalShape(
        clipper: ShapeBorderClipper(shape: StadiumBorder()),
        color: Color(0xFF444444),
        child: SizedBox(width: 100, height: 40),
      ),
      find.byType(PhysicalShape),
    );

    expect(node.kind, CaptureKind.shape);
    expect(node.style.cornerRadius, 20);
  });

  testWidgets('an image gives an image node', (tester) async {
    final image = (await tester.runAsync(() => createTestImage(width: 4, height: 2)))!;
    addTearDown(image.dispose);

    final node = await capture(
      tester,
      RawImage(image: image, fit: BoxFit.cover, width: 40, height: 20),
      find.byType(RawImage),
    );

    expect(node.kind, CaptureKind.image);
    expect(node.image!.pixelWidth, 4);
    expect(node.image!.pixelHeight, 2);
    expect(node.image!.fit, BoxFit.cover);
    expect(node.image!.image!.isCloneOf(image), isTrue);
    expect(node.rect.size, const Size(40, 20));
  });

  testWidgets('clips and scroll views clip', (tester) async {
    const rrect = Key('rrect');
    const oval = Key('oval');
    const none = Key('none');
    await tester.pumpWidget(topLeft(SizedBox(
      width: 200,
      height: 300,
      child: Column(children: [
        ClipRRect(key: rrect, borderRadius: BorderRadius.circular(5), child: _box),
        const ClipOval(key: oval, child: _box),
        const ClipRect(key: none, clipBehavior: Clip.none, child: _box),
        Expanded(child: ListView(children: const [_box])),
      ]),
    )));

    final frame = RenderTreeWalker().capture()!;

    expect(nodeFor(frame, find.byKey(rrect)).style.clips, isTrue);
    expect(nodeFor(frame, find.byKey(rrect)).style.cornerRadius, 5);
    expect(nodeFor(frame, find.byKey(oval)).style.clips, isTrue);
    expect(nodeFor(frame, find.byKey(oval)).style.isCircle, isTrue);
    expect(nodeFor(frame, find.byKey(none)).style.clips, isFalse);
    expect(nodeFor(frame, find.byType(Viewport)).style.clips, isTrue);
  });

  testWidgets('a SingleChildScrollView clips', (tester) async {
    await tester.pumpWidget(topLeft(SizedBox(
      width: 100,
      height: 100,
      child: SingleChildScrollView(child: Column(children: [for (var i = 0; i < 10; i++) _box])),
    )));

    final viewports =
        flatten(RenderTreeWalker().capture()!.root).where((node) => node.renderObject is RenderAbstractViewport);

    expect(viewports, hasLength(1));
    expect(viewports.single.style.clips, isTrue);
  });

  testWidgets('opacity is kept, even at zero', (tester) async {
    const half = Key('half');
    const hidden = Key('hidden');
    await tester.pumpWidget(topLeft(const Column(mainAxisSize: MainAxisSize.min, children: [
      Opacity(key: half, opacity: 0.5, child: _box),
      FadeTransition(key: hidden, opacity: AlwaysStoppedAnimation<double>(0), child: _box),
    ])));

    final frame = RenderTreeWalker().capture()!;

    expect(nodeFor(frame, find.byKey(half)).style.opacity, 0.5);
    expect(nodeFor(frame, find.byKey(hidden)).style.opacity, 0);
  });

  testWidgets('an unknown render type is a plain box', (tester) async {
    final node = await capture(tester, const _Unknown(), find.byType(_Unknown));

    expect(node.kind, CaptureKind.box);
    expect(identical(node.style, CaptureStyle.none), isTrue);
    expect(node.rect, const Rect.fromLTWH(0, 0, 30, 10));
  });
}

class _Unknown extends LeafRenderObjectWidget {
  const _Unknown();

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderUnknown();
}

class _RenderUnknown extends RenderBox {
  @override
  void performLayout() {
    size = constraints.constrain(const Size(30, 10));
  }
}
