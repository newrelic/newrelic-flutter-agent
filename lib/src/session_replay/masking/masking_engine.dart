/*
 * Copyright (c) 2026-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../capture/capture_frame.dart';
import 'marker_mask_signals.dart';
import 'mask_signals.dart';
import 'masking_config.dart';

/// What the mask and unmask rules on an element and its ancestors say. A masked ancestor
/// wins over an unmask below it.
enum MaskRuleState { none, masked, unmasked }

/// The masking state an element passes to its children.
@immutable
class MaskContext {
  const MaskContext({
    this.blocked = false,
    this.ruleState = MaskRuleState.none,
    this.overrides = MaskOverrides.none,
    this.inputControl = false,
  });

  static const MaskContext root = MaskContext();

  final bool blocked;
  final MaskRuleState ruleState;

  /// Each flag's override, resolved down the tree: a `true` can't be turned off below it.
  final MaskOverrides overrides;

  /// Whether the element is inside a text field or a picker.
  final bool inputControl;
}

/// What masking decided for one node.
@immutable
class MaskDecision {
  const MaskDecision({required this.masked, required this.blocked, required this.touchMasked});

  /// For a node that couldn't be decided.
  static const MaskDecision failClosed = MaskDecision(masked: true, blocked: false, touchMasked: true);

  static const MaskDecision _blocked = MaskDecision(masked: true, blocked: true, touchMasked: true);

  /// Whether the node's content is hidden.
  final bool masked;

  /// Whether the node is drawn as a box with nothing of it or under it.
  final bool blocked;

  /// Whether touches on the node are dropped.
  final bool touchMasked;
}

/// Decides, as native does, what of each captured node session replay shows.
class MaskingEngine {
  MaskingEngine({required this.config, MaskSignalSource signals = const MarkerMaskSignals()}) : _signals = signals;

  final MaskingConfig config;
  final MaskSignalSource _signals;

  /// The context of [element], whose parent's context is [parent]. Throws what the signal
  /// source throws.
  MaskContext enter(MaskContext parent, Element element) {
    final signals = _signals.signalsOf(element);
    final inputControl = parent.inputControl || _isInputControl(element.widget);
    if (identical(signals, MaskSignals.none) && inputControl == parent.inputControl) return parent;
    return MaskContext(
      blocked: parent.blocked || signals.block,
      ruleState: _ruleState(parent.ruleState, signals),
      overrides: _overrides(parent.overrides, signals.overrides),
      inputControl: inputControl,
    );
  }

  /// The context of an element whose signals couldn't be read: everything under it is masked
  /// and its touches are dropped.
  MaskContext failedEnter(MaskContext parent) {
    final overrides = parent.overrides;
    return MaskContext(
      blocked: parent.blocked,
      ruleState: MaskRuleState.masked,
      overrides: MaskOverrides(
        maskApplicationText: overrides.maskApplicationText,
        maskUserInputText: overrides.maskUserInputText,
        maskAllImages: overrides.maskAllImages,
        maskAllUserTouches: true,
      ),
      inputControl: parent.inputControl,
    );
  }

  /// The decision for [node], whose element's context is [context].
  MaskDecision decide(MaskContext context, CaptureNode node) {
    if (context.blocked) return MaskDecision._blocked;
    return MaskDecision(masked: _masksContent(context, node), blocked: false, touchMasked: _masksTouches(context));
  }

  bool _masksContent(MaskContext context, CaptureNode node) {
    final overrides = context.overrides;
    final kind = node.kind;
    if (kind == CaptureKind.text) {
      final masksAsAppText = _masks(context, overrides.maskApplicationText, config.maskApplicationText);
      if (!context.inputControl) return masksAsAppText;
      return masksAsAppText || _masks(context, overrides.maskUserInputText, config.maskUserInputText);
    }
    if (kind == CaptureKind.editable) {
      if (node.editable?.obscureText ?? true) return true;
      return _masks(context, overrides.maskUserInputText, config.maskUserInputText);
    }
    if (kind == CaptureKind.image || kind == CaptureKind.icon) {
      return _masks(context, overrides.maskAllImages, config.maskAllImages);
    }
    return false;
  }

  /// Whether a flag whose per-widget override is [override] and whose config value is
  /// [configFlag] masks content in [context], highest tier first.
  bool _masks(MaskContext context, bool? override, bool configFlag) {
    if (config.mode != MaskingMode.custom) return true;
    if (context.ruleState == MaskRuleState.masked) return true;
    if (override == true) return true;
    if (context.ruleState == MaskRuleState.unmasked) return false;
    if (override == false) return false;
    return configFlag;
  }

  bool _masksTouches(MaskContext context) {
    final override = context.overrides.maskAllUserTouches;
    if (override != null) return override;
    if (config.mode == MaskingMode.custom) {
      if (context.ruleState == MaskRuleState.masked) return true;
      if (context.ruleState == MaskRuleState.unmasked) return false;
    }
    return config.maskAllUserTouches;
  }

  /// A control whose text mixes what native splits into user input (a placeholder, a picked
  /// value) and app labels (a field's label or helper text). Its text takes both flags.
  static bool _isInputControl(Widget widget) =>
      widget is InputDecorator ||
      widget is CupertinoTextField ||
      widget is CupertinoDatePicker ||
      widget is CupertinoTimerPicker ||
      widget is CupertinoPicker ||
      widget is DropdownButton ||
      widget is CalendarDatePicker ||
      widget is DatePickerDialog ||
      widget is DateRangePickerDialog ||
      widget is TimePickerDialog;

  static MaskRuleState _ruleState(MaskRuleState parent, MaskSignals signals) {
    if (parent == MaskRuleState.masked || signals.mask) return MaskRuleState.masked;
    if (signals.unmask || parent == MaskRuleState.unmasked) return MaskRuleState.unmasked;
    return MaskRuleState.none;
  }

  static MaskOverrides _overrides(MaskOverrides parent, MaskOverrides own) => MaskOverrides(
        maskApplicationText: _override(parent.maskApplicationText, own.maskApplicationText),
        maskUserInputText: _override(parent.maskUserInputText, own.maskUserInputText),
        maskAllImages: _override(parent.maskAllImages, own.maskAllImages),
        maskAllUserTouches: _override(parent.maskAllUserTouches, own.maskAllUserTouches),
      );

  static bool? _override(bool? parent, bool? own) => parent == true || own == true ? true : own ?? parent;
}
