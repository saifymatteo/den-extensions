import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// A model that reads 30 files in one turn, each worth 100 tokens of a context of 1000. It writes a checkpoint when
/// asked, unless [deaf]. It fails when den asks it for a summary, or when its context is full.
String _model({bool deaf = false}) =>
    '''
  local n, asked = 0, 0
  den.tool({ name = "load", description = "Reads.", run = function(input) return input.path .. (" word"):rep(80) end })
  den.provider({ name = "model", context_window = 1000, stream = function(request, emit)
    if request.purpose == "compact" then error("asked for a summary", 0) end
    local size = 0
    for _, message in ipairs(request.messages) do size = size + #den.json.encode(message) end
    if size / 4 > 1500 then error("the context is full", 0) end
    local last = request.messages[#request.messages]
    local block = last.content[#last.content]
    den.ui.status("first", request.messages[1].content[1].text)
    if block.extension == "checkpact" then
      asked = asked + 1
      if ${!deaf} then
        emit({ type = "tool_call", id = "c" .. n, name = "checkpoint", input = {
          goal = "Read all", state = "Read " .. n .. " files", decisions = { "Decision " .. asked }, next = { "File " .. n + 1 } } })
        return
      end
    end
    if n == 30 then return emit({ type = "text", text = "Read all 30." }) end
    n = n + 1
    emit({ type = "text", text = "File " .. n })
    emit({ type = "tool_call", id = "r" .. n, name = "load", input = { path = "file" .. n } })
  end })
''';

Future<Core> _start(Harness h, {bool deaf = false}) => h.core(
  provider: 'model',
  extensions: [h.extension('model', _model(deaf: deaf))],
);

List<String> _errors(List<Map<String, Object?>> seen) => [
  for (final m in seen)
    if (m['type'] == 'error') '${m['message']}',
];

List<String> _summaries(Harness h) => [
  for (final e in h.entries)
    if (e['type'] == 'compact') '${(e['data'] as Map)['summary']}',
];

/// A session whose user is away after one prompt. A minute of checkpact takes 2 ms here, and its request may come
/// [late] ms after its time. Returns the labels of the prompts that checkpact sent.
Future<List<String>> _away({
  String provider = 'openai',
  int used = 50000,
  bool interactive = true,
  bool deaf = false,
  int late = 100000,
  bool compact = false,
  Map<String, Object?> options = const {},
}) async {
  final h = Harness.create(
    'checkpact',
    patch: (source) {
      const minute = 'local MINUTE = 60 * 1000', maxLate = 'local MAX_LATE = 5 * MINUTE';
      expect(source, allOf(contains(minute), contains(maxLate)));
      return source.replaceFirst(minute, 'local MINUTE = 2').replaceFirst(maxLate, 'local MAX_LATE = $late');
    },
  );
  h.options(options);
  final model = h.extension('model', '''
    den.provider({ name = "$provider", context_window = 200000, stream = function(request, emit)
      local last = request.messages[#request.messages].content[1]
      emit({ type = "usage", input = $used, output = 1 })
      if ${!deaf} and last.text and last.text:find("the user is away", 1, true) then
        return emit({ type = "tool_call", id = "c", name = "checkpoint", input = { goal = "g", state = "s", next = {} } })
      end
      emit({ type = "text", text = "ok" })
    end })
  ''');
  final core = await h.core(provider: provider, extensions: [model], interactive: interactive);
  final labels = <String>[];
  core.messages.listen((m) {
    if (m['type'] == 'prompt' && m['from'] == 'checkpact') labels.add('${m['label']}');
  });
  expect(_errors(await prompt(core, 'Plan?')), isEmpty);
  if (compact) {
    // The last turn stays, and is large enough to ask for a checkpoint.
    expect(_errors(await prompt(core, 'word ' * 40000)), isEmpty);
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await done;
    expect(_summaries(h), hasLength(1));
  }
  // Time for several requests, if there were more than one.
  await Future<void>.delayed(const Duration(milliseconds: 1000));
  return labels;
}

