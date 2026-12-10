import 'package:antgrid/models/ab_message.dart' show GitFileStatusEntry;
import 'package:antgrid/models/git_primary_action.dart';
import 'package:antgrid/models/git_status_index.dart';
import 'package:antgrid/models/git_sync_state.dart';
import 'package:flutter_test/flutter_test.dart';

GitFileStatusEntry _e(String path, {String s = 'M', bool staged = false}) =>
    GitFileStatusEntry(path: path, status: s, staged: staged);

GitStatusIndex _idx([List<GitFileStatusEntry> es = const []]) =>
    GitStatusIndex(es);

const _tracking = GitSyncState(
  branch: 'main',
  remote: 'origin',
  remoteBranch: 'main',
  hasUpstream: true,
  hasRemote: true,
);

GitSyncState _sync({int ahead = 0, int behind = 0}) => GitSyncState(
  branch: 'main',
  remote: 'origin',
  remoteBranch: 'main',
  hasUpstream: true,
  hasRemote: true,
  ahead: ahead,
  behind: behind,
);

const _unpublished = GitSyncState(branch: 'main', hasRemote: true);

GitPrimaryAction _primary(
  GitStatusIndex c,
  GitSyncState s, {
  bool committing = false,
  GitSyncOp? syncing,
}) => resolveGitPrimaryAction(
  counts: c,
  sync: s,
  committing: committing,
  syncing: syncing,
);

List<GitMenuOption> _menu(
  GitStatusIndex c,
  GitSyncState s, {
  bool committing = false,
  GitSyncOp? syncing,
}) => resolveGitMenu(
  counts: c,
  sync: s,
  committing: committing,
  syncing: syncing,
);

GitMenuOption _opt(List<GitMenuOption> m, GitMenuCommand c) =>
    m.firstWhere((o) => o.command == c);

