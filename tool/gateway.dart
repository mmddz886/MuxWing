// A single loopback listener for the shared window. Keep the CLI's provider
// identity stable for history, and resolve the actual API per thread. The
// credentials below are ephemeral local capabilities, never upstream keys.
import 'dart:async';
import 'dart:io';
import 'compact_engine.dart';
import 'mux.dart';

class ThreadGateway {
  final MuxRouter router;
  final HttpServer server;
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  final credentials = <String, String>{};
  ThreadGateway._(this.router, this.server) {
    for (final id in router.routes.keys) {
      credentials[id] = nonce();
    }
    server.listen(_handle);
  }

  static Future<ThreadGateway> start(MuxRouter router) async => ThreadGateway._(
    router,
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final path = req.uri.path;
      if (req.method != 'POST' ||
          !const {'/v1/responses', '/v1/responses/compact'}.contains(path) ||
          req.headers.value('content-encoding') != null ||
          req.headers.value('upgrade') != null ||
          req.contentLength < 0 ||
          req.contentLength > 64 * 1024 * 1024) {
        res.statusCode = 400;
        return;
      }
      final tid = req.headers.value('thread-id');
      final origin = router.origins[tid];
      final route = router.routes[router.bindings[tid]];
      if (tid == null ||
          !credentials.containsKey(origin) ||
          req.headers.value('authorization') !=
              'Bearer ${credentials[origin]}' ||
          route == null ||
          router.busy.contains(tid)) {
        res.statusCode = 403;
        return;
      }
      // Snapshot the destination before reading the stream. Do not pass any
      // original headers (including Codex identifiers) to the bridge.
      final out = await client.postUrl(
        Uri.parse('http://127.0.0.1:${route['port']}$path'),
      );
      out.followRedirects = false;
      out.headers.set('authorization', 'Bearer ${route['token']}');
      out.headers.contentType = ContentType.json;
      out.contentLength = req.contentLength;
      await out.addStream(req);
      final reply = await out.close().timeout(const Duration(minutes: 11));
      res.statusCode = reply.statusCode;
      res.headers.contentType = reply.headers.contentType;
      res.bufferOutput = false;
      await res.addStream(reply);
    } catch (_) {
      try {
        res.statusCode = 502;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> stop() async {
    client.close(force: true);
    await server.close(force: true);
  }
}
