import 'package:flutter/material.dart' show Scaffold;
import 'package:flutter/widgets.dart';

/// Closes the phone's slide-in drawer when [context] is inside an open one, and
/// returns the context to carry on with; null when no drawer was open.
///
/// That is the scaffold's context, not the row's: closing the drawer unmounts
/// the row long before a cold open finishes, and the open reports its failures
/// only through a context that is still mounted. It also resolves past the
/// drawer's own scaffold, so the open does not pop the drawer a second time
/// while it is still animating shut.
BuildContext? closeOpenDrawer(BuildContext context) {
  final scaffold = Scaffold.maybeOf(context);
  if (scaffold == null || !scaffold.isDrawerOpen) return null;
  scaffold.closeDrawer();
  return scaffold.context;
}
