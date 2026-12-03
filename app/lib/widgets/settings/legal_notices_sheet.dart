import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show SelectionArea;
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:flutter/widgets.dart';

import '../carbon_selection_menu.dart';

/// One bundled legal document, shown as an accordion item.
@immutable
class LegalNotice {
  const LegalNotice({required this.title, required this.text});

  final String title;
  final String text;
}

// Titles are fixed here rather than parsed out of the files: LICENSE.md opens
// with the licence's own wording and Elastic's with a bare heading, so no
// single rule reads them all.
const _legalDocuments = <({String asset, String title})>[
  (asset: 'assets/legal/LICENSE.md', title: 'Mozilla Public License 2.0'),
  (asset: 'assets/legal/LICENSING.md', title: 'Antgrid licensing map'),
  (asset: 'assets/legal/THIRD-PARTY.md', title: 'Third-party software'),
  (
    asset: 'assets/legal/BRAND-ASSETS-LICENSE.md',
    title: 'Antgrid Brand Assets Licence',
  ),
  (
    asset: 'assets/legal/SOURCE_OFFER.md',
    title: 'Source code for Antgrid distributions',
  ),
  (asset: 'assets/legal/ELASTIC-2.0.md', title: 'Elastic License 2.0 (ELv2)'),
];

Future<List<LegalNotice>> loadBundledLegalNotices([AssetBundle? bundle]) async {
  final assets = bundle ?? rootBundle;
  final notices = <LegalNotice>[];
  for (final document in _legalDocuments) {
    notices.add(
      LegalNotice(
        title: document.title,
        text: await assets.loadString(document.asset),
      ),
    );
  }
  return notices;
}

Future<void> showLegalNotices(
  BuildContext context, {
  Future<List<LegalNotice>> Function() load = loadBundledLegalNotices,
}) {
  return showCarbonModal<void>(
    context,
    builder: (_) => LegalNoticesSheet(load: load),
  );
}

class LegalNoticesSheet extends StatefulWidget {
  const LegalNoticesSheet({super.key, required this.load});

  final Future<List<LegalNotice>> Function() load;

  @override
  State<LegalNoticesSheet> createState() => _LegalNoticesSheetState();
}

class _LegalNoticesSheetState extends State<LegalNoticesSheet> {
  // Created once: a FutureBuilder handed a fresh future on every build
  // refetches the assets and flashes blank whenever MediaQuery changes.
  late final Future<List<LegalNotice>> _notices = widget.load();

  @override
  Widget build(BuildContext context) {
    return CarbonModal.informational(
      title: 'Licences & notices',
      size: CarbonModalSize.md,
      body: _NoticesBody(notices: _notices),
    );
  }
}

class _NoticesBody extends StatelessWidget {
  const _NoticesBody({required this.notices});

  final Future<List<LegalNotice>> notices;

  // Share of the viewport a centred card keeps whichever section is open, so
  // opening one does not re-centre the card.
  static const double _cardHeightShare = 0.8;

  // What the card spends outside the body's content box: the modal's title row
  // and the body's own padding and hairline frame.
  double _chromeHeight(BuildContext context, CarbonThemeData theme) {
    final title = theme.isTouch
        ? theme.typography.headingLarge
        : theme.typography.title;
    final lineHeight =
        MediaQuery.textScalerOf(context).scale(title.fontSize ?? 16) *
        (title.height ?? 1.25);
    final closeSize = theme.isTouch
        ? theme.minTarget
        : math.max(theme.minTarget, CarbonSizes.lg);
    final header = math.max(
      closeSize,
      CarbonSpacing.spacing05 + lineHeight + CarbonSpacing.spacing03,
    );
    return header +
        CarbonSpacing.spacing03 +
        CarbonSpacing.spacing09 +
        2 * CarbonBorders.hairline;
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final content = FutureBuilder<List<LegalNotice>>(
      future: notices,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const CarbonNotification(
            kind: CarbonNotificationKind.error,
            subtitle: 'Bundled notices could not be loaded.',
          );
        }
        final data = snapshot.data;
        if (data == null) {
          return const CarbonInlineLoading(
            status: CarbonInlineLoadingStatus.active,
            description: 'Loading notices…',
          );
        }
        return _NoticeAccordion(notices: data);
      },
    );

    // The modal route carries only CarbonTheme across, so the selection
    // colours are installed here, and the menu host sits below that scope.
    // CupertinoTheme inside the scope installs its own IconTheme, which would
    // reset the accordion chevrons to 24px; CarbonTheme's is re-applied.
    final icons = IconTheme.of(context);
    final selectable = CarbonSelectionScope(
      child: IconTheme(
        data: icons,
        child: Builder(
          builder: (host) => SelectionArea(
            contextMenuBuilder: (_, state) =>
                CarbonSelectionMenu.region(host: host, state: state),
            child: content,
          ),
        ),
      ),
    );

    // One tree shape on both presentations, so crossing the full-screen
    // breakpoint keeps the open sections, scroll offset and selection. Full
    // screen leaves the height to the modal's own body.
    final fullScreen = CarbonModalFrame.fullScreenOf(context);
    return SizedBox(
      height: fullScreen
          ? null
          : math.max(
              0.0,
              MediaQuery.sizeOf(context).height * _cardHeightShare -
                  _chromeHeight(context, theme),
            ),
      child: SingleChildScrollView(child: selectable),
    );
  }
}

class _NoticeAccordion extends StatelessWidget {
  const _NoticeAccordion({required this.notices});

  final List<LegalNotice> notices;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final style = theme.typography.code.copyWith(
      color: theme.colors.textPrimary,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Carbon leaves the last quarter of accordion content empty. The
        // notices are hard-wrapped near 72 columns, so in that column nearly
        // every line spills a short tail onto a line of its own. The text
        // spans the item instead, keeping Carbon's start inset at both ends
        // and running over the end padding, inside the item's own clip.
        final textWidth = math.max(
          0.0,
          constraints.maxWidth - 2 * CarbonSpacing.spacing05,
        );
        return CarbonAccordion(
          size: CarbonAccordionSize.large,
          children: [
            for (var i = 0; i < notices.length; i++)
              CarbonAccordionItem(
                key: ValueKey<String>(notices[i].title),
                initiallyOpen: i == 0,
                title: Text(notices[i].title),
                child: OverflowBox(
                  alignment: AlignmentDirectional.topStart,
                  fit: OverflowBoxFit.deferToChild,
                  minWidth: textWidth,
                  maxWidth: textWidth,
                  child: Text(notices[i].text, style: style),
                ),
              ),
          ],
        );
      },
    );
  }
}
