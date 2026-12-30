// A fake `den` for the tests of agents and session-rename: appends its args as one JSON line to
// `<exe>.calls.jsonl`, and answers by what the prompt says.
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  File('${Platform.resolvedExecutable}.calls.jsonl').writeAsStringSync('${jsonEncode(args)}\n', mode: FileMode.append);
  final prompt = args.last;
  stderr.writeln('den: some-status: ready');
  if (prompt.contains('WAIT')) await Future<void>.delayed(const Duration(seconds: 60));
  if (prompt.contains('FAIL')) {
    stderr.writeln('den: no such model');
    exitCode = 1;
    return;
  }
  stdout.writeln('Found it.');
}
