import '../models/session_entry.dart';

/// The same badge stands for every checkout kind, so the worktree sentence is
/// worded as a general statement rather than a claim about this session.
const kSessionDeletingTip =
    'Deleting this session. Removing a session\'s own worktree can take a '
    'while.';

/// Whether this session runs somewhere other than the project root.
///
/// Derived by exclusion — anything that is not `main` is isolated — because the
/// bridge's checkout kinds are an open set (`CHECKOUT_KINDS` in
/// `bridge/src/worktrees/checkout-types.ts`) and a kind this build has never
/// heard of is still not the shared tree. Matching the mechanism instead would
/// leave a future kind wearing no marker at all, which is the one answer that is
/// certainly wrong.
bool sessionIsIsolated(SessionEntry s) => s.checkoutKind != 'main';

/// What a row may claim about an isolated session's workspace.
///
/// [unknown] is the answer for a `checkoutState` this build cannot name, and it
/// is load-bearing rather than defensive: the bridge owns that vocabulary and
/// may widen it, so an unrecognised value must degrade to the weakest true
/// statement instead of being read as either healthy or broken.
enum SessionCheckoutHealth { ready, unavailable, unknown }

SessionCheckoutHealth sessionCheckoutHealth(String? state) => switch (state) {
  'ready' => SessionCheckoutHealth.ready,
  'missing' || 'failed' => SessionCheckoutHealth.unavailable,
  _ => SessionCheckoutHealth.unknown,
};

/// The isolation badge's explanation, shared by every rendering of it so no two
/// surfaces can describe one workspace differently.
String sessionIsolationTip(SessionCheckoutHealth health, bool preparing) {
  if (preparing) return 'Preparing this session\'s workspace…';
  return switch (health) {
    SessionCheckoutHealth.ready =>
      'Own worktree — this session works in its own copy of the project, separate from your main tree.',
    SessionCheckoutHealth.unavailable =>
      'This session\'s worktree is unavailable.',
    // The most conservative claim available: it stays true whatever the state
    // turns out to mean.
    SessionCheckoutHealth.unknown => 'Own worktree.',
  };
}

/// The shared-workspace badge's explanation for [others] other sessions in the
/// directory; zero means an older bridge set the flag without a count.
String sharedWorkspaceTip(int others) => others > 0
    ? 'Shared workspace — ${others == 1 ? '1 other session works' : '$others other sessions work'} '
          'in this directory. Every one of them edits the same files '
          'and commits to the same branch, at the same time.'
    : 'Shared workspace — other sessions work in this directory, '
          'editing the same files and committing to the same branch.';
