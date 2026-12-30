import 'dart:convert';
import 'dart:io';

import 'harness.dart';

/// Puts [fake], a compiled fake_herdr.dart, into [h] as the herdr-core whose terminal t1 has [labels]. The default is
/// a terminal in a tab of the GUI. Returns the file of its calls.
File fakeHerdrCore(Harness h, String fake, {Map<String, String>? labels}) {
  labels ??= const {'herdr.space': 's', 'herdr.tab': 't'};
  final exe = '${h.root.path}/herdr-core';
  // Later calls only change the labels. On Linux, a start right after a copy can fail with
  // "Text file busy", because a process that another test starts still holds the copy open.
  if (!File(exe).existsSync()) File(fake).copySync(exe);
  File('$exe.reply').writeAsStringSync(jsonEncode({'keep': true, 'labels': labels}));
  h.vars.addAll({
    'HC_TERMINAL_ID': 't1',
    'HC_TERMINAL_SOCKET': '/x.sock',
    'HC_SCOPE': 'scope-1',
    'DEN_HERDR_CORE_BIN': exe,
  });
  return File('$exe.calls.jsonl');
}
