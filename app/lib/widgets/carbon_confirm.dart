import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../design/ab_carbon.dart';

/// Presents a confirmation modal as a centred card on every form factor.
///
/// A confirm is a question, not a form: the adaptive default goes full screen
/// on a phone, which makes "Delete?" feel like a destination. [builder] always
/// runs under a Carbon theme: when the presenting [context] sits outside any
/// [AbCarbonScope] (the modal route would otherwise fall back to Carbon White
/// compact), the modal gets its own.
Future<T?> showCarbonConfirmModal<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  ValueGetter<bool>? canDismiss,
}) {
  final scoped = CarbonTheme.listenableOf(context) != null;
  return showCarbonModal<T>(
    context,
    barrierDismissible: barrierDismissible,
    canDismiss: canDismiss,
    presentation: const CarbonModalPresentation.centered(),
    builder: scoped
        ? builder
        : (modalContext) =>
              AbCarbonScope(child: Builder(builder: builder)),
  );
}

/// Asks a yes/no question in a Carbon confirmation modal; dismissing it any
/// other way answers no.
///
/// A [danger] confirmation opens on Cancel, the safe choice.
Future<bool> showCarbonConfirm(
  BuildContext context, {
  required String title,
  required String body,
  required String confirmLabel,
  String cancelLabel = 'Cancel',
  bool danger = false,
}) async {
  final confirmed = await showCarbonConfirmModal<bool>(
    context,
    builder: (modalContext) {
      final t = CarbonTheme.of(modalContext);
      void answer(bool value) => Navigator.of(modalContext).pop(value);
      return CarbonModal.confirmation(
        title: title,
        body: Text(
          body,
          style: t.typography.body.copyWith(color: t.colors.textPrimary),
        ),
        danger: danger,
        secondary: CarbonModalAction(
          label: cancelLabel,
          onPressed: () => answer(false),
        ),
        primary: CarbonModalAction(
          label: confirmLabel,
          onPressed: () => answer(true),
        ),
      );
    },
  );
  return confirmed ?? false;
}
