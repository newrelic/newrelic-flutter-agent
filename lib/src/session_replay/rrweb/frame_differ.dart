/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'css_style.dart';
import 'rnode.dart';
import 'rrweb_constants.dart';
import 'rrweb_nodes.dart';

/// Diffs two frames into one rrweb mutation. Unlike a plain id/hash comparison it notices
/// nodes that moved to another parent and siblings that were reordered.
class FrameDiffer {
  const FrameDiffer();

  /// The mutation that takes the player from [prev] to [next], or null if they're the same.
  ///
  /// [sheetStyles] is each node's style as of the last full snapshot. The snapshot's style sheet
  /// keeps a rule per element id until the next snapshot, so an element added again under the same
  /// id would pick up any property its rule sets that the new inline style doesn't; adds reset
  /// those to `initial`.
  Map<String, dynamic>? diff(
    RTree prev,
    RTree next, {
    Map<int, Map<String, String>> sheetStyles = const <int, Map<String, String>>{},
  }) {
    final readd = _nodesToReadd(prev, next);
    final removes = _removes(prev, next, readd);
    final adds = _adds(next, readd, sheetStyles);
    final texts = <Map<String, dynamic>>[];
    final attributes = <Map<String, dynamic>>[];
    for (final entry in next.nodes.entries) {
      if (readd.contains(entry.key)) continue;
      final before = prev.nodes[entry.key]!;
      final after = entry.value;
      final styleChanges = _styleChanges(before.style, after.style);
      if (styleChanges.isNotEmpty) {
        attributes.add(<String, dynamic>{
          'id': after.id,
          'attributes': <String, dynamic>{'id': after.selector, 'style': styleChanges},
        });
      }
      if (after.text != before.text) {
        texts.add(<String, dynamic>{'id': after.textId, 'value': after.text});
      }
    }
    if (adds.isEmpty && removes.isEmpty && texts.isEmpty && attributes.isEmpty) return null;
    return <String, dynamic>{
      'source': RRWebSource.mutation,
      'adds': adds,
      'removes': removes,
      'texts': texts,
      'attributes': attributes,
    };
  }

  /// The ids in [next] that must be added: new nodes, nodes that can't be patched in place,
  /// reseated siblings, and everything under any of those.
  Set<int> _nodesToReadd(RTree prev, RTree next) {
    final readd = <int>{};
    for (final entry in next.nodes.entries) {
      final before = prev.nodes[entry.key];
      if (before == null || _mustReplace(before, entry.value)) readd.add(entry.key);
    }
    _reseatReordered(prev, next, readd);
    // Pre-order: a parent is decided before its children.
    for (final entry in next.nodes.entries) {
      if (readd.contains(entry.value.parentId)) readd.add(entry.key);
    }
    return readd;
  }

  bool _mustReplace(RNode before, RNode after) =>
      before.tag != after.tag ||
      before.kind != after.kind ||
      before.parentId != after.parentId ||
      (before.text == null) != (after.text == null);

  /// Among the children that stay under the same parent, finds those that moved relative to
  /// the rest and marks all but the longest run that kept its order.
  void _reseatReordered(RTree prev, RTree next, Set<int> readd) {
    for (final parent in next.nodes.values) {
      final before = prev.nodes[parent.id];
      if (before == null || readd.contains(parent.id)) continue;
      final survivors = <int>[
        for (final id in parent.childIds)
          if (!readd.contains(id) && prev.nodes.containsKey(id)) id,
      ];
      if (survivors.length < 2) continue;
      final previousIndex = <int, int>{};
      for (var i = 0; i < before.childIds.length; i++) {
        previousIndex[before.childIds[i]] = i;
      }
      final sequence = <int>[for (final id in survivors) previousIndex[id]!];
      if (_isAscending(sequence)) continue;
      final keep = _longestIncreasing(sequence);
      for (var i = 0; i < survivors.length; i++) {
        if (!keep.contains(i)) readd.add(survivors[i]);
      }
    }
  }

  bool _isAscending(List<int> values) {
    for (var i = 1; i < values.length; i++) {
      if (values[i] < values[i - 1]) return false;
    }
    return true;
  }

  /// Indexes of one longest strictly increasing subsequence of [values]. Quadratic, which is
  /// fine for the children of one parent.
  Set<int> _longestIncreasing(List<int> values) {
    final length = List<int>.filled(values.length, 1);
    final previous = List<int>.filled(values.length, -1);
    var best = 0;
    for (var i = 0; i < values.length; i++) {
      for (var j = 0; j < i; j++) {
        if (values[j] < values[i] && length[j] + 1 > length[i]) {
          length[i] = length[j] + 1;
          previous[i] = j;
        }
      }
      if (length[i] > length[best]) best = i;
    }
    final keep = <int>{};
    for (var i = best; i != -1; i = previous[i]) {
      keep.add(i);
    }
    return keep;
  }

  /// A removed node takes its subtree with it, so only the top of each removed subtree is listed.
  List<Map<String, dynamic>> _removes(RTree prev, RTree next, Set<int> readd) {
    final gone = <int>{
      for (final id in prev.nodes.keys)
        if (!next.nodes.containsKey(id) || readd.contains(id)) id,
    };
    return <Map<String, dynamic>>[
      for (final id in gone)
        if (!gone.contains(prev.nodes[id]!.parentId)) <String, dynamic>{'parentId': prev.nodes[id]!.parentId, 'id': id},
    ];
  }

  /// Parent first, siblings right to left: when a node is added, the sibling it goes before
  /// either survived or was added a moment ago.
  List<Map<String, dynamic>> _adds(RTree next, Set<int> readd, Map<int, Map<String, String>> sheetStyles) {
    final adds = <Map<String, dynamic>>[];
    void visit(int id) {
      final node = next.nodes[id]!;
      if (readd.contains(id)) {
        adds.add(<String, dynamic>{
          'parentId': node.parentId,
          'nextId': _nextSibling(next, node),
          'node': elementNodeJson(node,
              inlineStyle: cssText(_withSheetResets(node.style, sheetStyles[id])),
              childNodes: <Map<String, dynamic>>[]),
        });
        final text = node.text;
        if (text != null) {
          adds.add(<String, dynamic>{
            'parentId': node.id,
            'nextId': null,
            'node': textNodeJson(node.textId!, text),
          });
        }
      }
      for (var i = node.childIds.length - 1; i >= 0; i--) {
        visit(node.childIds[i]);
      }
    }

    visit(next.rootId);
    return adds;
  }

  /// [style] plus `initial` for each property the node's style sheet rule sets and [style] doesn't.
  Map<String, String> _withSheetResets(Map<String, String> style, Map<String, String>? sheet) {
    if (sheet == null) return style;
    final padded = <String, String>{...style};
    for (final key in sheet.keys) {
      if (!style.containsKey(key)) padded[key] = 'initial';
    }
    return padded;
  }

  int? _nextSibling(RTree next, RNode node) {
    final parent = next.nodes[node.parentId];
    if (parent == null) return null;
    final index = parent.childIds.indexOf(node.id);
    return index + 1 < parent.childIds.length ? parent.childIds[index + 1] : null;
  }

  /// What to set so the player matches [after]: changed properties, and `initial` for a
  /// property that's gone (an inline `initial` overrides the snapshot's style sheet).
  Map<String, String> _styleChanges(Map<String, String> before, Map<String, String> after) {
    final changes = <String, String>{};
    after.forEach((key, value) {
      if (before[key] != value) changes[key] = value;
    });
    for (final key in before.keys) {
      if (!after.containsKey(key)) changes[key] = 'initial';
    }
    return changes;
  }
}
