// A short copy of `test/support/harness.dart` of den: a package cannot import the tests of its dependency.
// It uses only `package:den/den.dart`, and loads the extension under test from this checkout.
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

/// Deletes [dir]. On Windows a child process that just ended can still hold a file for a moment, so a failed
/// delete runs again for about 5 s; then its error counts.
Future<void> deleteTemp(Directory dir) async {
  for (var retries = 50; ; retries--) {
    try {
      dir.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      if (retries == 0) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }
}

/// Compiles `test/support/<name>.dart` and returns the program. Call it in `setUpAll`.
Future<String> compileFake(String name) async {
  final dir = Directory.systemTemp.createTempSync('den_$name');
  addTearDown(() => deleteTemp(dir));
  final exe = '${dir.path}/$name${Platform.isWindows ? '.exe' : ''}';
  final built = await Process.run(Platform.resolvedExecutable, [
    'compile', 'exe', 'test/support/$name.dart', '-o', exe, //
  ]);
  if (built.exitCode != 0) throw StateError('cannot compile $name: ${built.stderr}');
  return exe;
}

/// A temporary den setup: data dir, working dir and an echo script.
class Harness {
  final Directory root;

  /// The directory of the extension under test, in this checkout.
  final String tested;
  Harness._(this.root, this.tested);

  /// A den with [extension] of this repository. With [patch], a copy of it, whose `init.lua` is what [patch] returns.
  static Harness create(String extension, {String Function(String source)? patch}) {
    final root = Directory.systemTemp.createTempSync('den_test_');
    addTearDown(() => deleteTemp(root));
    Directory('${root.path}/data').createSync();
    Directory('${root.path}/work').createSync();
    final source = '${Directory.current.path}/$extension';
    if (patch == null) return Harness._(root, source);
    final copy = Directory('${root.path}/tested/$extension')..createSync(recursive: true);
    for (final file in Directory(source).listSync().whereType<File>()) {
      file.copySync('${copy.path}/${file.uri.pathSegments.last}');
    }
    final init = File('${copy.path}/init.lua');
    init.writeAsStringSync(patch(init.readAsStringSync()));
    return Harness._(root, copy.path);
  }

  String get dataDir => '${root.path}/data';
  String get workDir => '${root.path}/work';
  String get scriptPath => '${root.path}/script.json';

  /// Writes the replies the echo provider plays back, one per model call.
  void script(List<Map<String, Object?>> replies) => File(scriptPath).writeAsStringSync(jsonEncode(replies));

  /// Writes a file in the working directory.
  void file(String name, String content) => File('$workDir/$name').writeAsStringSync(content);

  /// Sets the [options] of the extension under test, as `/settings` does.
  void options(Map<String, Object?> options) => File('$dataDir/settings.json').writeAsStringSync(
    jsonEncode({
      'options': {tested.split('/').last: options},
    }),
  );

  /// Writes an extra extension and returns its directory.
  String extension(String name, String source, {List<String> capabilities = const []}) {
    final dir = Directory('${root.path}/ext/$name')..createSync(recursive: true);
    File('${dir.path}/extension.json').writeAsStringSync(jsonEncode({'name': name, 'capabilities': capabilities}));
    File('${dir.path}/init.lua').writeAsStringSync(source);
    return dir.path;
  }

  /// Extra variables for den.env, on top of DEN_ECHO_SCRIPT.
  final vars = <String, String>{};

  /// TMPDIR keeps the temp files of extensions inside the test root.
  /// DEN_CLAUDE_BIN points to no file, so a model list never starts a real `claude`.
  Map<String, String> get env => {
    'DEN_ECHO_SCRIPT': scriptPath,
    'TMPDIR': root.path,
    'DEN_CLAUDE_BIN': '${root.path}/no-claude',
    ...vars,
  };

  /// Runs the CLI in process and returns (exit code, stdout, stderr).
  Future<(int, String, String)> cli(List<String> args) async {
    final out = StringBuffer();
    final err = StringBuffer();
    final code = await runCli(
      ['--data-dir', dataDir, '--cwd', workDir, '-e', tested, ...args],
      env: env,
      out: out,
      err: err,
    );
    return (code, out.toString(), err.toString());
  }

  /// Starts a core. [extensions] load after the one under test; [env] adds to [Harness.env].
  /// Each message of the core must fit the client protocol.
  Future<Core> core({
    List<String> extensions = const [],
    String provider = 'echo',
    Map<String, String> env = const {},
    String? resume,
    bool interactive = false,
    String? dataDir,
  }) async {
    final core = await Core.start(
      CoreOptions(
        dataDir: dataDir ?? this.dataDir,
        cwd: workDir,
        provider: provider,
        resume: resume,
        extensionDirs: [tested, ...extensions],
        interactive: interactive,
        env: {...this.env, ...env},
      ),
    );
    addTearDown(core.close);
    core.messages.listen((m) => expect(coreMessageProblem(m), isNull, reason: 'the client protocol'));
    return core;
  }

  /// The entries of the single session log in the data dir.
  List<Map<String, Object?>> get entries => [
    for (final line in Directory('$dataDir/sessions').listSync().whereType<File>().single.readAsLinesSync())
      jsonDecode(line) as Map<String, Object?>,
  ];
}

/// Sends one prompt and returns the core messages up to `turn_end`.
Future<List<Map<String, Object?>>> prompt(Core core, String text) async {
  final seen = <Map<String, Object?>>[];
  final done = core.messages.firstWhere((m) {
    seen.add(m);
    return m['type'] == 'turn_end';
  });
  core.send({'type': 'prompt', 'text': text});
  await done;
  return seen;
}
