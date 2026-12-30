import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/fake_http.dart';
import 'support/harness.dart';

/// Turns `web` on with [options] and the key [key].
Harness _web({Map<String, Object?> options = const {}, String? key}) {
  final h = Harness.create('web');
  if (key != null) {
    h.vars['WEB_API_KEY'] = 'the secret of /settings wins';
    File('${h.dataDir}/auth.json').writeAsStringSync(
      jsonEncode({
        'web': {'key': key},
      }),
    );
  }
  h.options(options);
  return h;
}

Harness _custom(FakeHttp server, {String? key}) =>
    _web(options: {'service': 'custom', 'url': '${server.url}/v1/'}, key: key);

/// Runs one call of [tool] and returns its tool_result data.
Future<Map> _run(Harness h, String tool, Map<String, Object?> input) async {
  h.script([
    {
      'tool_calls': [
        {'id': 'w1', 'name': tool, 'input': input},
      ],
    },
    {'text': 'Done.'},
  ]);
  final (code, _, err) = await h.cli(['--provider', 'echo', '-p', 'look it up']);
  expect((code, err), (0, ''));
  return h.entries.singleWhere((e) => e['type'] == 'tool_result')['data'] as Map;
}

const _page = '''
<html><head><title>T</title></head><body><script>var x = "<p>no</p>";</script>
<h1>Den &amp; co</h1><p>A <b>small</b>
room.</p><ul><li>one</li><li>two</li></ul></body></html>''';

void main() {
  test('fetch asks the custom server and returns the page as markdown', () async {
    final up = await FakeHttp.start({
      '/v1/web/fetch': answer({
        'title': 'Den',
        'content': {'format': 'markdown', 'text': 'A *room*.'},
      }),
    });
    final h = _custom(up, key: 'k-1');

    final result = await _run(h, 'fetch', {'url': 'https://den.example'});

    expect(result['content'], '# Den\n\nA *room*.');
    expect(up.received.single.headers['authorization'], 'Bearer k-1');
    expect(jsonDecode(up.received.single.body), {
      'model': 'exa',
      'url': 'https://den.example',
      'format': 'markdown',
      'max_characters': 10000,
    });
  });

  test('with no service fetch reads the page itself, and there is no search', () async {
    final site = await FakeHttp.start();
    site.routes['/page'] = answer(_page);
    final h = _web();

    final result = await _run(h, 'fetch', {'url': '${site.url}/page', 'format': 'html'});
    expect(result['content'], _page);

    final other = _web();
    expect((await _run(other, 'search', {'query': 'den'}))['content'], 'unknown tool "search"');
  });

  test('when the server fails, fetch reads the page itself and says so', () async {
    final up = await FakeHttp.start({'/v1/web/fetch': answer('down', status: 503)});
    final site = await FakeHttp.start({'/page': answer(_page)});
    site.html.add('/page');
    final h = _custom(up);

    final result = await _run(h, 'fetch', {'url': '${site.url}/page'});

    expect(
      result['content'],
      '[the web service failed: status 503: down; read directly]\n\nDen & co\n\nA small room.\n\n- one\n- two',
    );
  });

  test('fetch reports the error of a page', () async {
    final site = await FakeHttp.start();

    final result = await _run(_web(), 'fetch', {'url': '${site.url}/gone'});

    expect(result, {'id': 'w1', 'content': 'fetch: status 404', 'is_error': true});
  });

  test('search lists title, URL, date and snippet', () async {
    final up = await FakeHttp.start({
      '/v1/search': answer({
        'results': [
          {
            'title': 'Den',
            'url': 'https://den.example',
            'published_at': '2026-12-01T10:00:00Z',
            'snippet': 'A\n room.',
          },
          {'title': null, 'url': 'https://two.example', 'snippet': null},
        ],
      }),
    });
    final h = _custom(up);

    final result = await _run(h, 'search', {'query': 'den', 'max_results': 50});

    expect(
      result['content'],
      '1. Den\n   https://den.example\n   2026-12-01\n   A room.\n\n2. https://two.example\n   https://two.example',
    );
    expect((jsonDecode(up.received.single.body) as Map)['max_results'], 10);
  });

  test('a server that echoes the key does not bring it into the result', () async {
    final up = await FakeHttp.start({'/v1/search': answer('bad key k-secret-1', status: 401)});
    final h = _custom(up, key: 'k-secret-1');

    final result = await _run(h, 'search', {'query': 'den'});

    // `redact` masks variables too; the extension's own mark shows that it came first.
    expect(result['content'], 'search: status 401: bad key [redacted]');
  });

  test('exa: search and fetch use its API and the key', () async {
    final up = await FakeHttp.start({
      '/search': answer({
        'results': [
          {
            'title': 'Den',
            'url': 'https://den.example',
            'publishedDate': '2026-12-01T10:00:00Z',
            'highlights': ['A room.', 'More.'],
          },
        ],
      }),
      '/contents': answer({
        'results': [
          {'title': 'Den', 'url': 'https://den.example', 'text': 'A *room*.'},
        ],
      }),
    });
    Harness exa() => _web(options: {'service': 'exa'}, key: 'k-1')..vars['WEB_EXA_URL'] = up.url;

    final found = await _run(exa(), 'search', {'query': 'den', 'search_type': 'news'});
    expect(found['content'], '1. Den\n   https://den.example\n   2026-12-01\n   A room.');
    final page = await _run(exa(), 'fetch', {'url': 'https://den.example'});
    expect(page['content'], '# Den\n\nA *room*.');

    expect([for (final r in up.received) r.headers['authorization']], ['Bearer k-1', 'Bearer k-1']);
    expect(jsonDecode(up.received.first.body), {
      'query': 'den',
      'numResults': 5,
      'category': 'news',
      'contents': {'highlights': true},
    });
    expect(jsonDecode(up.received.last.body), {
      'urls': ['https://den.example'],
      'text': {'maxCharacters': 10000},
    });
  });
}
