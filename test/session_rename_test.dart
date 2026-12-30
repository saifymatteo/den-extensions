import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

late String _fakeExe;

/// A den with `session-rename` on, whose naming runs are fakes that answer `Found it.`.
Harness _harness([Map<String, String> options = const {}]) {
  final h = Harness.create('session-rename');
  final exe = '${h.root.path}/den${Platform.isWindows ? '.exe' : ''}';
  File(_fakeExe).copySync(exe);
  h.vars['DEN_BIN'] = exe;
  h.options(options);
  return h..script([
    for (var i = 0; i < 1000; i++) {'text': 'Ok.'},
  ]);
}

/// The args of each naming run.
List<List<String>> _calls(Harness h) {
  final file = File('${h.vars['DEN_BIN']}.calls.jsonl');
  if (!file.existsSync()) return [];
  return [for (final line in file.readAsLinesSync()) (jsonDecode(line) as List).cast<String>()];
}

String? _flag(List<String> args, String name) => args.contains(name) ? args[args.indexOf(name) + 1] : null;

Future<Map<String, Object?>> _next(Core core, String type) => core.messages.firstWhere((m) => m['type'] == type);

void main() {
  setUpAll(() async => _fakeExe = await compileFake('fake_den'));

  test('the first prompt names the session once, with the chosen model and without tools', () async {
    final h = _harness({'model': 'claude-code/claude-haiku-5-5'});
    final core = await h.core(interactive: true);
    final named = _next(core, 'name');
    await prompt(core, 'fix the footer');
    expect((await named)['name'], 'Found it');
    await prompt(core, 'and the header');

    final args = _calls(h).single;
    expect(_flag(args, '--provider'), 'claude-code');
    expect(_flag(args, '--model'), 'claude-haiku-5-5');
    expect(_flag(args, '--level'), 'low');
    expect(_flag(args, '--tools'), '');
    expect(_flag(args, '--session-dir'), endsWith(['sessions', 'session-rename'].join(Platform.pathSeparator)));
    expect(_flag(args, '--print'), endsWith('<message>\nfix the footer\n</message>'));
  });

  test('den takes the args of a naming run, whichever extensions are installed', () async {
    final h = _harness();
    final core = await h.core(interactive: true);
    final named = _next(core, 'name');
    await prompt(core, 'fix the footer');
    await named;

    // The later --data-dir and --cwd of the args win. den stops on a --disable of an extension that it does not know.
    // stderr can have a notice of den; the extension reads it only after a failure.
    final (code, out, err) = await h.cli(_calls(h).single);
    expect((code, out), (0, 'Ok.\n'), reason: err);
  });

  test('without a chosen model it takes the one of the session', () async {
    final h = _harness();
    final core = await h.core(interactive: true);
    final named = _next(core, 'name');
    await prompt(core, 'hi');
    await named;
    expect(_flag(_calls(h).single, '--provider'), 'echo');
  });

  test('a session with a typed name asks no model', () async {
    final h = _harness();
    final core = await h.core(interactive: true);
    final done = _next(core, 'command_end');
    core.send({'type': 'command', 'name': 'name', 'args': 'mine'});
    await done;
    await prompt(core, 'hi');
    expect(_calls(h), isEmpty);
    expect(core.info['name'], 'mine');
  });

  test('an old session gets a name from its first prompt', () async {
    final h = _harness();
    final old = await h.core();
    await prompt(old, 'the first one');
    expect(_calls(h), isEmpty, reason: 'a headless run gets no name');
    await old.close();

    final core = await h.core(interactive: true, resume: old.log.sessionId);
    final named = _next(core, 'name');
    await prompt(core, 'a later one');
    await named;
    expect(_flag(_calls(h).single, '--print'), contains('the first one'));
  });

  test('a failure shows once, and the next prompt tries again', () async {
    final h = _harness();
    final core = await h.core(interactive: true);
    final errors = <String>[];
    core.messages.where((m) => m['type'] == 'error').listen((m) => errors.add('${m['message']}'));
    final error = _next(core, 'error');
    await prompt(core, 'FAIL');
    await error;
    // The second failure sends nothing to wait for. A third run starts only when the second is over.
    while (_calls(h).length < 3) {
      await prompt(core, 'again');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await core.close();
    expect(errors, [allOf(contains('cannot name the session'), contains('no such model'))]);
    expect(core.log.name, isNull);
  });
}
