/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'rnode.dart';
import 'rrweb_constants.dart';

Map<String, dynamic> textNodeJson(int id, String text, {bool isStyle = false}) => <String, dynamic>{
      'type': RRWebNodeType.text,
      'textContent': text,
      'isStyle': isStyle,
      'id': id,
    };

/// The element for [node]. [inlineStyle] is set for nodes added in a mutation; a full snapshot
/// styles elements from its style sheet by their id selector instead.
Map<String, dynamic> elementNodeJson(
  RNode node, {
  String? inlineStyle,
  required List<Map<String, dynamic>> childNodes,
}) {
  return <String, dynamic>{
    'type': RRWebNodeType.element,
    'tagName': node.tag,
    'attributes': <String, dynamic>{'id': node.selector, if (inlineStyle != null) 'style': inlineStyle},
    'childNodes': childNodes,
    'id': node.id,
  };
}
