// A fake `den` for the tests of agents and session-rename: appends its args as one JSON line to
// `<exe>.calls.jsonl`, and answers by what the prompt says.
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  File('${Platform.resolvedExecutable}.calls.jsonl').writeAsStringSync('${jsonEncode(args)}\n', mode: FileMode.append);
  final prompt = args.last;
  String? flag(String name) => args.contains(name) ? args[args.indexOf(name) + 1] : null;
  final budget = Platform.environment['DEN_SUBAGENT'];
  final session = flag('--resume') ?? 'child-$pid';

  var count = 0;
  // What child.lua of agents sends.
  void progress(int turn, {int wait = 0}) {
    if (budget == null) return;
    final state = {
      'count': ++count, 'session': session, 'turn': turn, 'used': 120000, 'limit': 200000, 'wait': wait, //
    };
    stderr.writeln('den: agents/progress: ${jsonEncode(state)}');
  }

  stderr.writeln('den: some-status: ready');
  if (prompt.contains('LOG')) {
    final log = File('${flag('--session-dir')}/$session.jsonl')..createSync(recursive: true);
    final entries = [
      for (var i = 1; i <= 7; i++)
        {
          'id': '$i',
          'type': 'tool_call',
          'data': {
            'id': '$i',
            'name': 'bash',
            'input': {'command': 'step $i'},
          },
        },
      {
        'id': '8',
        'type': 'assistant',
        'data': {'text': 'Half of it works.'},
      },
      {
        'id': '9',
        'type': 'assistant',
        'data': {'text': ''},
      },
    ];
    // A long session takes the reader some time.
    if (prompt.contains('BIG')) log.writeAsStringSync('${jsonEncode({'type': 'user', 'data': 'x' * 8000000})}\n');
    log.writeAsStringSync(mode: FileMode.append, entries.map((e) => '${jsonEncode(e)}\n').join());
  }
  progress(3, wait: prompt.contains('LONG COMMAND') ? 60000 : 0);
  if (prompt.contains('LAST TURNS')) progress(41);
  if (prompt.contains('NEAR')) {
    progress(41);
    // Goes on until somebody extends its budget.
    int? raised;
    // The file is empty for a moment while den writes it.
    while ((raised = int.tryParse(File(budget!).readAsStringSync())) == null || raised == 50) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    stdout.writeln('done\nThe budget is $raised.');
    return;
  }
  if (prompt.contains('ENDLESS')) progress(61);
  if (prompt.contains('SHORT')) await Future<void>.delayed(const Duration(seconds: 2));
  if (prompt.contains('WAIT') || prompt.contains('ENDLESS')) await Future<void>.delayed(const Duration(seconds: 60));
  if (prompt.contains('FAIL')) {
    stderr.writeln('den: no such model');
    exitCode = 1;
    return;
  }
  stdout.writeln(prompt.contains('ASK') ? '**question**\nA or B?' : 'Found it.');
}
