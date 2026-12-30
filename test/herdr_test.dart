import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/fake_herdr_core.dart';
import 'support/harness.dart';

/// The fake `herdr` (test/support/fake_herdr.dart), compiled once.
late String _fakeExe;

/// Puts a fake herdr into [h] and sets the variables herdr gives a pane.
/// Returns the file of its calls.
File _herdr(Harness h, {String pane = 'p-7'}) {
  final exe = '${h.root.path}/herdr${Platform.isWindows ? '.exe' : ''}';
  File(_fakeExe).copySync(exe);
  h.vars
    ..['HERDR_ENV'] = '1'
    ..['HERDR_PANE_ID'] = pane
    ..['HERDR_BIN_PATH'] = exe
    ..['HERDR_SOCKET_PATH'] = '${h.root.path}/herdr.sock';
  return File('$exe.calls.jsonl');
}

/// The args of each call so far. Reports run in the background, so this waits
/// until [count] calls arrived.
Future<List<List<String>>> _calls(File file, int count) async {
  for (var i = 0; i < 100; i++) {
    final lines = file.existsSync() ? file.readAsLinesSync() : const <String>[];
    if (lines.length >= count) {
      return [
        for (final l in lines) [for (final a in (jsonDecode(l) as Map)['args'] as List) '$a'],
      ];
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('expected $count herdr calls, got ${file.existsSync() ? file.readAsLinesSync().length : 0}');
}

String? _flag(List<String> args, String name) {
  final i = args.indexOf(name);
  return i < 0 ? null : args[i + 1];
}

String? _state(List<String> args) => _flag(args, '--state');

void main() {
  setUpAll(() async => _fakeExe = await compileFake('fake_herdr'));

  test('a TUI session reports idle with its resume command, working during a turn, then idle', () async {
    final h = Harness.create('herdr')
      ..script([
        {'text': 'Hi.'},
      ]);
    final calls = _herdr(h);
    // The default data dir: the resume command needs no --data-dir.
    final home = '${h.root.path}/home';
    h.vars['HOME'] = h.vars['USERPROFILE'] = home;
    final core = await h.core(interactive: true, dataDir: '$home${Platform.pathSeparator}.den');
    final id = core.info['id'] as String;

    await _calls(calls, 1);
    await prompt(core, 'hello');
    final all = await _calls(calls, 3);

    expect(all.map(_state), ['idle', 'working', 'idle']);
    final first = all.first;
    expect(first.sublist(0, 3), ['pane', 'report-agent', 'p-7']);
    expect(_flag(first, '--source'), 'den');
    expect(_flag(first, '--agent'), 'den');
    expect(_flag(first, '--agent-session-id'), id);
    expect(first.sublist(first.indexOf('--') + 1), ['den', '-r', id]);
    final seqs = [for (final c in all) int.parse(_flag(c, '--seq')!)];
    expect(seqs, orderedEquals([...seqs]..sort()));
    expect(seqs.toSet(), hasLength(3), reason: 'each report has a higher seq');
  });

  test('a data dir other than ~/.den goes into the resume command', () async {
    final h = Harness.create('herdr');
    final calls = _herdr(h);
    h.vars['HOME'] = '${h.root.path}/home';
    final core = await h.core(interactive: true);
    final id = core.info['id'] as String;

    final first = (await _calls(calls, 1)).first;

    expect(first.sublist(first.indexOf('--') + 1), ['den', '--data-dir', Directory(h.dataDir).absolute.path, '-r', id]);
  });

  test('a failed turn reports idle, not working forever', () async {
    final h = Harness.create('herdr')..script([]);
    final calls = _herdr(h);
    final core = await h.core(interactive: true);

    await _calls(calls, 1);
    await prompt(core, 'hello');

    // The turn fails at once, so the last two reports can start in any order; herdr goes by --seq.
    int seq(List<String> call) => int.parse(_flag(call, '--seq')!);
    final reports = (await _calls(calls, 3))..sort((a, b) => seq(a).compareTo(seq(b)));
    expect(reports.map(_state), ['idle', 'working', 'idle']);
  });

  test('closing den releases the pane, and waits for it', () async {
    final h = Harness.create('herdr');
    final calls = _herdr(h);
    final core = await h.core(interactive: true);
    await _calls(calls, 1);
    File('${calls.path.replaceAll('.calls.jsonl', '')}.slow').writeAsStringSync('300');

    await core.close();

    final last = calls.readAsLinesSync().map((l) => (jsonDecode(l) as Map)['args'] as List).last;
    expect(last.sublist(0, 3), ['pane', 'release-agent', 'p-7']);
    expect(_flag([for (final a in last) '$a'], '--source'), 'den');
  });

  test('/new reports the new session instead of releasing', () async {
    final h = Harness.create('herdr');
    final calls = _herdr(h);
    final core = await h.core(interactive: true);
    final before = core.info['id'];
    await _calls(calls, 1);

    final started = core.messages.firstWhere((m) => m['type'] == 'session');
    core.send({'type': 'command', 'name': 'new', 'args': ''});
    final after = (await started)['id'] as String;

    final all = await _calls(calls, 2);
    expect(after, isNot(before));
    expect(all[1][1], 'report-agent');
    expect(_flag(all[1], '--agent-session-id'), after);
  });

  test('den -p in a herdr pane reports nothing: the pane belongs to whoever runs it', () async {
    final h = Harness.create('herdr')
      ..script([
        {'text': 'Hi.'},
      ]);
    final calls = _herdr(h);

    final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'hello']);

    expect(code, 0, reason: err);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(calls.existsSync(), isFalse);
  });

  test('outside herdr nothing runs', () async {
    final h = Harness.create('herdr');
    final calls = _herdr(h);
    h.vars.remove('HERDR_ENV');
    final core = await h.core(interactive: true);
    await core.close();

    expect(calls.existsSync(), isFalse);
  });

  group('Herdr GUI', () {
    File gui(Harness h, {Map<String, String>? labels}) => fakeHerdrCore(h, _fakeExe, labels: labels);

    List<String> written(File calls) => [
      if (calls.existsSync())
        for (final line in calls.readAsLinesSync())
          if ((jsonDecode(line) as Map)['args'] case ['label', 't1', final String label, '--json'])
            label.substring('settings.pi-resume='.length),
    ];

    test('records the session; /new replaces it and a quit removes it', () async {
      final h = Harness.create('herdr');
      final calls = gui(h);
      final core = await h.core(interactive: true);
      final first = core.info;
      final started = core.messages.firstWhere((m) => m['type'] == 'session');
      core.send({'type': 'command', 'name': 'new', 'args': ''});
      final second = await started;

      final records = written(calls);
      expect(jsonDecode(records.first), {
        'version': 1,
        'agent': 'den',
        'scope': 'scope-1',
        'session': first['id'],
        'file': File(first['log'] as String).absolute.path,
        'cwd': first['cwd'],
        'owner': 'den',
      });
      expect((jsonDecode(records.last) as Map)['session'], second['id']);

      gui(h, labels: {'settings.pi-resume': records.last});
      await core.close();
      expect(written(calls), [...records, '']);
    });

    test('a signal and /reload keep the record', () async {
      final h = Harness.create('herdr');
      final calls = gui(h);
      final core = await h.core(interactive: true);
      gui(h, labels: {'herdr.space': 's', 'herdr.tab': 't', 'settings.pi-resume': written(calls).single});
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'reload', 'args': ''});
      await done;
      await core.close(reason: 'signal');

      expect(written(calls), isNot(contains('')));
    });

    test('a quit leaves the record of another program', () async {
      final h = Harness.create('herdr');
      final calls = gui(h);
      final core = await h.core(interactive: true);
      gui(h, labels: {'settings.pi-resume': '{"agent":"claude"}'});
      await core.close();

      expect(written(calls), hasLength(1));
    });

    test('no record outside a GUI tab, in tmux, in pi or without the TUI', () async {
      for (final (vars, labels, interactive) in [
        (const <String, String>{}, const <String, String>{}, true),
        (const {'TMUX': 'x'}, null, true),
        (const {'PI_SESSION_ID': 'x'}, null, true),
        (const <String, String>{}, null, false),
      ]) {
        final h = Harness.create('herdr');
        final calls = gui(h, labels: labels);
        h.vars.addAll(vars);
        await (await h.core(interactive: interactive)).close();
        expect(written(calls), isEmpty, reason: '$vars $labels $interactive');
      }
    });
  }, skip: Platform.isWindows ? 'the label is for the Linux and macOS shell profile' : false);
}
