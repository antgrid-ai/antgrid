import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/cupertino.dart' show CupertinoTheme;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';
import '../support/host_theme.dart';

void main() {
  for (final (name, theme) in [
    ('White', CarbonThemeData.forBrightness(Brightness.light)),
    ('Gray 100', CarbonThemeData.forBrightness(Brightness.dark)),
  ]) {
    for (final selectable in ['SelectionArea', 'SelectableText']) {
      testWidgets('$selectable under $name takes Carbon selection colours, '
          'not the host\'s', (tester) async {
        late DefaultSelectionStyle style;
        late Color handle;
        late Color cupertinoHandle;
        final Widget text = selectable == 'SelectionArea'
            ? const SelectionArea(child: Text('alpha'))
            : const SelectableText('alpha');
        await pumpCarbon(
          tester,
          underHostileHost(
            CarbonSelectionScope(
              child: Builder(
                builder: (context) {
                  style = DefaultSelectionStyle.of(context);
                  handle = TextSelectionTheme.of(context).selectionHandleColor!;
                  cupertinoHandle = CupertinoTheme.of(
                    context,
                  ).selectionHandleColor;
                  return text;
                },
              ),
            ),
          ),
          theme: theme,
        );

        expect(style.selectionColor, theme.colors.highlight);
        expect(style.selectionColor, isNot(hostSelection));
        expect(handle, theme.colors.textPrimary);
        expect(cupertinoHandle, theme.colors.textPrimary);
        final painted = selectable == 'SelectionArea'
            ? tester
                  .renderObject<RenderParagraph>(
                    find.descendant(
                      of: find.text('alpha'),
                      matching: find.byType(RichText),
                    ),
                  )
                  .selectionColor
            : tester
                  .widget<EditableText>(find.byType(EditableText))
                  .selectionColor;
        expect(painted, theme.colors.highlight);
      });
    }
  }
}
