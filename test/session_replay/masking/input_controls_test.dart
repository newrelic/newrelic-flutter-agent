/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_config.dart';

import '../capture/capture_test_utils.dart';
import 'masking_test_utils.dart';

final MaskingConfig appTextOnly = config(applicationText: true);
final MaskingConfig userInputOnly = config(userInputText: true);
final MaskingConfig neither = config();

bool masked(MaskingConfig config, CaptureNode node) => decideNode(engineWith(config), node).masked;

CaptureNode textNode(String text) => nodeFor(RenderTreeWalker().capture()!, find.text(text));

/// The text nodes drawn inside the widget [control] finds.
List<CaptureNode> textNodesIn(Finder control) {
  final controlElement = control.evaluate().single;
  return flatten(RenderTreeWalker().capture()!.root).where((node) {
    if (node.kind != CaptureKind.text) return false;
    var inside = false;
    node.element.visitAncestorElements((ancestor) {
      inside = identical(ancestor, controlElement);
      return !inside;
    });
    return inside;
  }).toList();
}

final DateTime day = DateTime(2024, 1, 15);

void main() {
  testWidgets('a TextField hint is masked by either flag', (tester) async {
    await tester.pumpWidget(app(const TextField(decoration: InputDecoration(hintText: 'hint'))));
    final hint = textNode('hint');

    expect(masked(appTextOnly, hint), isTrue);
    expect(masked(userInputOnly, hint), isTrue);
    expect(masked(neither, hint), isFalse);
  });

  testWidgets('a TextField label and helper are input-control text', (tester) async {
    await tester.pumpWidget(app(const TextField(decoration: InputDecoration(labelText: 'label', helperText: 'helper'))));

    expect(masked(userInputOnly, textNode('label')), isTrue);
    expect(masked(userInputOnly, textNode('helper')), isTrue);
  });

  testWidgets('a CupertinoTextField placeholder is input-control text', (tester) async {
    await tester.pumpWidget(app(const CupertinoTextField(placeholder: 'placeholder')));

    expect(masked(userInputOnly, textNode('placeholder')), isTrue);
  });

  testWidgets('the typed value follows maskUserInputText only', (tester) async {
    await tester.pumpWidget(app(TextField(controller: TextEditingController(text: 'typed'))));
    final editable = flatten(RenderTreeWalker().capture()!.root).singleWhere((node) => node.kind == CaptureKind.editable);

    expect(masked(appTextOnly, editable), isFalse);
    expect(masked(userInputOnly, editable), isTrue);
  });

  testWidgets('picked values are input-control text', (tester) async {
    final controls = <String, Widget>{
      'CupertinoDatePicker': SizedBox(
        height: 200,
        child: CupertinoDatePicker(initialDateTime: day, onDateTimeChanged: (_) {}),
      ),
      'CupertinoTimerPicker': SizedBox(height: 200, child: CupertinoTimerPicker(onTimerDurationChanged: (_) {})),
      'CupertinoPicker': SizedBox(
        height: 200,
        child: CupertinoPicker(
          itemExtent: 32,
          onSelectedItemChanged: (_) {},
          children: const [Text('a'), Text('b')],
        ),
      ),
      'DropdownButton': DropdownButton<String>(
        value: 'b',
        onChanged: (_) {},
        items: const [
          DropdownMenuItem(value: 'a', child: Text('a')),
          DropdownMenuItem(value: 'b', child: Text('b')),
        ],
      ),
      'CalendarDatePicker': CalendarDatePicker(
        initialDate: day,
        firstDate: DateTime(2020),
        lastDate: DateTime(2030),
        onDateChanged: (_) {},
      ),
      'DatePickerDialog': DatePickerDialog(initialDate: day, firstDate: DateTime(2020), lastDate: DateTime(2030)),
      'DateRangePickerDialog': DateRangePickerDialog(
        initialDateRange: DateTimeRange(start: day, end: day.add(const Duration(days: 2))),
        firstDate: DateTime(2020),
        lastDate: DateTime(2030),
      ),
      'TimePickerDialog': const TimePickerDialog(initialTime: TimeOfDay(hour: 9, minute: 30)),
    };

    for (final entry in controls.entries) {
      await tester.pumpWidget(app(KeyedSubtree(key: outer, child: entry.value)));
      final texts = textNodesIn(find.byKey(outer));

      expect(texts, isNotEmpty, reason: entry.key);
      for (final text in texts) {
        expect(masked(userInputOnly, text), isTrue, reason: '${entry.key}: ${text.text!.text}');
        expect(masked(neither, text), isFalse, reason: '${entry.key}: ${text.text!.text}');
      }
    }
  });

  testWidgets('text outside an input control has one flag', (tester) async {
    await tester.pumpWidget(app(Column(children: const [Text('beside'), TextField()])));

    expect(masked(userInputOnly, textNode('beside')), isFalse);
    expect(masked(appTextOnly, textNode('beside')), isTrue);
  });
}
