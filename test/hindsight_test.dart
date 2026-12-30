import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'support/fake_http.dart';
import 'support/harness.dart';

/// A provider that answers with the text blocks of the last user message: the prompt, then what extensions added.
const _promptMirror = r'''
  den.provider({ name = "mirror", context_window = 1000000, stream = function(request, emit)
    assert(not request.system:find("hindsight", 1, true), "memory is in the system prompt")
    local texts = {}
    for _, block in ipairs(request.messages[#request.messages].content) do texts[#texts + 1] = block.text end
    emit({ type = "text", text = table.concat(texts, "\n\n") })
  end })
''';

/// No auto-inject, so the only calls are the roster and the tool's own.
const _quiet = {'autoInject': 'none'};

const _bankPath = '/v1/default/banks/coding-agent%3A%3Amyproj';

/// Writes `$home/.hindsight/coding-agent.json` with [config] and makes the
/// work dir a git worktree of `myproj`. Returns the env for the core.
Map<String, String> hindsightHome(Harness h, Map<String, Object?> config) {
  final home = '${h.root.path}/home';
  File('$home/.hindsight/coding-agent.json')
    ..createSync(recursive: true)
    ..writeAsStringSync(jsonEncode(config));
  h.file('.git', 'gitdir: ${h.root.path}/myproj/.git/worktrees/work\n');
  return {'HOME': home};
}

Map<String, Object?> selfHosted(FakeHttp server, [Map<String, Object?> extra = const {}]) => {
  'serverMode': 'self-hosted',
  'apiUrl': '${server.url}/',
  'apiToken': 'secret-token',
  ...extra,
};

