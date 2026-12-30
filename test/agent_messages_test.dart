// The extension does nothing on Windows, where the Herdr GUI does not run.
@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/fake_herdr_core.dart';
import 'support/harness.dart';

late String _fakeExe;

void main() {
  setUpAll(() async => _fakeExe = await compileFake('fake_herdr'));

  /// Three other agents and a shell next to den, which is t1.
  File agents(Harness h) {
    final calls = fakeHerdrCore(h, _fakeExe);
    final exe = h.vars['DEN_HERDR_CORE_BIN']!;
    Map<String, Object?> terminal(String address, String agent, String where, String? status) => {
      'address': address,
      'agent': agent,
      'where': where,
      'status': status,
      'cwd': '/p/${where.split(' ').first}',
    };
    File('$exe.reply.ls').writeAsStringSync(
      jsonEncode({
        'terminals': [
          terminal('t1', 'den', 'den / 1', 'working'),
          terminal('t7', 'pi', 'Settings / 1', 'idle'),
          terminal('t8', 'claude', 'Settings / 2', 'working'),
          terminal('t9', 'zsh', 'shop / 1', null),
        ],
      }),
    );
    File('$exe.reply.get-t7').writeAsStringSync(
      jsonEncode({
        'status': {'msg': 'Fix the bar'},
        'labels': {'settings.pi-resume': '{"session":"01a27374-1d3a"}'},
      }),
    );
    File('$exe.reply.send').writeAsStringSync('{"sent":true}');
    return calls;
  }

  Map<String, Object?> call(String id, Map<String, Object?> input) => {
    'tool_calls': [
      {'id': id, 'name': 'message_agent', 'input': input},
    ],
  };

  List<Map> data(Harness h, String type) => [
    for (final e in h.entries)
      if (e['type'] == type) e['data'] as Map,
  ];

  List<List<Object?>> sends(File calls) => [
    for (final line in calls.readAsLinesSync())
      if ((jsonDecode(line) as Map)['args'] case ['send', ...final rest]) rest,
  ];

  test('lists the other agents; sends only to one between turns, in the format of pi', () async {
    final h = Harness.create('agent-messages');
    final calls = agents(h);
    h.script([
      call('m1', {'action': 'list'}),
      call('m2', {'action': 'send', 'target': '01a27374', 'message': 'hi\nthere'}),
      call('m3', {'action': 'send', 'target': 't8', 'message': 'hi'}),
      call('m4', {'action': 'send', 'target': 'settings', 'message': 'hi'}),
      call('m5', {'action': 'send', 'target': 'T1', 'message': 'hi'}),
      call('m6', {'action': 'send', 'target': 't7', 'message': 'hi', 'reply': true}),
      {'text': 'Ok.'},
    ]);
    final core = await h.core(interactive: true);
    await prompt(core, 'go');

    final results = [for (final r in data(h, 'tool_result')) '${r['content']}'];
    expect(
      results[0],
      't7  pi  Settings / 1  [idle]  Fix the bar  session 01a27374-1d3a\nt8  claude  Settings / 2  [working]  ',
    );
    expect(results[1], startsWith('Sent to t7'));
    expect(results[2], contains('t8 is working'));
    expect(results[3], contains('matches several agents'));
    expect(results[4], contains('your own terminal'));
    expect(results[5], contains('last messaged you (none yet)'));
    expect(sends(calls).single, [
      't7',
      '[agent message from t1, work (session ${core.info['id']}). Reply only if useful: message_agent send, '
          'target "t1", reply true.]\nhi\nthere',
      '--json',
    ]);
  });

  test('an incoming message is no prompt of the user, and its sender gets a reply also while busy', () async {
    final h = Harness.create('agent-messages');
    final calls = agents(h);
    h.script([
      call('m1', {'action': 'send', 'target': 't8', 'message': 'done', 'reply': true}),
      {'text': 'Ok.'},
      {'text': 'Ok.'},
      {'text': 'Ok.'},
    ]);
    final core = await h.core(interactive: true);
    const wire =
        '[agent message from t8, Settings (session 01a2). Reply only if useful: message_agent send, '
        'target "t8", reply true.]\nCheck [this].';
    final seen = await prompt(core, '<hc from="t8">$wire</hc>');

    final told = seen.singleWhere((m) => m['type'] == 'prompt');
    expect(told, allOf(containsPair('from', 'agent-messages'), containsPair('received', true)));
    expect(told['notes'], ['message from t8 · Settings']);
    expect(told['text'], allOf(contains('not from your user'), endsWith('\n\nCheck [this].')));
    expect(sends(calls).single.first, 't8');

    // Claude Code has no such tool; it runs `hc send` itself.
    await prompt(core, '<hc from="t7 review">Two bugs.</hc>');
    expect(data(h, 'user').last['notes'], ['message from t7 · review']);
    expect(data(h, 'user').last['text'], endsWith('\n\nTwo bugs.'));

    await prompt(core, '<hc>t9 build exited (exit 1).</hc>');
    expect(data(h, 'user').last['notes'], ['note from herdr-core']);
  });
}
