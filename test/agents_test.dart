import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/harness.dart';

late String _fakeExe;

Map<String, Object?> _call(String id, Map<String, Object?> input) => {
  'tool_calls': [
    {'id': id, 'name': 'delegate', 'input': input},
  ],
};

/// A den whose subagents are fakes, with the agent files [agents] by name.
Harness _harness([Map<String, String> agents = const {}]) {
  final h = Harness.create('agents');
  final exe = '${h.root.path}/den${Platform.isWindows ? '.exe' : ''}';
  File(_fakeExe).copySync(exe);
  h.vars.addAll({'HOME': '${h.root.path}/home', 'DEN_BIN': exe});
  for (final MapEntry(key: name, value: text) in agents.entries) {
    File('${h.root.path}/home/.den/agents/$name.md')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  }
  return h;
}

List<List<Object?>> _calls(Harness h) => [
  for (final line in File('${h.vars['DEN_BIN']}.calls.jsonl').readAsLinesSync()) jsonDecode(line) as List,
];

List<Map> _data(Harness h, String type) => [
  for (final e in h.entries)
    if (e['type'] == type) e['data'] as Map,
];

String? _flag(List<Object?> args, String name) {
  final i = args.indexOf(name);
  return i < 0 ? null : '${args[i + 1]}';
}

const _scout = '''
---
name: scout
description: "Looks things up."
tools: read, bash, search
model: claude-code/claude-sonnet-5-6
thinking: low
---

You are a scout.
''';