void main() {
  group('primary action precedence', () {
    test('conflict blocks the commit and beats staged files', () {
      final a = _primary(
        _idx([_e('a', s: '!'), _e('b', staged: true)]),
        _tracking,
      );
      expect(a.kind, GitPrimaryKind.commitBlocked);
      expect(a.label, 'Commit');
      expect(a.enabled, isFalse);
    });

    test('staged files give Commit with a count of N', () {
      final a = _primary(
        _idx([_e('a', staged: true), _e('b', staged: true), _e('c', staged: true), _e('d')]),
        _tracking,
      );
      expect(a.kind, GitPrimaryKind.commit);
      expect(a.label, 'Commit');
      expect(a.count, 3);
      expect(a.trailingLabel, '3');
      expect(a.enabled, isTrue);
      expect(a.commits, isTrue);
    });

    test('nothing staged gives Commit all with a count of N', () {
      final a = _primary(
        _idx([for (final n in 'abcde'.split('')) _e(n)]),
        _tracking,
      );
      expect(a.kind, GitPrimaryKind.commitAll);
      expect(a.label, 'Commit all');
      expect(a.count, 5);
    });

    test('a partially staged file counts once', () {
      final a = _primary(
        _idx([_e('a', staged: true), _e('a'), _e('b', staged: true)]),
        _tracking,
      );
      expect(a.label, 'Commit');
      expect(a.count, 2);
    });

    test('changes beat publish, pull and push', () {
      expect(_primary(_idx([_e('a')]), _unpublished)!.kind,
          GitPrimaryKind.commitAll);
      expect(_primary(_idx([_e('a')]), _sync(behind: 2, ahead: 1))!.kind,
          GitPrimaryKind.commitAll);
    });

    test('unpublished branch gives Publish branch', () {
      final a = _primary(_idx(), _unpublished);
      expect(a.kind, GitPrimaryKind.publish);
      expect(a.label, 'Publish branch');
      expect(a.count, isNull);
      expect(a.trailingLabel, isNull);
    });

    test('behind gives Pull N, also when diverged', () {
      final a = _primary(_idx(), _sync(behind: 3));
      expect((a.label, a.trailingLabel), ('Pull', '3'));
      final d = _primary(_idx(), _sync(behind: 1, ahead: 4));
      expect((d.label, d.trailingLabel), ('Pull', '1'));
    });

    test('ahead gives Push N', () {
      final a = _primary(_idx(), _sync(ahead: 2));
      expect(a.kind, GitPrimaryKind.push);
      expect((a.label, a.trailingLabel), ('Push', '2'));
    });

    test('nothing to do keeps a disabled Commit in place', () {
      for (final sync in [
        _tracking,
        GitSyncState.empty,
        const GitSyncState(branch: 'main'),
        const GitSyncState(hasRemote: true),
      ]) {
        final a = _primary(_idx(), sync);
        expect(a.kind, GitPrimaryKind.commitBlocked);
        expect(a.label, 'Commit');
        expect(a.trailingLabel, isNull);
        expect(a.enabled, isFalse);
      }
    });

    test('a busy label carries no count', () {
      final a = _primary(_idx([_e('a', staged: true)]), _tracking,
          committing: true);
      expect(a.label, 'Committing…');
      expect(a.trailingLabel, isNull);
    });
  });

  group('busy', () {
    test('commit, push, publish and pull labels disable the button', () {
      final c = _primary(_idx([_e('a')]), _tracking, committing: true);
      expect(c.label, 'Committing…');
      expect(c.enabled, isFalse);
      expect(
        _primary(_idx(), _sync(ahead: 1), syncing: GitSyncOp.push).label,
        'Pushing…',
      );
      final pub = _primary(_idx(), _unpublished, syncing: GitSyncOp.push);
      expect(pub.label, 'Publishing…');
      expect(pub.enabled, isFalse);
      expect(
        _primary(_idx(), _sync(behind: 1), syncing: GitSyncOp.pull)!.label,
        'Pulling…',
      );
    });

    test('busy with no other action still returns a disabled busy action', () {
      final p = _primary(_idx(), _tracking, syncing: GitSyncOp.push);
      expect(p.kind, GitPrimaryKind.push);
      expect(p.label, 'Pushing…');
      expect(p.enabled, isFalse);
      final q = _primary(_idx(), _tracking, syncing: GitSyncOp.pull);
      expect(q.kind, GitPrimaryKind.pull);
      expect(q.label, 'Pulling…');
      final r = _primary(_idx(), _tracking, committing: true);
      expect(r.kind, GitPrimaryKind.commit);
      expect(r.enabled, isFalse);
    });

    test('a conflict stays disabled and equality is value-based', () {
      final a = _primary(_idx([_e('a', s: '!')]), _tracking, committing: true);
      expect(a.enabled, isFalse);
      expect(
        _primary(_idx(), _sync(ahead: 2)),
        _primary(_idx(), _sync(ahead: 2)),
      );
    });
  });

  group('header ahead arrow', () {
    test('hidden when the primary is Push, shown for Commit and Pull', () {
      final s = _sync(ahead: 2);
      expect(gitHeaderShowsAhead(s, _primary(_idx(), s)), isFalse);
      expect(gitHeaderShowsAhead(s, _primary(_idx([_e('a')]), s)), isTrue);
      final d = _sync(ahead: 2, behind: 1);
      expect(gitHeaderShowsAhead(d, _primary(_idx(), d)), isTrue);
      expect(gitHeaderShowsAhead(_tracking, _primary(_idx(), _tracking)),
          isFalse);
      expect(gitHeaderShowsAhead(_unpublished, _primary(_idx(), _unpublished)),
          isFalse);
    });

    test('push is disabled while busy or behind', () {
      expect(gitHeaderPushEnabled(_sync(ahead: 1), busy: false), isTrue);
      expect(gitHeaderPushEnabled(_sync(ahead: 1), busy: true), isFalse);
      expect(
        gitHeaderPushEnabled(_sync(ahead: 1, behind: 1), busy: false),
        isFalse,
      );
    });
  });

  group('menu', () {
    test('always lists all five in order', () {
      expect(_menu(_idx(), GitSyncState.empty).map((o) => o.label), [
        'Push',
        'Pull',
        'Commit and push',
        'Stage all',
        'Publish branch',
      ]);
    });

    test('committing disables every command, Stage all included', () {
      final m = _menu(_idx([_e('a')]), _sync(ahead: 1), committing: true);
      for (final c in [
        GitMenuCommand.push,
        GitMenuCommand.pull,
        GitMenuCommand.commitAndPush,
        GitMenuCommand.stageAll,
        GitMenuCommand.publish,
      ]) {
        expect(_opt(m, c).enabled, isFalse);
        expect(_opt(m, c).disabledReason, 'Another git action is running');
      }
    });

    test('a sync alone leaves Stage all live', () {
      final m = _menu(
        _idx([_e('a')]),
        _sync(ahead: 1),
        syncing: GitSyncOp.push,
      );
      expect(_opt(m, GitMenuCommand.stageAll).enabled, isTrue);
    });

    test('level with upstream', () {
      final m = _menu(_idx(), _tracking);
      expect(_opt(m, GitMenuCommand.push).disabledReason, 'Nothing to push');
      expect(_opt(m, GitMenuCommand.pull).enabled, isTrue);
      expect(_opt(m, GitMenuCommand.commitAndPush).disabledReason,
          'Nothing to commit');
      expect(_opt(m, GitMenuCommand.stageAll).disabledReason,
          'Nothing to stage');
      expect(_opt(m, GitMenuCommand.publish).disabledReason,
          'Already published');
    });

    test('ahead and behind asks for a pull first', () {
      final m = _menu(_idx([_e('a')]), _sync(ahead: 1, behind: 1));
      expect(_opt(m, GitMenuCommand.push).disabledReason, 'Pull first');
      expect(_opt(m, GitMenuCommand.commitAndPush).disabledReason,
          'Pull first');
      expect(_opt(m, GitMenuCommand.pull).enabled, isTrue);
    });

    test('ahead enables Push; changes enable Commit and push and Stage all', () {
      final m = _menu(_idx([_e('a')]), _sync(ahead: 1));
      expect(_opt(m, GitMenuCommand.push).enabled, isTrue);
      expect(_opt(m, GitMenuCommand.commitAndPush).enabled, isTrue);
      expect(_opt(m, GitMenuCommand.stageAll).enabled, isTrue);
    });

    test('unpublished branch', () {
      final m = _menu(_idx([_e('a')]), _unpublished);
      expect(_opt(m, GitMenuCommand.publish).enabled, isTrue);
      expect(_opt(m, GitMenuCommand.commitAndPush).enabled, isTrue);
      expect(_opt(m, GitMenuCommand.push).disabledReason,
          'Publish the branch first');
      expect(_opt(m, GitMenuCommand.pull).disabledReason,
          'Publish the branch first');
    });

    test('detached HEAD with a remote', () {
      final m = _menu(
        _idx([_e('a')]),
        const GitSyncState(hasRemote: true),
      );
      expect(_opt(m, GitMenuCommand.commitAndPush).disabledReason,
          'Not on a branch');
      expect(_opt(m, GitMenuCommand.push).disabledReason, 'Not on a branch');
      expect(_opt(m, GitMenuCommand.publish).disabledReason,
          'Not on a branch');
    });

    test('no remote', () {
      final m = _menu(_idx([_e('a')]), const GitSyncState(branch: 'main'));
      expect(_opt(m, GitMenuCommand.commitAndPush).disabledReason,
          'No remote to push to');
      expect(_opt(m, GitMenuCommand.publish).disabledReason, 'No remote');
    });

    test('conflicts block Commit and push', () {
      final m = _menu(_idx([_e('a', s: '!')]), _tracking);
      expect(_opt(m, GitMenuCommand.commitAndPush).disabledReason,
          'Resolve conflicts first');
    });
  });
}
