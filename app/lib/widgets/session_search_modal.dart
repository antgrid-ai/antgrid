import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../providers/session_search.dart';
import 'session_search_results.dart';

/// The MOBILE session search: an icon in the canvas's top bar that opens a
/// full-screen search modal.
///
/// Not the desktop's inline field with a hanging popup, which is a pointer
/// pattern. On a phone an always-open text box costs a whole row of a screen
/// that has none to spare, and a popup anchored under it can only show a few
/// rows before the keyboard takes the rest. Both Material and iOS answer this
/// the same way — a search icon in the navigation bar that expands into a
/// dedicated full-screen surface — so that is what this is: the query and its
/// results own the screen while the search is open, and nothing else competes
/// for the space.
class SessionSearchButton extends StatelessWidget {
  const SessionSearchButton({super.key});

  @override
  Widget build(BuildContext context) {
    return CarbonButton.iconOnly(
      icon: const CarbonIcon(CarbonIcons.search),
      semanticLabel: 'Search sessions',
      onPressed: () => showSessionSearch(context),
    );
  }
}

/// Opens the full-screen session search. Returns when it is dismissed.
///
/// A dialog route rather than an overlay, so the Android back button and the
/// system back gesture close it for free — an overlay would swallow neither and
/// would let back walk out of the whole route underneath instead.
///
/// The widgets-level dialog route, not Material's `showDialog`: the modal
/// paints its own Carbon surface, and the Material dialog would put a card
/// shape and theme under it.
///
/// The query is cleared however the route closes (close button, a taken row,
/// back, Escape, a barrier tap). The modal is a transient surface: unlike the
/// desktop field, which stays on screen holding its query, there is nothing
/// left to show a stale one, so reopening starts fresh.
Future<void> showSessionSearch(BuildContext context) {
  final container = ProviderScope.containerOf(context, listen: false);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss',
    // The modal draws its own safe-area padding: the results list must run to
    // the bottom edge under the gesture bar, not stop short of it.
    pageBuilder: (_, _, _) => const _SessionSearchModal(),
  ).whenComplete(
    () => container.read(sessionSearchQueryProvider.notifier).set(''),
  );
}

@visibleForTesting
const sessionSearchModalKey = Key('session-search-modal');

class _SessionSearchModal extends ConsumerStatefulWidget {
  const _SessionSearchModal();

  @override
  ConsumerState<_SessionSearchModal> createState() =>
      _SessionSearchModalState();
}

class _SessionSearchModalState extends ConsumerState<_SessionSearchModal> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: ref.read(sessionSearchQueryProvider),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _set(String query) =>
      ref.read(sessionSearchQueryProvider.notifier).set(query);

  void _close() => Navigator.of(context).pop();

  @override
  Widget build(BuildContext context) {
    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final t = CarbonTheme.of(context);
          return ColoredBox(
            key: sessionSearchModalKey,
            color: t.colors.background,
            child: SizedBox.expand(
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(CarbonSpacing.spacing04),
                      child: Row(
                        spacing: CarbonSpacing.spacing03,
                        children: [
                          Expanded(
                            child: CarbonSearch(
                              controller: _controller,
                              placeholder: 'Search sessions…',
                              size: CarbonFieldSize.large,
                              // The modal exists only to be typed into, so it
                              // opens with the keyboard already up.
                              autofocus: true,
                              // Not debounced: filtering is a local pass over
                              // the session cache, so a keystroke costs a
                              // rebuild, not a round trip.
                              onChanged: _set,
                              onCleared: () => _set(''),
                            ),
                          ),
                          CarbonButton.iconOnly(
                            icon: const CarbonIcon(CarbonIcons.close),
                            semanticLabel: 'Close search',
                            onPressed: _close,
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      height: CarbonBorders.hairline,
                      child: ColoredBox(
                        color: t.borderSubtle(CarbonLayer.of(context)),
                      ),
                    ),
                    Expanded(
                      child: SessionSearchResults(
                        // Straight to the session, then out of the way — the
                        // modal has nothing to say once a row is taken.
                        onOpened: _close,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
