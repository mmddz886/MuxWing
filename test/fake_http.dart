import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

class FakeHttpServer extends HttpOverrides {
  final requests = <Uri>[];
  var response = Completer<HttpClientResponse>();

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(this);
}

class _Client extends Fake implements HttpClient {
  _Client(this.server);
  final FakeHttpServer server;

  @override
  set connectionTimeout(Duration? value) {}
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    server.requests.add(url);
    return _Request(server.response.future);
  }

  @override
  void close({bool force = false}) {}
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.response);
  final Future<HttpClientResponse> response;

  @override
  set followRedirects(bool value) {}
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() => response;
}

class _Headers extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

class FakeHttpResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  FakeHttpResponse(
    this.statusCode, [
    String body = '{"data":[{"id":"demo-chat"}]}',
  ]) : super(Stream.value(utf8.encode(body)));
  @override
  final int statusCode;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
