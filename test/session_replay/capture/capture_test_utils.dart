/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter_test/flutter_test.dart';
import 'package:newrelic_mobile/src/session_replay/capture/capture_frame.dart';
import 'package:newrelic_mobile/src/session_replay/capture/render_tree_walker.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_config.dart';
import 'package:newrelic_mobile/src/session_replay/masking/masking_engine.dart';

/// Every node under [root], [root] first, in paint order (pre-order).
List<CaptureNode> flatten(CaptureNode root) {
  final nodes = <CaptureNode>[];
  void visit(CaptureNode node) {
    nodes.add(node);
    node.children.forEach(visit);
  }

  visit(root);
  return nodes;
}

/// The node captured for the render object of the single widget [finder] finds.
CaptureNode nodeFor(CaptureFrame frame, Finder finder) {
  final renderObject = finder.evaluate().single.renderObject;
  return flatten(frame.root).singleWhere((node) => identical(node.renderObject, renderObject));
}

/// Masks nothing, so tests can read what a node captured.
const MaskingConfig allShown = MaskingConfig(
  mode: MaskingMode.custom,
  maskApplicationText: false,
  maskUserInputText: false,
  maskAllImages: false,
  maskAllUserTouches: false,
);

/// A walker whose masking shows everything but password fields.
RenderTreeWalker unmaskedWalker({NodeExtractor? extractor}) =>
    RenderTreeWalker(extractor: extractor, masking: MaskingEngine(config: allShown));
