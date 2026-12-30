import 'dart:async';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Runs git in the working directory as a test user. In a git hook, git sets variables such as `GIT_DIR` that point
/// to the real repository, so no `GIT_*` variable reaches it.
void _git(Harness h, List<String> args) {
  final environment = {...Platform.environment}..removeWhere((name, _) => name.toUpperCase().startsWith('GIT_'));
  const settings = ['user.name=t', 'user.email=t@example.com', 'commit.gpgsign=false', 'core.autocrlf=false'];
  final result = Process.runSync(
    'git',
    [
      for (final setting in settings) ...['-c', setting],
      ...args,
    ],
    workingDirectory: h.workDir,
    environment: environment,
    includeParentEnvironment: false,
  );
  if (result.exitCode != 0) throw StateError('git ${args.join(' ')}: ${result.stderr}');
}

/// The widget [id] once [ready] accepts it: git runs beside the turn.
Future<Map<Object?, Object?>> _widget(Core core, String id, bool Function(Map<Object?, Object?>) ready) async {
  for (var i = 0; i < 200; i++) {
    final widget = (core.info['widgets'] as Map)[id];
    if (widget is Map && ready(widget)) return widget;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('$id stays ${(core.info['widgets'] as Map)[id]}');
}

/// `M a.txt +1 -2` for each row.
List<String> _rows(Map<Object?, Object?> widget) => [
  for (final row in (widget['rows'] as List).cast<Map>())
    [
      row['mark'],
      row['label'],
      for (final value in (row['values'] as List?) ?? const []) (value as Map)['text'],
    ].join(' '),
];

void main() {
  group('changes', () {
    // The harness env has no PATH; git needs the one of the test.
    Harness repo() {
      final h = Harness.create('changes')..vars['PATH'] = Platform.environment['PATH'] ?? '';
      _git(h, ['init', '--quiet']);
      return h;
    }

    test('shows modified, new, deleted and renamed files with their lines, and follows the tool calls', () async {
      final h = repo()
        ..file('a.txt', 'one\ntwo\n')
        ..file('gone.txt', 'x\n')
        ..file('old name.txt', 'same\nsame 2\nsame 3\n')
        ..script([
          {
            'tool_calls': [
              {
                'id': 'w',
                'name': 'write',
                'input': {'path': 'later.txt', 'content': 'hi\n'},
              },
            ],
          },
          {'text': 'Done.'},
        ]);
      _git(h, ['add', '.']);
      _git(h, ['commit', '--quiet', '-m', 'first']);
      h
        ..file('a.txt', 'one\n2\n3\n')
        ..file('ünï.txt', 'new\n');
      _git(h, ['rm', '--quiet', 'gone.txt']);
      _git(h, ['mv', 'old name.txt', 'new name.txt']);

      final core = await h.core(interactive: true);
      final first = await _widget(core, 'changes/files', (w) => w['count'] == '4');
      expect(_rows(first), unorderedEquals(['M a.txt +2 -1', 'D gone.txt -1', 'R new name.txt', 'A ünï.txt']));
      expect(first['summary'], '4 files +2 -2');

      await prompt(core, 'go');
      final second = await _widget(core, 'changes/files', (w) => w['count'] == '5');
      expect(_rows(second), contains('A later.txt'));
    });

    test('a repository without a commit shows its files; a long list is cut', () async {
      final h = repo();
      for (var i = 10; i < 22; i++) {
        h.file('f$i.txt', 'x\n');
      }
      final core = await h.core(interactive: true);
      final widget = await _widget(core, 'changes/files', (w) => w['count'] == '12');
      expect(_rows(widget), hasLength(9));
      expect(_rows(widget).last, '… 4 more');
    });

    test('a program that the repository names does not run', () async {
      final h = repo()..file('a.txt', 'x\n');
      _git(h, ['add', '.']);
      _git(h, ['commit', '--quiet', '-m', 'first']);
      h.file('a.txt', 'y\n');
      _git(h, ['config', 'core.fsmonitor', 'touch ran-monitor; false']);
      _git(h, ['config', 'diff.external', 'touch ran-diff; false']);
      final core = await h.core(interactive: true);
      final widget = await _widget(core, 'changes/files', (w) => w['count'] == '1');
      expect(_rows(widget), ['M a.txt +1 -1']);
      expect(File('${h.workDir}/ran-monitor').existsSync(), isFalse);
      expect(File('${h.workDir}/ran-diff').existsSync(), isFalse);
    });

    test('outside a repository, and in a headless run, nothing shows', () async {
      final h = Harness.create('changes')
        ..vars['PATH'] = Platform.environment['PATH'] ?? ''
        // The temp directory itself may be in a repository.
        ..vars['GIT_CEILING_DIRECTORIES'] = Directory.systemTemp.path;
      final core = await h.core(interactive: true);
      final widget = await _widget(core, 'changes/files', (_) => true);
      expect(widget['rows'], isEmpty);
      final headless = await repo().core();
      expect(headless.info['widgets'], isNot(contains('changes/files')));
    });
  });
}
