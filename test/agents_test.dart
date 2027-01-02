import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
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

const _rule = '\n\n# Your report\n';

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
    final widgets = <List<Object?>>[]; // the label and the values of each row
    core.messages.where((m) => m['id'] == 'agents/runs').listen((m) {
      widgets.add([
        for (final row in ((m['widget'] as Map)['rows'] as List).cast<Map>()) (row['label'], row['values']),
      ]);
    });
    final turns = core.messages.where((m) => m['type'] == 'turn_end').take(2).drain<void>();
    core.send({'type': 'prompt', 'text': 'go'});
    await turns;

    expect(widgets, hasLength(3));
    expect(widgets[0], [('scout 1', null)]);
    final (label, values) = widgets[1].single as (Object?, Object?);
    expect(label, 'scout 1');
    expect(values, [
      {'text': 'turn 3/50 ·'},
      {'text': '120k', 'color': 'warning'},
    ]);
    expect(widgets[2], isEmpty);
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
    // Apart from the agent files of the user, and from the sessions that den continues.
    expect(_flag(args, '--session-dir'), endsWith(['sessions', 'agents'].join(Platform.pathSeparator)));
    // /resume shows the first line, so the runs of one agent differ there.
    expect(_flag(args, '--print'), startsWith('Where is X?\n\n# Your instructions\n\nYou are a scout.$_rule'));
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
    expect(_flag(args, '--print'), startsWith(' /new things$_rule'), reason: 'no command');
  });

  test('a task that starts with "/" is no command, with instructions after it too', () async {
    final h = _harness({'scout': _scout})
      ..script([
        _call('d1', {'agent': 'scout', 'task': '\n/new things'}),
        {'text': 'Ok.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    expect(_flag(_calls(h).single, '--print'), startsWith(' /new things\n\n# Your instructions\n\nYou are a scout.'));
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
    expect(
      failed['content'],
      allOf(contains('exit code 1'), contains('no such model'), isNot(contains('agents/progress'))),
    );
    expect(unknown['content'], 'delegate: agent must be one of worker');
  });

  /// Runs `/agents <args>` and gives its text.
  Future<Object?> command(Core core, String args) async {
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'agents', 'args': args});
    return (await done)['text'];
  }

  Future<List<Object?>> rows(Core core) async {
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'agents', 'args': ''});
    return [
      for (final row in (((await done)['list'] as Map)['rows'] as List).cast<Map>())
        if (row['group'] == 'Runs') row['mark'],
    ];
  }

  /// Waits for [check], for at most 10 s.
  Future<void> until(FutureOr<bool> Function() check) async {
    for (var i = 0; !await check(); i++) {
      if (i == 500) fail('it did not happen');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  List<String> labels(Harness h) => [
    for (final data in _data(h, 'user')) '${data['label'] ?? data['text']}'.replaceAll(RegExp(r'\d+ s'), 'N s'),
  ];

  test('more agents than the option allows wait for their turn; /agents stop ends one or all', () async {
    final h = _harness()..options({'parallel': 1});
    h.script([
      _call('d1', {'agent': 'worker', 'task': 'WAIT'}),
      _call('d2', {'agent': 'worker', 'task': 'second WAIT'}),
      _call('d3', {'agent': 'worker', 'task': 'third WAIT'}),
      {'text': 'Ok.'},
      {'text': 'I know.'},
    ]);
    final core = await h.core(interactive: true);
    await prompt(core, 'go');
    expect(_data(h, 'tool_result').map((r) => r['content']), [
      '[worker started as run 1]',
      '[worker started as run 2; it waits until one of the others ends]',
      '[worker started as run 3; it waits until one of the others ends]',
    ]);
    expect(await rows(core), ['◆', '◇', '◇']);

    Future<Object?> choices() async {
      final answer = core.messages.firstWhere((m) => m['type'] == 'choices');
      core.send({'type': 'choices', 'command': 'agents', 'subcommand': 'stop'});
      return (await answer)['choices'];
    }

    expect(await choices(), [
      {'value': '1', 'description': 'worker: WAIT'},
      {'value': '2', 'description': 'worker: second WAIT'},
      {'value': '3', 'description': 'worker: third WAIT'},
      {'value': 'all', 'description': 'All of them'},
    ]);
    await until(() => File('${h.vars['DEN_BIN']}.calls.jsonl').existsSync());
    expect(await command(core, 'stop 1'), 'stopped worker 1');
    await until(() async => '${await rows(core)}' == '[■, ◆, ◇]');
    await until(() => _calls(h).length == 2);
    expect(await command(core, 'stop all'), 'stopped 2 agents');
    expect(await choices(), isEmpty, reason: 'only a run that goes on can stop');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(_data(h, 'user'), hasLength(1));
    expect(_calls(h), hasLength(2), reason: 'the third never started');

    await prompt(core, 'and now?');
    expect(
      _data(h, 'message').last['text'],
      startsWith(
        'These agents ended without a report: '
        'worker 1 (the user stopped it), worker 2 (the user stopped it), worker 3 (the user stopped it).',
      ),
    );
  });

  test('the model hears that a budget nears its end, and can extend it up to three times its size', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'NEAR LOG'}),
        {'text': 'Waiting.'},
        _call('d2', {'extend': 1, 'turns': 9223372036854775807}),
        {'text': 'Go on.'},
        {'text': 'Thanks.'},
      ]);
    final core = await h.core(interactive: true);
    core.send({'type': 'prompt', 'text': 'go'});
    await until(() => h.entries.isNotEmpty && _data(h, 'user').length == 3);
    expect(labels(h), ['go', 'worker 1 nears its turn budget (40/50)', 'worker 1 reported after N s · done']);
    final notice = _data(h, 'user')[1]['text'];
    expect(notice, contains('- bash: step 3\n- bash: step 4\n- bash: step 5\n- bash: step 6\n- bash: step 7\n\n'));
    expect(notice, contains('Half of it works.'));
    expect(_data(h, 'tool_result').last['content'], '[worker 1 now has 150 turns, the most it can get]');
    expect(_data(h, 'user').last['text'], endsWith('The budget is 150.'));
  });

  test('den kills an agent that goes on after its budget, and the report has what it wrote', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'ENDLESS LOG'}),
        {'text': 'Ok.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    final result = _data(h, 'tool_result').single;
    expect(result['is_error'], isTrue);
    expect(result['content'], 'Half of it works.\n[den stopped the agent: it went on after its budget of 50 turns]');
  });

  test('den kills an agent that does nothing, but not one whose command may take longer', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'WAIT'}),
        _call('d2', {'agent': 'worker', 'task': 'SHORT LONG COMMAND'}),
        {'text': 'Ok.'},
      ]);
    h.vars['DEN_AGENTS_STALL_MS'] = '1000';
    await h.cli(['--provider', 'echo', '-p', 'go']);
    final [stalled, patient] = _data(h, 'tool_result');
    expect(stalled['content'], contains('[den stopped the agent: it did nothing for 1 s]'));
    expect(patient, containsPair('content', 'Found it.'));
  });

  test('resume goes on with the same agent, also in a later den', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'ASK me', 'cwd': '..'}),
        {'text': 'Waiting.'},
        {'text': 'Let me think.'},
      ]);
    final core = await h.core(interactive: true);
    core.send({'type': 'prompt', 'text': 'go'});
    await until(() => h.entries.isNotEmpty && _data(h, 'user').length == 2);
    expect(labels(h).last, 'worker 1 reported after N s · question');
    await until(() => _data(h, 'assistant').length == 3);
    final session = '${core.sessions.singleWhere((s) => s['label'] == 'go')['id']}';
    await core.close();

    h.script([
      // The echo provider counts the replies of the session.
      for (var i = 0; i < 3; i++) {'text': 'Old.'},
      _call('d2', {'resume': 1, 'task': 'Take A.'}),
      _call('d3', {'resume': 7, 'task': 'x'}),
      {'text': 'Ok.'},
    ]);
    final (code, _, err) = await h.cli(['--provider', 'echo', '--resume', session, '-p', 'answer it']);
    expect(code, 0, reason: err);
    final [first, second] = _calls(h);
    expect(_flag(second, '--resume'), matches(r'^child-\d+$'));
    expect(_flag(second, '--parent'), isNull);
    expect(_flag(second, '--print'), startsWith('Reply from the main agent: Take A.\n\nYou have a new budget'));
    expect(_flag(second, '--cwd'), _flag(first, '--cwd'));
    expect(_data(h, 'tool_result').skip(1).map((r) => r['content']), ['Found it.', 'no agent run 7']);
  });

  test('a new session stops the agents of the one before', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'WAIT'}),
        {'text': 'Ok.'},
      ]);
    final core = await h.core(interactive: true);
    await prompt(core, 'go');
    expect(await rows(core), ['◆']);
    final started = core.messages.firstWhere((m) => m['type'] == 'session');
    core.send({'type': 'command', 'name': 'new', 'args': ''});
    await started;
    expect(await rows(core), isEmpty);
  });

  test('an agent that ends while den writes its notice still reports, and the next one starts', () async {
    final h = _harness()..options({'parallel': 1});
    h.script([
      _call('d1', {'agent': 'worker', 'task': 'LAST TURNS BIG LOG'}),
      _call('d2', {'agent': 'worker', 'task': 'x'}),
      for (var i = 0; i < 4; i++) {'text': 'Ok.'},
    ]);
    final core = await h.core(interactive: true);
    core.send({'type': 'prompt', 'text': 'go'});
    await until(() => h.entries.isNotEmpty && labels(h).contains('worker 2 reported after N s'));
    expect(labels(h), contains('worker 1 reported after N s'));
  });

  test('after a reload the model hears which agents are gone, once, and their numbers stay taken', () async {
    final h = _harness()..options({'parallel': 1});
    h.script([
      _call('d1', {'agent': 'worker', 'task': 'WAIT'}),
      _call('d2', {'agent': 'worker', 'task': 'second WAIT'}),
      {'text': 'Ok.'},
      _call('d3', {'agent': 'worker', 'task': 'third WAIT'}),
      {'text': 'Ok.'},
      {'text': 'Ok.'},
    ]);
    final core = await h.core(interactive: true);
    List<Object?> notes() => [
      for (final m in _data(h, 'message'))
        if (m['extension'] == 'agents') m['text'],
    ];
    await prompt(core, 'go');
    await until(() => _data(h, 'record').any((r) => '${r['data']}'.contains('child-')));
    final reloaded = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'reload', 'args': ''});
    await reloaded;
    expect(await rows(core), ['■', '■']);

    await prompt(core, 'again');
    expect(notes().single, allOf(contains('worker 1 (den ended it)'), contains('worker 2 (den ended it)')));
    expect(_data(h, 'tool_result').last['content'], '[worker started as run 3]');
    await prompt(core, 'and again');
    expect(notes(), hasLength(1));
  });

  test('a resumed agent hears of its new budget', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'WAIT'}),
        {'text': 'Ok.'},
        _call('d2', {'resume': 1, 'task': 'Go on.'}),
        {'text': 'Ok.'},
        {'text': 'Ok.'},
        {'text': 'Ok.'},
      ]);
    final core = await h.core(interactive: true);
    await prompt(core, 'go');
    await until(() => _data(h, 'record').any((r) => '${r['data']}'.contains('child-')));
    await command(core, 'stop 1');
    await prompt(core, 'resume it');
    await until(() => labels(h).last == 'worker 1 reported after N s');
    expect(
      _flag(_calls(h).last, '--print'),
      startsWith(
        'Reply from the main agent: Go on.\n\nYou have a new budget of 50 turns, and your tools work again.$_rule',
      ),
    );
  });

  test('an agent that never started starts at its resume, with both texts', () async {
    final h = _harness()..options({'parallel': 1});
    h.script([
      _call('d1', {'agent': 'worker', 'task': 'WAIT'}),
      _call('d2', {'agent': 'worker', 'task': 'Where is X?'}),
      {'text': 'Ok.'},
      _call('d3', {'resume': 2, 'task': 'Look in Y too.'}),
      for (var i = 0; i < 3; i++) {'text': 'Ok.'},
    ]);
    final core = await h.core(interactive: true);
    await prompt(core, 'go');
    await command(core, 'stop all');
    await prompt(core, 'do the second');
    await until(() => labels(h).last == 'worker 2 reported after N s');
    expect(_flag(_calls(h).last, '--print'), startsWith('Where is X?\n\nLook in Y too.$_rule'));
  });

  test('an agent that ends while the session changes leaves nothing in the new one', () async {
    final h = _harness()
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'SHORT'}),
        for (var i = 0; i < 4; i++) {'text': 'Ok.'},
      ]);
    // Its handler runs before the one of agents, so the new session is open for a while before agents knows it.
    final slow = h.extension('slow', '''
      local sessions = 0
      den.on("session_start", function()
        sessions = sessions + 1
        if sessions == 2 then den.sleep(4000) end
      end)
    ''');
    final core = await Core.start(
      CoreOptions(
        dataDir: h.dataDir,
        cwd: h.workDir,
        provider: 'echo',
        extensionDirs: [slow, h.tested],
        interactive: true,
        env: h.env,
      ),
    );
    addTearDown(core.close);
    await prompt(core, 'go');
    await until(() => File('${h.vars['DEN_BIN']}.calls.jsonl').existsSync());
    for (final name in ['new', 'reload']) {
      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': name, 'args': ''});
      await done;
    }
    expect(await rows(core), isEmpty);
    expect(core.log.entries.where((e) => e['type'] == 'user'), isEmpty);
  });

  test('/agents turns writes the budget into the file of the agent', () async {
    final h = _harness({'scout': _scout})
      ..script([
        _call('d1', {'agent': 'scout', 'task': 'x'}),
        {'text': 'Ok.'},
      ]);
    final file = File('${h.root.path}/home/.den/agents/scout.md');
    final core = await h.core();
    expect(await command(core, 'turns scout 80'), startsWith('scout gets 80 turns'));
    expect(file.readAsStringSync(), _scout.replaceFirst('thinking: low\n', 'thinking: low\nmaxTurns: 80\n'));
    await command(core, 'turns scout 90');
    expect(file.readAsStringSync(), _scout.replaceFirst('thinking: low\n', 'thinking: low\nmaxTurns: 90\n'));
    file.writeAsStringSync(_scout.replaceAll('\n', '\r\n'));
    await command(core, 'turns scout 70');
    expect(file.readAsStringSync(), contains('thinking: low\r\nmaxTurns: 70\r\n---\r\n'));
    file.writeAsStringSync(_scout.replaceFirst('thinking: low\n', 'maxTurns: >\n  80\nthinking: low\n'));
    await command(core, 'turns scout 60');
    expect(file.readAsStringSync(), _scout.replaceFirst('thinking: low\n', 'maxTurns: 60\nthinking: low\n'));
  });

  test('the option turns extensions off in the agents, but never this one', () async {
    final h = _harness()
      ..options({
        'off': ['hindsight', 'agents', 'agent-messages'],
      })
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'x'}),
        {'text': 'Ok.'},
      ]);
    await h.cli(['--provider', 'echo', '-p', 'go']);
    final args = _calls(h).single;
    expect(
      [
        for (final (i, arg) in args.indexed)
          if (arg == '--disable') args[i + 1],
      ],
      ['hindsight', 'agent-messages'],
    );
  });

  test('/agents lists the runs and then the agents; Enter shows one, Ctrl+X stops a run', () async {
    final h = _harness({'scout': _scout})
      ..script([
        _call('d1', {'agent': 'worker', 'task': 'WAIT here\nfor long'}),
        _call('d2', {'agent': 'worker', 'task': 'FAIL'}),
        _call('d3', {'agent': 'scout', 'task': 'Where is X?'}),
        {'text': 'Waiting.'},
        {'text': 'Thanks.'},
        {'text': 'Thanks.'},
      ]);
    final core = await h.core(interactive: true);
    Future<Map> next(String type, Map<String, Object?> message) async {
      final answer = core.messages.firstWhere((m) => m['type'] == type);
      core.send(message);
      return await answer;
    }

    Future<Map> open() async =>
        (await next('command_end', {'type': 'command', 'name': 'agents', 'args': ''}))['list'] as Map;
    Map byId(Object? list) => {for (final row in (list as Map)['rows'] as List) (row as Map)['id']: row};

    await prompt(core, 'go');
    var list = await open();
    // The fakes of the other two end by themselves.
    while (byId(list)['2']['since'] != null || byId(list)['3']['since'] != null) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      list = await open();
    }
    final rows = byId(list);
    expect(rows.keys, ['1', '2', '3', 'agent:scout', 'agent:worker']);
    expect([for (final row in rows.values) row['group']], ['Runs', 'Runs', 'Runs', 'Agents', 'Agents']);
    expect(rows['1'], containsPair('label', 'worker 1: WAIT here'));
    expect(rows['1'], allOf(containsPair('color', 'info'), contains('since')));
    expect(rows['2']['color'], 'bad');
    expect(rows['2']['values'], [
      {'text': matches(r'^failed after \d+ s$'), 'color': 'bad'},
    ]);
    expect(rows['3']['color'], 'good');
    expect(rows['agent:scout']['label'], 'scout: Looks things up.');
    expect(list['actions'], [
      {'key': 'enter', 'label': 'show'},
      {'key': 'ctrl+x', 'label': 'stop'},
    ]);

    Future<Map> act(String key, String row) =>
        next('list', {'type': 'action', 'command': 'agents', 'key': key, 'row': row});
    expect((await act('enter', '1'))['text'], matches(r'^worker 1 runs for \d+ s\n\nWAIT here\nfor long$'));
    expect((await act('enter', '2'))['text'], allOf(startsWith('worker 2 failed after'), contains('no such model')));
    expect((await act('enter', '3'))['text'], matches(r'^scout 3 reported after \d+ s\n\nFound it\.$'));
    expect((await act('enter', 'agent:scout'))['text'], 'Looks things up.\n\nTurn budget: 50');

    expect((await act('ctrl+x', '3'))['problem'], contains('scout 3 is over already'));
    expect((await act('ctrl+x', 'agent:scout'))['problem'], contains('only a run can stop'));
    final changed = core.messages.firstWhere((m) => m['type'] == 'list_changed' && m['command'] == 'agents');
    final stopped = await act('ctrl+x', '1');
    expect(stopped['text'], isNull, reason: 'the list stays open');
    expect(byId(stopped['list'])['1'], allOf(containsPair('mark', '■'), containsPair('color', 'dim')));
    await changed;
  });

  test('den -p prints the list of /agents', () async {
    final h = _harness();
    expect(await h.cli(['--provider', 'echo', '-p', '/agents']), (
      0,
      'Agents\n  worker: Does any self-contained task, with every tool.\n',
      '',
    ));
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
    expect(log.readAsStringSync(), contains('- one\\n--two'));
  });

  test('a subagent reports its progress, wraps up at its budget and then gets no tool', () async {
    final h = _harness();
    final tool = h.extension('tool', "den.tool({ name = 'look', run = function() return 'seen' end })");
    final budget = File('${h.root.path}/budget.txt')..writeAsStringSync('2');
    h.vars['DEN_SUBAGENT'] = budget.path;
    h.script([
      for (var i = 1; i <= 8; i++)
        {
          'tool_calls': [
            {'id': '$i', 'name': i == 1 ? 'delegate' : 'look', 'input': <String, Object?>{}},
          ],
          'usage': {'input': 1000 * i, 'output': 0},
        },
      {'text': 'Done.'},
    ]);
    final (code, out, err) = await h.cli(['-e', tool, '--provider', 'echo', '-p', 'go']);
    expect((code, out), (0, 'Done.\n'), reason: err);
    final reports = [
      for (final m in RegExp(r'^den: agents/progress: (.*)$', multiLine: true).allMatches(err))
        jsonDecode(m[1]!) as Map,
    ];
    expect(reports.map((r) => r['turn']).toSet(), {1, 2, 3, 4, 5, 6, 7, 8, 9});
    expect(reports.where((r) => r['turn'] == 2).last['used'], 2000);
    expect(reports.first['session'], isNotEmpty);
    expect(
      _data(h, 'message').where((m) => m['extension'] == 'agents').single['text'],
      startsWith('Your turn budget of 2 turns is used up.'),
    );
    expect(_data(h, 'tool_result').map((r) => r['content']), [
      'unknown tool "delegate"',
      for (var i = 2; i <= 7; i++) 'seen',
      startsWith('blocked: the turn budget is used up'),
    ]);
  });

  test('a subagent whose budget grows after its wrap-up goes on, and wraps up at the new one', () async {
    final h = _harness();
    final budget = File('${h.root.path}/budget.txt')..writeAsStringSync('1');
    final tool = h.extension(
      'tool',
      '''
      den.tool({ name = "raise", run = function() den.fs.write("${budget.path.replaceAll(r'\', '/')}", "3") end })
    ''',
      capabilities: ['fs'],
    );
    h.vars['DEN_SUBAGENT'] = budget.path;
    Map<String, Object?> raise(int i) => {
      'tool_calls': [
        {'id': '$i', 'name': 'raise', 'input': <String, Object?>{}},
      ],
    };
    h.script([
      {
        'tool_calls': [
          {'id': '0', 'name': 'none', 'input': <String, Object?>{}},
        ],
      },
      raise(1),
      raise(2),
      {'text': 'Done.'},
    ]);
    await h.cli(['-e', tool, '--provider', 'echo', '-p', 'go']);
    expect(_data(h, 'message').where((m) => m['extension'] == 'agents').map((m) => m['text']), [
      startsWith('Your turn budget of 1 turns is used up.'),
      startsWith('Your turn budget is now 3 turns'),
      startsWith('Your turn budget of 3 turns is used up.'),
    ]);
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
    final subagent = sessions.singleWhere((s) => '${s['label']}'.startsWith('Where is X?'));
    expect(subagent, containsPair('parent', parent['id']));
    expect(subagent, containsPair('kind', 'subagent'));
  });
}
