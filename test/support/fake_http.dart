import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// A request the fake server received.
typedef Received = ({String method, String path, Map<String, String> headers, String body});

/// What the fake server answers for one path.
typedef Answer = ({int status, Object? body, Duration delay});

Answer answer(Object? body, {int status = 200, Duration delay = Duration.zero}) =>
    (status: status, body: body, delay: delay);

/// A local HTTP server for tests. It answers each path from [routes]
/// (a Map body is sent as JSON, a String as text) and records every request.
class FakeHttp {
  final HttpServer _server;
  final Map<String, Answer> routes;
  final received = <Received>[];

  /// Paths whose String answers are sent as `text/html`.
  final html = <String>{};

  FakeHttp._(this._server, this.routes);

  static Future<FakeHttp> start([Map<String, Answer>? routes]) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeHttp._(server, routes ?? {});
    server.listen(fake._serve);
    addTearDown(() => server.close(force: true));
    return fake;
  }

  String get url => 'http://${_server.address.address}:${_server.port}';

  Future<void> _serve(HttpRequest request) async {
    final headers = <String, String>{};
    request.headers.forEach((name, values) => headers[name] = values.join(', '));
    final body = await utf8.decodeStream(request);
    received.add((method: request.method, path: request.uri.toString(), headers: headers, body: body));
    final route = routes[request.uri.path] ?? answer('not found', status: 404);
    await Future<void>.delayed(route.delay);
    final response = request.response..statusCode = route.status;
    if (route.body is String) {
      if (html.contains(request.uri.path)) response.headers.contentType = ContentType.html;
      response.write(route.body);
    } else {
      response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(route.body));
    }
    await response.close().catchError((_) {});
  }
}