void main() {
  setUpAll(() async => _fakeExe = await compileFake('fake_den'));

  test('the call returns at once; the report of the agent starts a turn', () async {
    final h = _harness({'scout': _scout})
      ..script([
        _call('d1', {'agent': 'scout', 'task': 'Where is X?'}),
        {'text': 'Waiting.'},
        {'text': 'Thanks.'},
      ]);
    final core = await h.core(interactive: true);
    final shown = <Object?>[];
    core.messages.where((m) => m['type'] == 'status' && m['id'] == 'agents').listen((m) => shown.add(m['text']));
    final widgets = <List<Object?>>[];
    core.messages.where((m) => m['id'] == 'agents/runs').listen((m) {
      widgets.add([for (final row in (m['widget'] as Map)['rows'] as List) (row as Map)['label']]);
    });
    final turns = core.messages.where((m) => m['type'] == 'turn_end').take(2).drain<void>();
    core.send({'type': 'prompt', 'text': 'go'});
    await turns;

    expect(widgets, [
      ['scout 1: Where is X?'],
      <Object?>[],
    ]);
    expect(_data(h, 'tool_result').single['content'], '[scout started as run 1]');
    final report = _data(h, 'user').last;
    expect(report['text'], endsWith('\n\nFound it.'));
    expect(report['label'], matches(r'^scout 1 reported after \d+ s$'));
    expect(shown, ['◆ scout 1', null]);

    final args = _calls(h).single;
    expect(_flag(args, '--provider'), 'claude-code');
    expect(_flag(args, '--model'), 'claude-sonnet-5-6');
    expect(_flag(args, '--level'), 'low');
    expect(_flag(args, '--tools'), 'read,bash,search');
    expect(_flag(args, '--disable'), 'agents');
    // Apart from the agent files of the user, and from the sessions that den continues.
    expect(_flag(args, '--session-dir'), endsWith(['sessions', 'agents'].join(Platform.pathSeparator)));
    // /resume shows the first line, so the runs of one agent differ there.
    expect(_flag(args, '--print'), 'Where is X?\n\n# Your instructions\n\nYou are a scout.');
  });

  test('the fields of an agent file can go on over several lines', () async {
    final h =
        _harness({
          'scout': '---\ndescription: >\n  Looks\n  things up.\ntools:\n  - read\n  - my-tool\n---\nYou are a scout.',
        })..script([
          _call('d1', {'agent': 'scout', 'task': 'Where is X?'}),
          {'text': 'Ok.'},
        ]);
    final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'go']);
    expect(code, 0, reason: err);
    expect(_flag(_calls(h).single, '--tools'), 'read,my-tool');
  });

  test('the agents of pi do not count', () async {
    final h = _harness();
    final pi = '${h.root.path}/home/.pi/agent';
    h.vars['PI_CODING_AGENT_DIR'] = pi;
    File('$pi/agents/scout.md')
      ..createSync(recursive: true)
      ..writeAsStringSync(_scout);
    h.script([
      _call('d1', {'agent': 'scout', 'task': 'x'}),
      {'text': 'Ok.'},
    ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    expect(_data(h, 'tool_result').single['content'], 'delegate: agent must be one of worker');
  });

  test('without agent files there is a worker, which takes the model of the session', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': '/new things'}),
        {'text': 'Ok.'},
      ]);
    final (code, _, err) = await h.cli(['--provider', 'echo', '--model', 'big', '--level', 'high', '-p', 'go']);
    expect(code, 0, reason: err);

    // A headless den waits for the report.
    expect(_data(h, 'tool_result').single, {'id': 'd1', 'content': 'Found it.', 'is_error': false});
    final args = _calls(h).single;
    expect(
      [
        for (final f in ['--provider', '--model', '--level', '--tools']) _flag(args, f),
      ],
      [
        'echo', 'big', 'high', null, //
      ],
    );
    expect(_flag(args, '--print'), ' /new things', reason: 'no command');
  });

  test('a task that starts with "/" is no command, with instructions after it too', () async {
    final h = _harness({'scout': _scout})
      ..script([
        _call('d1', {'agent': 'scout', 'task': '\n/new things'}),
        {'text': 'Ok.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    expect(_flag(_calls(h).single, '--print'), ' /new things\n\n# Your instructions\n\nYou are a scout.');
  });

  test('a failed agent says why', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'FAIL'}),
        _call('d2', {'agent': 'nobody', 'task': 'x'}),
        {'text': 'Ok.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    final [failed, unknown] = _data(h, 'tool_result');
    expect(failed['is_error'], isTrue);
    expect(failed['content'], allOf(contains('exit code 1'), contains('no such model')));
    expect(unknown['content'], 'delegate: agent must be one of worker');
  });

  test('the option limits the agents at once; /agents lists and stops them, with no report', () async {
    final h = _harness();
    h.options({'parallel': 1});
    h.script([
      _call('d1', {'agent': 'worker', 'task': 'WAIT'}),
      _call('d2', {'agent': 'worker', 'task': 'more'}),
      {'text': 'Ok.'},
    ]);
    final core = await h.core(interactive: true);
    await prompt(core, 'go');
    expect(_data(h, 'tool_result').last['content'], 'delegate: 1 agents run already; wait for a report');

    Future<Object?> command(String args) async {
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'agents', 'args': args});
      return (await done)['text'];
    }

    Future<Object?> choices() async {
      final answer = core.messages.firstWhere((m) => m['type'] == 'choices');
      core.send({'type': 'choices', 'command': 'agents', 'subcommand': 'stop'});
      return (await answer)['choices'];
    }

    expect(await command(''), contains(RegExp(r'run 1 · worker · runs · \d+ s · WAIT')));
    expect(await choices(), [
      {'value': '1', 'description': 'worker: WAIT'},
    ]);
    expect(await command('stop 1'), 'stopped worker 1');
    expect(await choices(), isEmpty, reason: 'only a run that goes on can stop');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await command(''), contains('worker · stopped'));
    expect(_data(h, 'user'), hasLength(1));
  });

  test('den takes the args of a delegation: a prompt of several lines that starts with a dash', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': '- one\n--two'}),
        {'text': 'Ok.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    final args = [for (final a in _calls(h).single) '$a'];

    h.script([
      {'text': 'Hi.'},
    ]);
    // The later --data-dir and --cwd of the args win.
    expect(await h.cli(args), (0, 'Hi.\n', ''));
    // An older den puts a directory `sessions` of its own in between.
    final log = Directory('${h.dataDir}/sessions/agents').listSync(recursive: true).whereType<File>().single;
    expect(log.readAsStringSync(), contains(jsonEncode('- one\n--two')));
  });

  test('the sessions of den name a subagent under the session that started it', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'Where is X?'}),
        {'text': 'Ok.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    // The fake took the args; here the real den runs them.
    final args = [for (final a in _calls(h).single) '$a'];
    h.script([
      {'text': 'Hi.'},
    ]);
    expect(await h.cli(args), (0, 'Hi.\n', ''));

    final sessions = (await h.core()).sessions;
    final parent = sessions.singleWhere((s) => s['label'] == 'go');
    final subagent = sessions.singleWhere((s) => s['label'] == 'Where is X?');
    expect(subagent, containsPair('parent', parent['id']));
    expect(subagent, containsPair('kind', 'subagent'));
  });
}
