import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../providers/sessions.dart';
import 'carbon_session_badges.dart';

/// The agent bar's badge for the focused session.
class ActiveSessionApprovalBadge extends ConsumerWidget {
  const ActiveSessionApprovalBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => AbCarbonScope(
    child: CarbonSessionApprovalBadge(
      session: ref.watch(activeSessionProvider),
    ),
  );
}