void main() {
  test('asks for a checkpoint once when the user is away', () async {
    final asked = ['checkpact asks for a checkpoint, because you are away'];
    expect(await _away(), asked);
    expect(await _away(deaf: true), asked);
    expect(
      await _away(
        provider: 'mine',
        options: {
          'idle_ask': {'mine': 30},
        },
      ),
      asked,
    );
  });

  test('does not ask when the user is away and a checkpoint is no gain', () async {
    expect(await _away(provider: 'other'), isEmpty, reason: 'a provider that is not in the setting');
    expect(await _away(used: 20000), isEmpty, reason: 'a small context');
    expect(await _away(interactive: false), isEmpty, reason: 'den -p');
    expect(await _away(late: -1000), isEmpty, reason: 'the cache is gone');
    expect(await _away(compact: true), isEmpty, reason: 'the user typed /compact');
    expect(
      await _away(
        options: {
          'idle_ask': {'openai': 0},
        },
      ),
      isEmpty,
      reason: 'turned off',
    );
    expect(await _away(options: {'idle_ask': <String, int>{}}), isEmpty, reason: 'no number');
  });

  test('/checkpoint, and /compact in the resumed session, keep the work and the last reply to the user', () async {
    final h = Harness.create('checkpact');
    final model = h.extension('model', '''
      den.provider({ name = "model", context_window = 100000, stream = function(request, emit)
        local last = request.messages[#request.messages].content[1]
        if last.type == "tool_result" then return emit({ type = "text", text = "Checkpoint saved." }) end
        if last.text == "Plan?" then return emit({ type = "text", text = "Shall I do A or B?" }) end
        emit({ type = "tool_call", id = "c", name = "checkpoint", input = { goal = "A green build", state = "s", next = {} } })
      end })
    ''');
    final first = await h.core(provider: 'model', extensions: [model]);
    await prompt(first, 'Plan?');
    final asked = first.messages.firstWhere((m) => m['type'] == 'turn_end');
    first.send({'type': 'command', 'name': 'checkpoint', 'args': ''});
    expect((await asked)['text'], 'Checkpoint saved.');
    await first.close();

    final log = Directory('${h.dataDir}/sessions').listSync().whereType<File>().single;
    final core = await h.core(provider: 'model', extensions: [model], resume: log.path);
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await done;

    final summary = _summaries(h).single;
    expect(summary, contains('## Your checkpoint: goal\n\nA green build'));
    expect(summary, contains('## Your reply before the current prompt\n\nShall I do A or B?'));
    expect(summary, isNot(contains('## The current prompt')));
    expect(summary, isNot(contains('automatic message')));
  });

  test('a turn of many times the context ends, and each summary has the prompt and all decisions', () async {
    final h = Harness.create('checkpact');
    final core = await _start(h);
    final seen = await prompt(core, 'Read the 30 files');

    expect(_errors(seen), isEmpty);
    expect(seen.last['text'], 'Read all 30.');
    final summaries = _summaries(h);
    expect(summaries.length, greaterThan(2));
    // The user sees each request for a checkpoint.
    expect([
      for (final m in seen)
        if (m['type'] == 'prompt' && m['from'] == 'checkpact') m['label'],
    ], allOf(hasLength(greaterThan(2)), everyElement(startsWith('checkpact asks for a checkpoint: '))));
    for (final (i, summary) in summaries.indexed) {
      expect(summary, startsWith('[checkpact ${i + 1}]'));
      expect(summary, contains('## The current prompt\n\nRead the 30 files'));
      for (var d = 1; d <= i + 1; d++) {
        expect(summary, contains('- Decision $d'));
      }
    }
  });

  test('a model that writes no checkpoint still ends the turn', () async {
    final h = Harness.create('checkpact');
    final core = await _start(h, deaf: true);
    final seen = await prompt(core, 'Read the 30 files');

    expect(_errors(seen), isEmpty);
    expect(seen.last['text'], 'Read all 30.');
    expect(_summaries(h).last, contains('## The current prompt\n\nRead the 30 files'));
  });

  test('recall finds and opens what a compaction took away', () async {
    final h = Harness.create('checkpact');
    final ext = h.extension('asker', '''
      local id
      den.provider({ name = "asker", context_window = 100000, stream = function(request, emit)
        local last = request.messages[#request.messages].content[1]
        if last.text == "the zebra is 42" then return emit({ type = "text", text = "Noted." }) end
        if last.text == "find" then
          return emit({ type = "tool_call", id = "1", name = "recall", input = { query = "ZEBRA is" } })
        end
        if last.id == "1" then
          return emit({ type = "tool_call", id = "2", name = "recall", input = { id = last.content:match("%[(%x+)%]") } })
        end
        emit({ type = "text", text = last.content or "ok" })
      end })
    ''');
    final core = await h.core(provider: 'asker', extensions: [ext]);
    await prompt(core, 'the zebra is 42');
    await prompt(core, 'more');
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await done;
    expect(_summaries(h), hasLength(1));

    final seen = await prompt(core, 'find');

    expect(_errors(seen), isEmpty);
    expect(seen.last['text'], matches(RegExp(r'^\[\w+\] user:\nthe zebra is 42$')));
  });

  test('a session that goes on keeps what the earlier compaction knew', () async {
    final h = Harness.create('checkpact');
    final first = await _start(h);
    await prompt(first, 'Read the 30 files');
    await first.close();
    final log = Directory('${h.dataDir}/sessions').listSync().whereType<File>().single;
    final core = await h.core(provider: 'model', extensions: [h.extension('model', _model())], resume: log.path);
    final before = _summaries(h).length;
    final seen = await prompt(core, 'Read them again');

    expect(_errors(seen), isEmpty);
    expect(seen.last['text'], 'Read all 30.');
    expect(_summaries(h).length, greaterThan(before));
    expect(_summaries(h).last, allOf(contains('- Decision 1'), contains('- Read the 30 files')));
    expect(jsonEncode(h.entries), isNot(contains('## Earlier summary')));
  });
}
