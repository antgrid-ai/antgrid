import 'package:antgrid/design/ab_carbon.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/cupertino.dart'
    show
        CupertinoDesktopTextSelectionToolbar,
        CupertinoTextSelectionToolbar,
        CupertinoTheme;
import 'package:flutter/material.dart'
    show
        AdaptiveTextSelectionToolbar,
        DesktopTextSelectionToolbar,
        TextSelectionTheme,
        TextSelectionToolbar;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The names of every `Ab*` widget under [scope] (default: the single
/// [AbCarbonScope]), skipping the types in [allow]. The agent mark is allowed
/// by default: its logo is content imagery and builds Ab widgets of its own.
/// The pattern needs a capital after `Ab` so framework widgets such as
/// `AbsorbPointer` do not match.
List<String> abWidgetsInScope(
  WidgetTester tester, {
  Finder? scope,
  Set<String> allow = const {'AbAgentMark'},
}) {
  final found = <String>[];
  void visit(Element element) {
    final name = element.widget.runtimeType.toString();
    if (allow.contains(name)) {
      // A scope is only a theme boundary: what it wraps is still the
      // surface under test, so the walk goes through it. Any other allowed
      // widget is opaque content.
      if (name == 'AbCarbonScope') element.visitChildren(visit);
      return;
    }
    if (RegExp(r'^Ab[A-Z]').hasMatch(name)) found.add(name);
    element.visitChildren(visit);
  }

  tester.element(scope ?? find.byType(AbCarbonScope)).visitChildren(visit);
  return found;
}

/// Descriptions of every selectable surface under [scope] (default: the first
/// [AbCarbonScope]) whose selection colour is not the ambient Carbon
/// `colors.highlight`, or whose handle colour is not `colors.textPrimary`.
///
/// Covers [SelectableRegion], [EditableText] and any [RenderParagraph] that
/// is registered with a selection registrar. A painted paragraph is checked
/// by its own `selectionColor`, the value that reaches the canvas.
List<String> selectionStyleViolations(WidgetTester tester, {Finder? scope}) {
  final found = <String>[];
  void check(Element element, String what, Color? selection) {
    final colors = CarbonTheme.of(element).colors;
    final handle = TextSelectionTheme.of(element).selectionHandleColor;
    final cupertinoHandle = CupertinoTheme.of(element).selectionHandleColor;
    if (selection != colors.highlight) {
      found.add('$what selects with $selection, not ${colors.highlight}');
    }
    if (handle != colors.textPrimary) {
      found.add('$what handle is $handle, not ${colors.textPrimary}');
    }
    if (cupertinoHandle != colors.textPrimary) {
      found.add(
        '$what cupertino handle is $cupertinoHandle, not ${colors.textPrimary}',
      );
    }
  }

  void visit(Element element) {
    final widget = element.widget;
    if (widget is SelectableRegion) {
      check(
        element,
        'SelectableRegion',
        DefaultSelectionStyle.of(element).selectionColor,
      );
    } else if (widget is EditableText) {
      check(
        element,
        'EditableText',
        widget.selectionColor ?? DefaultSelectionStyle.of(element).selectionColor,
      );
    } else if (element is RenderObjectElement) {
      final render = element.renderObject;
      if (render is RenderParagraph && render.registrar != null) {
        check(element, 'Text', render.selectionColor);
      }
    }
    element.visitChildren(visit);
  }

  tester.element(scope ?? find.byType(AbCarbonScope).first).visitChildren(visit);
  return found;
}

/// The Material or Cupertino platform selection toolbars currently on screen,
/// by type name. A Carbon surface shows its own menu instead, so any entry is
/// the host app's chrome leaking in.
List<String> platformSelectionToolbars() {
  const types = <String, Type>{
    'AdaptiveTextSelectionToolbar': AdaptiveTextSelectionToolbar,
    'TextSelectionToolbar': TextSelectionToolbar,
    'DesktopTextSelectionToolbar': DesktopTextSelectionToolbar,
    'CupertinoTextSelectionToolbar': CupertinoTextSelectionToolbar,
    'CupertinoDesktopTextSelectionToolbar':
        CupertinoDesktopTextSelectionToolbar,
  };
  return [
    for (final entry in types.entries)
      if (find.byType(entry.value, skipOffstage: false).evaluate().isNotEmpty)
        entry.key,
  ];
}
