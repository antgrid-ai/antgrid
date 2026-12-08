import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:fleather/fleather.dart';
import 'package:flutter/widgets.dart';

/// Composer editor theme built exclusively from Carbon tokens — never from
/// FleatherThemeData.fallback, which derives from Material ThemeData.
FleatherThemeData buildComposerTheme(BuildContext context) {
  final t = CarbonTheme.of(context);
  final c = t.colors;
  final level = CarbonLayer.of(context);
  final body = t.typography.body.copyWith(color: c.textPrimary);
  final mono = t.typography.code.copyWith(color: c.textPrimary);
  // Code sits one step off the surface the prompt is on so it reads as inset.
  final codeFill = t.field(level);

  // No top inset: the prompt marker beside the editor is seated against the
  // first line's top edge, so a leading gap would drop the text below it.
  TextBlockTheme block(TextStyle style, {BoxDecoration? decoration}) =>
      TextBlockTheme(
        style: style,
        spacing: const VerticalSpacing(top: 0, bottom: CarbonSpacing.spacing02),
        decoration: decoration,
      );

  TextBlockTheme heading(TextStyle style) =>
      block(style.copyWith(color: c.textPrimary));

  return FleatherThemeData(
    bold: body.copyWith(fontWeight: FontWeight.w600),
    italic: body.copyWith(fontStyle: FontStyle.italic),
    underline: body.copyWith(decoration: TextDecoration.underline),
    strikethrough: body.copyWith(decoration: TextDecoration.lineThrough),
    link: body.copyWith(color: c.linkPrimary),
    paragraph: block(body),
    heading1: heading(t.typography.headingLarge),
    heading2: heading(t.typography.heading),
    heading3: heading(body.copyWith(fontWeight: FontWeight.w600)),
    // 4-6 have no autoformat trigger in v1; style like h3 so decoded or
    // legacy content still renders inside the system.
    heading4: heading(body.copyWith(fontWeight: FontWeight.w600)),
    heading5: heading(body.copyWith(fontWeight: FontWeight.w600)),
    heading6: heading(body.copyWith(fontWeight: FontWeight.w600)),
    lists: block(body),
    quote: block(
      body.copyWith(color: c.textSecondary),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: t.borderStrong(level),
            width: CarbonBorders.focus,
          ),
        ),
      ),
    ),
    code: block(
      mono,
      decoration: BoxDecoration(
        color: codeFill,
        border: Border.all(color: t.borderSubtle(level)),
      ),
    ),
    inlineCode: InlineCodeThemeData(
      style: mono,
      backgroundColor: codeFill,
      radius: Radius.zero,
    ),
    horizontalRule: HorizontalRuleThemeData(
      height: CarbonSpacing.spacing03,
      thickness: CarbonBorders.hairline,
      color: t.borderSubtle(level),
    ),
  );
}
