// A fake `uvx` for the daemon tests of hindsight: appends its arguments as one line to `uvx.log`, in the
// directory above its own. `<exe>.wait` holds the milliseconds that it runs, if any.
import 'dart:io';

Future<void> main(List<String> args) async {
  final root = File(Platform.resolvedExecutable).parent.parent;
  File('${root.path}/uvx.log').writeAsStringSync('${args.join(' ')}\n', mode: FileMode.append);
  final wait = File('${Platform.resolvedExecutable}.wait');
  if (wait.existsSync()) await Future<void>.delayed(Duration(milliseconds: int.parse(wait.readAsStringSync())));
}
