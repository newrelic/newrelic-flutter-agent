/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/widgets.dart';

// These widgets build their child and nothing else. Session replay finds them by type while it
// walks the Element tree, so they can't be broken by `--obfuscate`, and they change no layout,
// paint or hit testing.
//
// Masking follows where a widget is *built*. A marker covers what its own subtree builds, and
// nothing Flutter builds elsewhere inherits it: not a route, not an overlay entry (dialogs,
// bottom sheets, menus, dropdowns, tooltips), and not a Hero while it flies. Put the marker
// inside the builder of what you want covered.

/// Masks everything under it in session replay: text, text input, images and icons, and, when the
/// agent's masking mode is custom, touches.
///
/// A mask wins over an [NewRelicUnmask] below it. Password fields are always masked, whatever
/// wraps them.
///
/// Masking follows where a widget is built. What Flutter builds elsewhere doesn't inherit a
/// marker around it: routes, overlay entries and Hero flights. Put the marker inside:
///
/// * a Hero's `child`, so the flying copy is masked;
/// * the builder of a dialog, bottom sheet or menu;
/// * a `SnackBar`'s `content`: a `SnackBar` is built by the Scaffold, not where you call
///   `showSnackBar`;
/// * a slot that needs a particular widget type, such as `Scaffold.appBar` (it needs a
///   `PreferredSizeWidget`): a marker can't wrap that slot, so put it inside that widget.
///
/// ```dart
/// NewRelicMask(child: Text(user.cardNumber))
///
/// showDialog<void>(
///   context: context,
///   builder: (_) => NewRelicMask(child: AlertDialog(content: Text(user.cardNumber))),
/// );
/// ```
class NewRelicMask extends StatelessWidget {
  const NewRelicMask({super.key, required this.child});

  /// The widget whose subtree is masked.
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Shows everything under it in session replay, even where the agent's settings would mask it.
///
/// A [NewRelicMask] above it wins, so an unmask can't reveal what an ancestor masks. Password
/// fields stay masked. When the agent's session replay mode masks everything, an unmask has no
/// effect.
///
/// Masking follows where a widget is built. What Flutter builds elsewhere doesn't inherit a
/// marker around it: routes, overlay entries and Hero flights. Put the marker inside a Hero's
/// `child` and inside the builder of a dialog, bottom sheet or menu.
///
/// ```dart
/// NewRelicUnmask(child: Text('Welcome back'))
/// ```
class NewRelicUnmask extends StatelessWidget {
  const NewRelicUnmask({super.key, required this.child});

  /// The widget whose subtree is shown.
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Hides everything under it in session replay: it appears as a box of the same size and style,
/// with no content, and nothing below it is captured.
///
/// Block wins over [NewRelicMask] and [NewRelicUnmask] anywhere above or below it.
///
/// Masking follows where a widget is built. What Flutter builds elsewhere doesn't inherit a
/// marker around it: routes, overlay entries and Hero flights. Put the marker inside a Hero's
/// `child` and inside the builder of a dialog, bottom sheet or menu.
///
/// ```dart
/// NewRelicBlock(child: CreditCardForm())
/// ```
class NewRelicBlock extends StatelessWidget {
  const NewRelicBlock({super.key, required this.child});

  /// The widget whose subtree is blocked.
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