void main() {
  Map<String, Answer> pagesRoutes({Duration delay = Duration.zero}) => {
    '$_bankPath/pages/search': answer({
      'results': [
        {
          'id': 'kp-1',
          'name': 'Conventions',
          'source_query': 'How are things done?',
          'snippet': 'Tests use\n fake servers.',
          'score': 1,
        },
        {'id': 'kp-2', 'name': 'Empty', 'snippet': ''},
      ],
    }, delay: delay),
    '$_bankPath/pages/tree': answer({
      'roots': [
        {
          'kind': 'folder',
          'id': 'f1',
          'name': 'Docs',
          'children': [
            {'kind': 'page', 'id': 'kp-1', 'name': 'Conventions'},
          ],
        },
        {'kind': 'page', 'id': 'kp-2', 'name': 'Empty'},
      ],
    }),
  };

  Future<List<Map<String, dynamic>>> turns(Harness h, Map<String, String> env, List<String> prompts) async {
    final core = await h.core(extensions: [h.extension('mirror', _promptMirror)], provider: 'mirror', env: env);
    final replies = <Map<String, dynamic>>[];
    for (final p in prompts) {
      replies.add((await prompt(core, p)).last);
    }
    return replies;
  }

  test('pages mode: turn 1 searches, reads the roster and injects; later turns make no call and add nothing', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 0}));

    final seen = await turns(h, env, ['how are tests written?', 'and again', 'third']);

    final paths = server.received.map((r) => Uri.parse(r.path).path).where((p) => !p.endsWith('/documents')).toList();
    expect(paths, ['$_bankPath/pages/search', '$_bankPath/pages/tree']);
    final search = server.received.firstWhere((r) => r.path.contains('/pages/search'));
    expect(search.method, 'GET');
    expect(search.headers['authorization'], 'Bearer secret-token');
    expect(Uri.parse(search.path).queryParameters, {'q': 'how are tests written?', 'limit': '10'});
    final system = seen.first['text'] as String;
    expect(system, contains('<hindsight_pages>'));
    expect(system, contains('2 pages cover this project'));
    expect(system, contains('<hindsight_memory>'));
    expect(
      system,
      contains(
        '(These pages matched the goal by search. Read one with hindsight_read_page(<id>) if it looks relevant.)',
      ),
    );
    expect(system, contains('- Conventions (kp-1): Tests use fake servers.\n- Empty (kp-2)\n</hindsight_memory>'));
    expect(system, startsWith('how are tests written?\n\n'));
    expect([seen[1]['text'], seen[2]['text']], ['and again', 'third']);
  });

  test('the roster refreshes at the cadence: a tree call and the short line, nothing else', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 3}));

    final seen = await turns(h, env, ['one', 'two', 'three', 'four']);

    final paths = server.received
        .map((r) => Uri.parse(r.path).path)
        .where((p) => !p.endsWith('/memories') && !p.endsWith('/documents'))
        .toList();
    expect(paths, ['$_bankPath/pages/search', '$_bankPath/pages/tree', '$_bankPath/pages/tree']);
    expect(seen[1]['text'], 'two');
    expect(seen[0]['text'], isNot(contains('<hindsight_page_refresh>')));
    expect(
      seen[2]['text'],
      contains(
        '<hindsight_page_refresh>\n2 Hindsight pages cover this project: search them (hindsight_search_pages) before bugs, tests, new work and commits, and credit any hit you use.\n</hindsight_page_refresh>',
      ),
    );
    expect(seen[3]['text'], 'four');
  });

  test('retry rule: an error is tried 2 times in all, then the call stops', () async {
    final server = await FakeHttp.start({
      '$_bankPath/pages/search': answer('boom', status: 500),
      '$_bankPath/pages/tree': answer({'roots': []}),
    });
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 0}));

    await turns(h, env, ['a', 'b', 'c', 'd']);

    expect(server.received.where((r) => r.path.contains('/pages/search')), hasLength(2));
  });

  test('retry rule: an empty result is tried 5 times in all', () async {
    final server = await FakeHttp.start({
      '$_bankPath/pages/search': answer({'results': []}),
      '$_bankPath/pages/tree': answer({'roots': []}),
    });
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 0}));

    final seen = await turns(h, env, ['a', 'b', 'c', 'd', 'e', 'f', 'g']);

    expect(server.received.where((r) => r.path.contains('/pages/search')), hasLength(5));
    expect(seen.first['text'], contains('No pages yet'));
    for (final reply in seen) {
      expect(reply['text'], isNot(contains('<hindsight_memory>')));
    }
  });

  test('recall mode: one recall call, observation lines, then nothing more', () async {
    final server = await FakeHttp.start({
      '$_bankPath/memories/recall': answer({
        'results': [
          {'text': 'den uses Lua extensions.'},
          {'text': 'Tests use fake servers.', 'proof_count': 2},
        ],
      }),
      '$_bankPath/pages/tree': answer({'roots': []}),
    });
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'recall', 'pageRefreshEveryTurns': 0}));

    final seen = await turns(h, env, ['how are tests written?', 'again']);

    final system = seen.first['text'] as String;
    expect(system, contains('(These memories were recalled from the bank for the goal, unsynthesized.)'));
    expect(system, contains('- den uses Lua extensions.\n- Tests use fake servers. (sources: 2)\n</hindsight_memory>'));
    expect(seen[1]['text'], 'again');
    final recalls = server.received.where((r) => r.path.endsWith('/memories/recall')).toList();
    expect(recalls, hasLength(1));
    expect(jsonDecode(recalls.single.body), containsPair('query', 'how are tests written?'));
  });

  test('reflect mode: one reflect call with budget low; on a 5xx it falls back to the pages search', () async {
    final server = await FakeHttp.start({'$_bankPath/reflect': answer('down', status: 503), ...pagesRoutes()});
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'pageRefreshEveryTurns': 0}));

    final seen = await turns(h, env, ['why?', 'and?']);

    final reflect = server.received.firstWhere((r) => r.path.endsWith('/reflect'));
    expect(jsonDecode(reflect.body), containsPair('budget', 'low'));
    expect(
      seen.first['text'],
      contains("(Hindsight's synthesis was unavailable this turn; these pages matched the goal by search."),
    );
    expect(seen[1]['text'], 'and?');
  });

  test('den -p prints a failed recall to stderr', () async {
    final server = await FakeHttp.start();
    final h = Harness.create('hindsight')
      ..script([
        {'text': 'Done.'},
      ]);
    h.vars.addAll(hindsightHome(h, selfHosted(server, {'autoInject': 'recall'})));

    final (code, out, err) = await h.cli(['--provider', 'echo', '-p', 'hi']);

    expect((code, out), (0, 'Done.\n'));
    expect(err, contains('den: hindsight: ● Hindsight · recall failed: HTTP 404'));
  });

  test('none mode: no inject call, the guide still goes in', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'none', 'pageRefreshEveryTurns': 0}));

    final seen = await turns(h, env, ['hello']);

    expect(server.received.map((r) => Uri.parse(r.path).path), ['$_bankPath/pages/tree']);
    expect(seen.single['text'], allOf(contains('<hindsight_pages>'), isNot(contains('<hindsight_memory>'))));
  });

  test('a slow search (over 5 s) is cut at injectTimeoutMs and the turn goes on', () async {
    final server = await FakeHttp.start(pagesRoutes(delay: const Duration(milliseconds: 1500)));
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'injectTimeoutMs': 300}));

    final seen = await turns(h, env, ['anything']);

    expect(seen.single['text'], isNot(contains('<hindsight_memory>')));
  });

  test('writeTools false: no write tools, no correction line', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'writeTools': false}));

    final seen = await turns(h, env, ['hi']);

    final system = seen.single['text'] as String;
    expect(system, isNot(contains('hindsight_ingest_document')));
    expect(system, isNot(contains('hindsight_capture_initiative')));
    expect(system, contains('Never attribute memory that did not contribute.\n\n(These pages'));
  });

  test('stop retains the session as one async document with the session id', () async {
    final server = await FakeHttp.start({
      '$_bankPath/memories': answer({'operation_id': 'op1'}),
    });
    final h = Harness.create('hindsight')
      ..script([
        {'text': 'Use fake servers.'},
      ]);
    final core = await h.core(env: hindsightHome(h, selfHosted(server)));

    await prompt(core, 'how are tests written?');
    // Retain runs after turn_end.
    while (!server.received.any((r) => r.path == '$_bankPath/memories')) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final retain = server.received.singleWhere((r) => r.path == '$_bankPath/memories');
    final body = jsonDecode(retain.body) as Map;
    expect(body['async'], true);
    final item = (body['items'] as List).single as Map;
    expect(item['document_id'], 'conversation:${core.info['id']}');
    expect(item['content'], allOf(contains('how are tests written?'), contains('Use fake servers.')));
  });

  test('stop retains a prompt that joined the running turn', () async {
    final h = Harness.create('hindsight')
      ..script([
        {
          'tool_calls': [
            {
              'id': 'b1',
              'name': 'bash',
              'input': {'command': 'sleep 0.3'},
            },
          ],
        },
        {'text': 'Fine.'},
      ]);
    final server = await FakeHttp.start({
      '$_bankPath/memories': answer({'operation_id': 'op1'}),
    });
    final core = await h.core(env: hindsightHome(h, selfHosted(server)));
    final running = core.messages.firstWhere((m) => m['type'] == 'tool_call');
    final done = core.messages.firstWhere((m) => m['type'] == 'turn_end');
    core.send({'type': 'prompt', 'text': 'start'});
    await running;
    core.send({'type': 'prompt', 'text': 'use tabs from now on'});
    await done;
    await core.close();

    final retain = server.received.singleWhere((r) => r.path == '$_bankPath/memories');
    expect(retain.body, contains('use tabs from now on'));
  });

  test('a resumed session retains the whole document, earlier turns included', () async {
    final server = await FakeHttp.start({
      '$_bankPath/memories': answer({'operation_id': 'op1'}),
    });
    final h = Harness.create('hindsight')
      ..script([
        {'text': 'First answer.'},
        {'text': 'Second answer.'},
      ]);
    final env = hindsightHome(h, selfHosted(server));
    final first = await h.core(env: env);
    await prompt(first, 'first question');
    final id = first.info['id'] as String;
    server.received.clear();

    final core = await h.core(env: env, resume: id);
    await prompt(core, 'second question');
    bool isSecond(r) => r.path == '$_bankPath/memories' && r.body.contains('second question');
    while (!server.received.any(isSecond)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final retain = server.received.firstWhere(isSecond);
    final item = ((jsonDecode(retain.body) as Map)['items'] as List).single as Map;
    expect(item['document_id'], 'conversation:$id');
    expect(item['content'], allOf(contains('first question'), contains('First answer.'), contains('second question')));
    // What memory told the model is in the history too, but memory must not learn from itself.
    expect(item['content'], isNot(contains('<hindsight_')));
  });

  test('the hindsight_reflect tool returns the server text as the tool result', () async {
    final server = await FakeHttp.start({
      '$_bankPath/reflect': answer({'text': 'Because ADR 0001 says so.'}),
    });
    final h = Harness.create('hindsight')
      ..script([
        {
          'tool_calls': [
            {
              'id': 'r1',
              'name': 'hindsight_reflect',
              'input': {'query': 'why JSON strings?'},
            },
          ],
        },
        {'text': 'Done.'},
      ]);
    final core = await h.core(env: hindsightHome(h, selfHosted(server, _quiet)));

    await prompt(core, 'why?');

    final result = h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
    expect(result['content'], 'Because ADR 0001 says so.');
    final reflect = server.received.singleWhere((r) => r.path == '$_bankPath/reflect');
    expect(jsonDecode(reflect.body), containsPair('query', 'why JSON strings?'));
  });

  /// Runs one tool call through the scripted echo provider; returns the tool result data.
  Future<Map> toolRun(Harness h, Map<String, String> env, String name, Map<String, Object?> input) async {
    h.script([
      {
        'tool_calls': [
          {'id': 't1', 'name': name, 'input': input},
        ],
      },
      {'text': 'Done.'},
    ]);
    final core = await h.core(env: env);
    await prompt(core, 'go');
    return h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
  }

  group('page tools', () {
    test('hindsight_search_pages: pretty JSON with the crediting reminder', () async {
      final server = await FakeHttp.start(pagesRoutes());
      final h = Harness.create('hindsight');
      final result = await toolRun(h, hindsightHome(h, selfHosted(server, _quiet)), 'hindsight_search_pages', {
        'query': 'tests',
      });
      final value = jsonDecode(result['content'] as String) as Map;
      expect((value['pages'] as List).first, {
        'page': 'Conventions',
        'page_id': 'kp-1',
        'description': 'How are things done?',
        'snippet': 'Tests use\n fake servers.',
      });
      expect(value['crediting'], startsWith('Crediting is mandatory'));
      expect(result['content'], startsWith('{\n  "crediting"'));
      expect(Uri.parse(server.received.last.path).queryParameters, {'q': 'tests', 'limit': '10'});
    });

    test('hindsight_list_pages: the pages of the tree, folders dropped', () async {
      final server = await FakeHttp.start(pagesRoutes());
      final h = Harness.create('hindsight');
      final result = await toolRun(h, hindsightHome(h, selfHosted(server, _quiet)), 'hindsight_list_pages', {});
      final value = jsonDecode(result['content'] as String) as Map;
      expect(value['items'], [
        {'id': 'kp-1', 'name': 'Conventions', 'folder': 'Docs'},
        {'id': 'kp-2', 'name': 'Empty'},
      ]);
    });

    test('hindsight_read_page: the body, falling back to markdown; a 404 is an error', () async {
      final server = await FakeHttp.start({
        '$_bankPath/pages/kp-1': answer({
          'id': 'kp-1',
          'name': 'Conventions',
          'body': ' ',
          'markdown': '# Hi',
          'tags': ['a'],
        }),
      });
      final h = Harness.create('hindsight');
      final env = hindsightHome(h, selfHosted(server, _quiet));
      final result = await toolRun(h, env, 'hindsight_read_page', {'page_id': 'kp-1'});
      expect(jsonDecode(result['content'] as String), {
        'id': 'kp-1',
        'name': 'Conventions',
        'tags': ['a'],
        'body': '# Hi',
      });

      final h2 = Harness.create('hindsight');
      final missing = await toolRun(h2, hindsightHome(h2, selfHosted(server, _quiet)), 'hindsight_read_page', {
        'page_id': 'nope',
      });
      expect(missing['is_error'], true);
      expect(jsonDecode(missing['content'] as String), {'error': 'page not found: nope'});
    });

    test('hindsight_ingest_document: one document retained under the title slug', () async {
      final server = await FakeHttp.start({
        '$_bankPath/memories': answer({'operation_id': 'op'}),
      });
      final h = Harness.create('hindsight');
      final result = await toolRun(h, hindsightHome(h, selfHosted(server, _quiet)), 'hindsight_ingest_document', {
        'title': 'Correction: Foo Bar!',
        'content': 'body text',
      });
      expect(jsonDecode(result['content'] as String), {'ok': true, 'doc_id': 'correction-foo-bar'});
      final item = ((jsonDecode(server.received.last.body) as Map)['items'] as List).single as Map;
      expect(item, containsPair('document_id', 'correction-foo-bar'));
      expect(item, containsPair('context', 'ingested document'));
      expect(item, containsPair('strategy', 'document'));
      expect(item['tags'], ['source:upload', 'harness:den']);
      expect(item['content'], 'body text');
    });

    test('hindsight_capture_initiative: creates the folder and the page, then a marker document', () async {
      final server = await FakeHttp.start({
        '$_bankPath/pages/tree': answer({'roots': []}),
        '$_bankPath/pages/folders': answer({'id': 'folder-1'}),
        '$_bankPath/pages': answer({'page_id': 'kp-9'}),
        '$_bankPath/memories': answer({'operation_id': 'op'}),
      });
      final h = Harness.create('hindsight');
      final result = await toolRun(h, hindsightHome(h, selfHosted(server, _quiet)), 'hindsight_capture_initiative', {
        'title': 'Newsletter chat',
        'summary': 'We build it.',
      });
      expect(jsonDecode(result['content'] as String), {'page_id': 'kp-9', 'action': 'created'});
      final page = jsonDecode(server.received.singleWhere((r) => r.path == '$_bankPath/pages').body) as Map;
      expect(page['name'], 'Newsletter chat');
      expect(page['parent_id'], 'folder-1');
      expect(page['tags'], ['knowledge:feature-work']);
      // The API rejects Jenkins' `H`: the minute is hashed per page.
      expect((page['trigger'] as Map)['refresh_cron'], matches(RegExp(r'^([0-9]|[1-5][0-9]) \* \* \* \*$')));
      final marker = ((jsonDecode(server.received.last.body) as Map)['items'] as List).single as Map;
      expect(marker['document_id'], 'initiative-marker-kp-9');
      expect(marker['context'], 'initiative marker for [[page:kp-9]]');
      expect(marker['content'], startsWith('New initiative: Newsletter chat.'));
    });

    test(
      'hindsight_capture_initiative: pageTriggerCron from the config, with H(lo-hi), becomes a plain cron',
      () async {
        final server = await FakeHttp.start({
          '$_bankPath/pages/tree': answer({'roots': []}),
          '$_bankPath/pages/folders': answer({'id': 'folder-1'}),
          '$_bankPath/pages': answer({'page_id': 'kp-9'}),
          '$_bankPath/memories': answer({'operation_id': 'op'}),
        });
        final h = Harness.create('hindsight');
        final env = hindsightHome(h, selfHosted(server, {..._quiet, 'pageTriggerCron': 'H H(0-5) * * 1'}));
        await toolRun(h, env, 'hindsight_capture_initiative', {'title': 'Newsletter chat', 'summary': 'We build it.'});
        final page = jsonDecode(server.received.singleWhere((r) => r.path == '$_bankPath/pages').body) as Map;
        final fields = ((page['trigger'] as Map)['refresh_cron'] as String).split(' ');
        expect(fields.sublist(2), ['*', '*', '1']);
        expect(int.parse(fields[0]), inInclusiveRange(0, 59));
        expect(int.parse(fields[1]), inInclusiveRange(0, 5));
      },
    );

    test('hindsight_capture_initiative: a page with that title under Initiatives is updated', () async {
      final server = await FakeHttp.start({
        '$_bankPath/pages/tree': answer({
          'roots': [
            {
              'kind': 'folder',
              'id': 'f',
              'name': 'Initiatives',
              'children': [
                {'kind': 'page', 'id': 'kp-5', 'name': 'Newsletter chat'},
              ],
            },
          ],
        }),
        '$_bankPath/memories': answer({'operation_id': 'op'}),
      });
      final h = Harness.create('hindsight');
      final result = await toolRun(h, hindsightHome(h, selfHosted(server, _quiet)), 'hindsight_capture_initiative', {
        'title': 'newsletter chat',
        'summary': 'Scope grew.',
      });
      final value = jsonDecode(result['content'] as String) as Map;
      expect(value['action'], 'updated');
      expect(value['page_id'], 'kp-5');
      expect(value['note'], contains('page_id="kp-5"'));
      expect(server.received.map((r) => r.path), isNot(contains('$_bankPath/pages')));
      final marker = ((jsonDecode(server.received.last.body) as Map)['items'] as List).single as Map;
      expect(marker['document_id'], 'initiative-marker-kp-5-update');
    });

    test('writeTools false registers neither write tool', () async {
      final server = await FakeHttp.start({'$_bankPath/memories': answer({})});
      final h = Harness.create('hindsight');
      final result = await toolRun(
        h,
        hindsightHome(h, selfHosted(server, {..._quiet, 'writeTools': false})),
        'hindsight_ingest_document',
        {'title': 'x', 'content': 'y'},
      );
      expect(result['content'], contains('unknown tool'));
      expect(server.received.map((r) => r.method), everyElement('GET'));
    });
  });

  Future<Map> retainedItem(FakeHttp server, {int nth = 1}) async {
    while (server.received.where((r) => r.path == '$_bankPath/memories').length < nth) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final retain = server.received.where((r) => r.path == '$_bankPath/memories').elementAt(nth - 1);
    return ((jsonDecode(retain.body) as Map)['items'] as List).single as Map;
  }

  group('retain parity', () {
    test('the item is a conversation document: JSONL, tags, strategy, scopes, timestamp, metadata', () async {
      final server = await FakeHttp.start({'$_bankPath/memories': answer({})});
      final h = Harness.create('hindsight')
        ..script([
          {
            'tool_calls': [
              {'id': 'a', 'name': 'hindsight_list_pages', 'input': {}},
            ],
          },
          {'text': 'Use fake servers.'},
        ]);
      final core = await h.core(env: hindsightHome(h, selfHosted(server, _quiet)));

      await prompt(core, 'how are tests written?');
      final item = await retainedItem(server);

      final sid = core.info['id'] as String;
      expect(item['document_id'], 'conversation:$sid');
      expect(item['strategy'], 'conversation');
      expect(item['observation_scopes'], 'shared');
      expect(item['tags'], ['source:chat', 'harness:den']);
      expect(item['context'], startsWith('conversation between the user and you (the coding agent)'));
      expect(item['timestamp'], matches(RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$')));
      expect(item['metadata'], containsPair('source', 'chat'));
      expect(item['metadata'], containsPair('session_id', sid));
      expect(item['metadata'], containsPair('ref_id', 'conversation:$sid'));
      expect(item['metadata'], containsPair('harness', 'den'));
      final lines = [for (final l in (item['content'] as String).split('\n')) jsonDecode(l) as Map];
      expect(lines.first, {'role': 'system', 'content': 'REF-ID: conversation:$sid', 'timestamp': item['timestamp']});
      expect(lines.skip(1).toList(), [
        {'role': 'user', 'content': 'how are tests written?'},
        {'role': 'action', 'content': 'hindsight_list_pages'},
        {'role': 'assistant', 'content': 'Use fake servers.'},
      ]);
    });

    test('retainTags, retainContext and retainMetadata are applied; built-ins win', () async {
      final server = await FakeHttp.start({'$_bankPath/memories': answer({})});
      final h = Harness.create('hindsight')
        ..script([
          {'text': 'ok'},
        ]);
      final config = selfHosted(server, {
        ...(_quiet),
        'retainTags': ['team:core', 'source:chat'],
        'retainContext': 'my context',
        'retainMetadata': {'area': 'x', 'source': 'mine'},
      });
      final core = await h.core(env: hindsightHome(h, config));

      await prompt(core, 'hi');
      final item = await retainedItem(server);

      expect(item['tags'], ['team:core', 'source:chat', 'harness:den']);
      expect(item['context'], 'my context');
      expect(item['metadata'], containsPair('area', 'x'));
      expect(item['metadata'], containsPair('source', 'chat'));
    });

    test('retainSessions false turns the session retain off', () async {
      final server = await FakeHttp.start({'$_bankPath/memories': answer({})});
      final h = Harness.create('hindsight')
        ..script([
          {'text': 'ok'},
        ]);
      final core = await h.core(env: hindsightHome(h, selfHosted(server, {..._quiet, 'retainSessions': false})));

      await prompt(core, 'hi');
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(server.received.where((r) => r.path.endsWith('/memories')), isEmpty);
    });
  });

  test('compact resets the session state: the next prompt is turn 1 again', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');
    final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 0}));
    final core = await h.core(extensions: [h.extension('mirror', _promptMirror)], provider: 'mirror', env: env);
    await prompt(core, 'one');
    await prompt(core, 'two');
    expect(server.received.where((r) => r.path.contains('/pages/search')), hasLength(1));

    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'compact', 'args': ''});
    await done;
    final seen = await prompt(core, 'three');

    expect(server.received.where((r) => r.path.contains('/pages/search')), hasLength(2));
    expect(server.received.where((r) => r.path.contains('/pages/tree')), hasLength(2));
    expect(seen.last['text'], contains('<hindsight_pages>'));
  });

  group('deferInitialReflect', () {
    Future<FakeHttp> serverWith(Answer documents) =>
        FakeHttp.start({...pagesRoutes(), '$_bankPath/documents': documents});

    test('an empty bank skips the inject call on turn 1; turn 2 injects', () async {
      final server = await serverWith(answer({'items': [], 'total': 0}));
      final h = Harness.create('hindsight');
      final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 0}));

      final seen = await turns(h, env, ['one', 'two']);

      final docs = server.received.where((r) => r.path.contains('/documents'));
      expect(docs.single.path, '$_bankPath/documents?limit=1');
      expect(server.received.where((r) => r.path.contains('/pages/search')), hasLength(1));
      expect(seen.first['text'], isNot(contains('<hindsight_memory>')));
      expect(seen.first['text'], contains('<hindsight_pages>'));
      expect(seen[1]['text'], contains('<hindsight_memory>'));
    });

    test('a bank with documents injects on turn 1', () async {
      final server = await serverWith(
        answer({
          'items': [{}],
          'total': 3,
        }),
      );
      final h = Harness.create('hindsight');
      final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 0}));

      final seen = await turns(h, env, ['one']);

      expect(seen.first['text'], contains('<hindsight_memory>'));
    });

    test('a failing check is fail-open: turn 1 injects', () async {
      final server = await serverWith(answer('boom', status: 500));
      final h = Harness.create('hindsight');
      final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'pageRefreshEveryTurns': 0}));

      final seen = await turns(h, env, ['one']);

      expect(seen.first['text'], contains('<hindsight_memory>'));
    });
  });

  group('config keys', () {
    test('requireGitRepo turns memory off outside a git repository, and only there', () async {
      Future<List<String>> pathsAfterAPrompt({required bool inRepo}) async {
        final server = await FakeHttp.start(pagesRoutes());
        final h = Harness.create('hindsight')
          ..script([
            {'text': 'ok'},
          ]);
        final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages', 'requireGitRepo': true}));
        if (!inRepo) File('${h.workDir}/.git').deleteSync();
        final core = await h.core(env: env);
        final seen = await prompt(core, 'hi');
        expect(seen.last, containsPair('text', 'ok'));
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return [for (final r in server.received) r.path];
      }

      expect(await pathsAfterAPrompt(inRepo: false), isEmpty);
      expect(await pathsAfterAPrompt(inRepo: true), contains('$_bankPath/memories'));
    });

    test('recallTags and recallTagsMatch go on recall and reflect', () async {
      final server = await FakeHttp.start({
        '$_bankPath/memories/recall': answer({'results': []}),
        '$_bankPath/reflect': answer({'text': 'x'}),
        '$_bankPath/pages/tree': answer({'roots': []}),
      });
      final h = Harness.create('hindsight');
      final tags = {
        'recallTags': ['a', 'b'],
        'recallTagsMatch': 'all',
      };
      await turns(h, hindsightHome(h, selfHosted(server, {'autoInject': 'recall', ...tags})), ['q']);
      final h2 = Harness.create('hindsight');
      await turns(h2, hindsightHome(h2, selfHosted(server, {'autoInject': 'reflect', ...tags})), ['q']);

      for (final suffix in ['/memories/recall', '/reflect']) {
        final body = jsonDecode(server.received.firstWhere((r) => r.path.endsWith(suffix)).body) as Map;
        expect(body, containsPair('tags', ['a', 'b']));
        expect(body, containsPair('tags_match', 'all'));
      }
    });

    test('reflectTimeoutMs cuts the automatic reflect, which falls back to the pages search', () async {
      final server = await FakeHttp.start({
        ...pagesRoutes(),
        '$_bankPath/reflect': answer({'text': 'LATE-ANSWER'}, delay: const Duration(milliseconds: 1500)),
      });
      final h = Harness.create('hindsight');
      final env = hindsightHome(h, selfHosted(server, {'reflectTimeoutMs': 300}));

      final seen = await turns(h, env, ['why?']);

      expect(seen.single['text'], contains("Hindsight's synthesis was unavailable"));
      expect(seen.single['text'], isNot(contains('LATE-ANSWER')));
    });
  });

  Future<void> run(Core core, Map<String, Object?> message) async {
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send(message);
    await done;
  }

  test(
    'memory comes once: not again after a reload, a fork or a restart; again after /new and before its turn',
    () async {
      final server = await FakeHttp.start(pagesRoutes());
      final h = Harness.create('hindsight');
      final env = hindsightHome(h, selfHosted(server, {'autoInject': 'pages'}));
      final mirror = h.extension('mirror', _promptMirror);
      var core = await h.core(extensions: [mirror], provider: 'mirror', env: env);
      Iterable<String> calls() => server.received.map((r) => r.path).where((p) => p.contains('/pages/'));
      Future<Object?> ask(String text) async => (await prompt(core, text)).last['text'];

      expect(await ask('how are tests written?'), allOf(contains('<hindsight_pages>'), contains('<hindsight_memory>')));
      final before = calls().length;
      for (final name in ['reload', 'fork']) {
        await run(core, {'type': 'command', 'name': name});
        expect(await ask('and again'), 'and again', reason: name);
      }
      final id = core.log.sessionId;
      await core.close();
      core = await h.core(extensions: [mirror], provider: 'mirror', env: env, resume: id);
      expect(await ask('back'), 'back');
      expect(calls(), hasLength(before));

      final first = core.log.entries.firstWhere((e) => e['type'] == 'user')['id'];
      await run(core, {'type': 'tree', 'go': first});
      expect(await ask('another way'), contains('<hindsight_memory>'));
      await run(core, {'type': 'command', 'name': 'new'});
      expect(await ask('and now'), contains('<hindsight_memory>'));
    },
  );

  test('the reminder of the pages comes once while their number stays, with a cadence of one turn', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');

    final seen = await turns(h, hindsightHome(h, selfHosted(server, {'autoInject': 'pages'})), ['a', 'b', 'c']);

    expect(seen[1]['text'], startsWith('b\n\n<hindsight_page_refresh>\n2 Hindsight pages cover'));
    expect(seen[2]['text'], 'c');
  });

  test('a session of hindsight 1.0.0 opens: its records do nothing, and memory comes as a message', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');
    const id = '2026-12-29T00-00-00-000Z-old';
    final entries = [
      ('session_start', {'cwd': h.workDir, 'provider': 'mirror'}),
      ('user', {'text': 'old question'}),
      (
        'record',
        {
          'extension': 'hindsight',
          'data': {'bank': 'coding-agent::myproj', 'turns': 1, 'answer': 'old memory', 'memory': 'old memory'},
        },
      ),
      ('assistant', {'text': 'Old answer.'}),
    ];
    File('${h.dataDir}/sessions/$id.jsonl')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        [
          for (final (i, (type, data)) in entries.indexed)
            '${jsonEncode({'id': 'e$i', 'parent': i == 0 ? null : 'e${i - 1}', 'type': type, 'data': data})}\n',
        ].join(),
      );
    final core = await h.core(
      extensions: [h.extension('mirror', _promptMirror)],
      provider: 'mirror',
      env: hindsightHome(h, selfHosted(server, {'autoInject': 'pages'})),
      resume: id,
    );

    final reply = (await prompt(core, 'new question')).last['text'];

    expect(reply, allOf(contains('<hindsight_pages>'), contains('<hindsight_memory>')));
    expect(reply, isNot(contains('old memory')));
  });

  test('/new keeps the tools and the chip, with no error', () async {
    final server = await FakeHttp.start(pagesRoutes());
    final h = Harness.create('hindsight');
    final core = await h.core(env: hindsightHome(h, selfHosted(server)));
    final errors = <Object?>[];
    core.messages.where((m) => m['type'] == 'error').listen((m) => errors.add(m['message']));
    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');

    core.send({'type': 'command', 'name': 'new', 'args': ''});
    await done;

    expect(errors, isEmpty);
    expect(core.info['status'], {'hindsight': '● Hindsight'});
  });

  group('the chip in the TUI', () {
    Future<void> chip(Core core, Object matcher) async {
      Object? text() => (core.info['status'] as Map)['hindsight'];
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!wrapMatcher(matcher).matches(text(), {}) && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(text(), matcher);
    }

    Answer stats(int paused) => answer({'paused_mental_models': paused});
    const banks = '/v1/default/banks';
    Map<String, Answer> routes() => {
      ...pagesRoutes(),
      banks: answer({
        'banks': [
          {'bank_id': 'coding-agent::myproj'},
          {'bank_id': 'other'},
          {'bank_id': 'broken'},
        ],
      }),
      '$_bankPath/stats': stats(1),
      '$banks/other/stats': stats(2),
      '$_bankPath/memories': answer(<String, Object?>{}),
    };

    Harness replies(int count) => Harness.create('hindsight')
      ..script([
        for (var i = 0; i < count; i++) {'text': 'Hi.'},
      ]);

    test('counts the paused pages of all banks, again after each turn', () async {
      final server = await FakeHttp.start(routes());
      final h = replies(1);
      final core = await h.core(env: hindsightHome(h, selfHosted(server, _quiet)), interactive: true);
      await chip(core, '● Hindsight · 3 paused');

      server.routes['$_bankPath/stats'] = stats(0);
      server.routes['$banks/other/stats'] = stats(0);
      await prompt(core, 'hello');
      await chip(core, '● Hindsight · saved');
    });

    test('keeps the count when a reply is broken, and counts again after it', () async {
      final server = await FakeHttp.start(routes());
      final h = replies(4);
      final core = await h.core(env: hindsightHome(h, selfHosted(server, _quiet)), interactive: true);
      await chip(core, '● Hindsight · 3 paused');

      final good = server.routes[banks]!;
      final broken = [
        (banks, answer({'banks': true})),
        ('$banks/other/stats', answer('down', status: 503)),
        ('$banks/other/stats', answer(<String, Object?>{})),
      ];
      for (final (path, reply) in broken) {
        server.routes[path] = reply;
        await prompt(core, 'hello');
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await chip(core, '● Hindsight · saved · 3 paused');
        server.routes[banks] = good;
      }

      server.routes['$banks/other/stats'] = stats(6);
      await prompt(core, 'hello');
      await chip(core, '● Hindsight · saved · 7 paused');
    });

    test('shows a failed retain until one works again', () async {
      final server = await FakeHttp.start(routes()..['$_bankPath/memories'] = answer('down', status: 503));
      final h = replies(2);
      final core = await h.core(env: hindsightHome(h, selfHosted(server, _quiet)), interactive: true);
      await prompt(core, 'one');
      await chip(core, allOf(contains('retain failed: HTTP 503'), endsWith(' · 3 paused')));

      server.routes['$_bankPath/memories'] = answer(<String, Object?>{});
      await prompt(core, 'two');
      await chip(core, '● Hindsight · saved · 3 paused');
    });

    test('tells the recall and the save, and that the server cannot process them; /hindsight says more', () async {
      final server = await FakeHttp.start(
        routes()
          ..['$_bankPath/stats'] = answer({'pending_operations': 2, 'failed_operations': 5})
          ..['$banks/other/stats'] = stats(0)
          ..['$_bankPath/operations'] = answer({
            'operations': [
              {'error_message': null},
              {'error_message': 'Error code: 503 - 429: Rate limit exceeded: free-models-per-day'},
            ],
          }),
      );
      final h = replies(1);
      final config = selfHosted(server, {'autoInject': 'pages'});
      final core = await h.core(env: hindsightHome(h, config), interactive: true);
      final shown = <Object?>[];
      core.messages.where((m) => m['type'] == 'status' && m['id'] == 'hindsight').listen((m) => shown.add(m['text']));
      await prompt(core, 'hello');
      await chip(core, matches(r'^● Hindsight · 2 recalled · saved · 2 queued · server stuck: Rate limit exceeded$'));
      expect(shown, contains(contains('recalling…')));
      expect(core.info['status_colors'], {'hindsight': 'warning'});

      final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
      core.send({'type': 'command', 'name': 'hindsight'});
      expect(
        (await done)['text'],
        allOf(
          contains('bank: coding-agent::myproj'),
          contains('this session: saved'),
          contains('queue: 2 waiting, 5 failed in all'),
          contains('last new memory: never'),
          contains('free-models-per-day'),
        ),
      );
    });

    test('/hindsight refresh refreshes the paused pages of all banks; with all, each page of this bank', () async {
      Map<String, Object?> page(String id, {bool paused = false}) => {
        'kind': 'page',
        'mental_model_id': id,
        'last_refresh_failed_at': paused ? '2026-12-29T00:00:00Z' : null,
        'children': <Object?>[],
      };
      Answer tree(List<Object?> roots) => answer({'roots': roots});
      final server = await FakeHttp.start({
        ...routes(),
        '$_bankPath/pages/tree': tree([
          page('fine'),
          {
            'kind': 'folder',
            'children': [page('stuck', paused: true)],
          },
        ]),
        '$banks/other/pages/tree': tree([page('refused', paused: true)]),
        '$banks/broken/pages/tree': tree([]),
        for (final id in ['fine', 'stuck']) '$_bankPath/mental-models/$id/refresh': answer({'status': 'queued'}),
      });
      final h = replies(0);
      final core = await h.core(env: hindsightHome(h, selfHosted(server, _quiet)), interactive: true);
      Future<Object?> run(String args) async {
        server.received.clear();
        Object? error;
        final errors = core.messages.where((m) => m['type'] == 'error').listen((m) => error = m['message']);
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        core.send({'type': 'command', 'name': 'hindsight', 'args': args});
        final text = (await done)['text'];
        await errors.cancel();
        return text ?? error;
      }

      Map<String, Object?> posts() => {
        for (final r in server.received)
          if (r.method == 'POST') r.path.split('/mental-models/').last: jsonDecode(r.body),
      };

      expect(await run('refresh'), '1 page refreshes in the background. The server refused 1.');
      expect(posts(), {
        'stuck/refresh': {'mode': 'full'},
        'refused/refresh': {'mode': 'full'},
      });
      expect(await run('refresh all'), '2 pages refresh in the background.');
      expect(posts(), {
        'fine/refresh': <String, Object?>{},
        'stuck/refresh': {'mode': 'full'},
      });
      server.routes['$banks/broken/pages/tree'] = answer('down', status: 503);
      expect(await run('refresh'), contains('refresh stopped at broken: HTTP 503'));
      expect(await run('refesh'), contains('use /hindsight, /hindsight refresh or /hindsight refresh all'));
      expect(posts(), isEmpty);
    });
  });

  group('daemon', daemonTests);
}

