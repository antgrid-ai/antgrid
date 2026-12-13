import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/session_entry.dart';
import '../providers/sessions.dart';

/// A Lead row or a worker the Lead made. The Handler must never watch either:
/// the bridge refuses to arm it there, and the app offers no control for it.
bool leadHidesHandler(SessionEntry? e) =>
    e != null && (e.isLeadRow || e.leadOwned);

/// Not gated on Lead support: a row carries `role` or `leadTaskId` only when a
/// Lead-capable bridge made it.
final activeSessionHidesHandlerProvider = Provider<bool>(
  (ref) => leadHidesHandler(ref.watch(activeSessionProvider)),
);