/// The fake `uvx` (test/support/fake_uvx.dart), compiled once.
late String _fakeUvx;

/// Daemon mode on the port of [server], with a fake `uvx` on PATH that logs
/// its arguments to `uvx.log`. With [withUvx] false there is none; on Windows, which would then
/// search the PATH of the test itself for a real one, it is a file that cannot run.
Map<String, String> daemonHome(Harness h, FakeHttp server, {bool withUvx = true}) {
  final bin = Directory('${h.root.path}/bin')..createSync();
  final uvx = '${bin.path}/uvx${Platform.isWindows ? '.exe' : ''}';
  if (withUvx) {
    File(_fakeUvx).copySync(uvx);
  } else if (Platform.isWindows) {
    File(uvx).writeAsStringSync('not a program');
  }
  final port = Uri.parse(server.url).port;
  return {
    ...hindsightHome(h, {'serverMode': 'daemon', 'apiPort': port}),
    'PATH': bin.path,
  };
}

void daemonTests() {
  setUpAll(() async => _fakeUvx = await compileFake('fake_uvx'));

  test('daemon mode with a healthy daemon: no start', () async {
    final server = await FakeHttp.start({
      '/health': answer({'status': 'healthy'}),
    });
    final h = Harness.create('hindsight');

    await h.core(env: daemonHome(h, server));

    expect(server.received.map((r) => r.path), contains('/health'));
    expect(File('${h.root.path}/uvx.log').existsSync(), isFalse);
  });

  test('daemon mode with no daemon: uvx starts it once, then den waits for health', () async {
    final server = await FakeHttp.start({'/health': answer('down', status: 503)});
    final h = Harness.create('hindsight');
    final log = File('${h.root.path}/uvx.log');
    // The fake daemon is up once the fake uvx ran.
    final watch = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (log.existsSync()) server.routes['/health'] = answer({'status': 'healthy'});
    });
    addTearDown(watch.cancel);

    final core = await h.core(env: daemonHome(h, server));

    expect(log.readAsLinesSync(), ['hindsight-embed@latest daemon --profile coding-agent start']);
    expect(server.received.last.path, '/health');
    expect(core.info['status'], {'hindsight': '● Hindsight'});
    expect(core.info['status_colors'], {'hindsight': 'good'});
  });

  test('the start of the daemon and the wait for its health share one limit (#24)', () async {
    final server = await FakeHttp.start({'/health': answer('down', status: 503)});
    final h = Harness.create('hindsight');
    final env = daemonHome(h, server);
    File('${h.root.path}/bin/uvx${Platform.isWindows ? '.exe' : ''}.wait').writeAsStringSync('1500');

    final core = await h.core(env: {...env, 'DEN_HINDSIGHT_READY_TIMEOUT_MS': '2000'});

    expect((core.info['status'] as Map)['hindsight'], contains('daemon not ready after 2 s'));
    // One check before the start. uvx leaves less than one pause between two checks, so one more fits at most.
    expect(server.received.length, lessThanOrEqualTo(2));
  });

  test('daemon mode without uvx: a status item says so and the session continues without memory', () async {
    final server = await FakeHttp.start({'/health': answer('down', status: 503)});
    final h = Harness.create('hindsight')
      ..script([
        {'text': 'Still here.'},
      ]);
    final core = await h.core(env: daemonHome(h, server, withUvx: false));

    final seen = await prompt(core, 'hello');

    expect(seen.last, containsPair('text', 'Still here.'));
    expect((core.info['status'] as Map)['hindsight'], contains('uvx'));
    expect(server.received.map((r) => r.path), ['/health']);
  });
}
