import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api_exception.dart';

/// 对 B3 正式服务（protocol_app.md §2）的薄封装：
/// 统一 baseUrl、JSON 编解码、默认 20s 超时与 `{code,error}` 错误体。
class ApiClient {
  String baseUrl;
  final http.Client _client;
  final Duration timeout;

  ApiClient(this.baseUrl, {http.Client? client, this.timeout = const Duration(seconds: 20)})
      : _client = client ?? http.Client();

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final base = Uri.parse(baseUrl);
    // 兼容调用方直接在 path 中携带 '?k=v'：若整体交给 replace(path:)，
    // '?' 会被百分号编码成 %3F（如 /api/asr%3Fformat=wav），服务端路由将 404。
    var pathOnly = path;
    final q = <String, String>{};
    final qIndex = path.indexOf('?');
    if (qIndex >= 0) {
      pathOnly = path.substring(0, qIndex);
      q.addAll(Uri.splitQueryString(path.substring(qIndex + 1)));
    }
    query?.forEach((k, v) {
      if (v != null) q[k] = '$v';
    });
    return base.replace(path: pathOnly, queryParameters: q.isEmpty ? null : q);
  }

  Future<Map<String, dynamic>> getJson(String path, {Map<String, dynamic>? query}) async {
    return _send(() => _client.get(_uri(path, query)).timeout(timeout));
  }

  Future<Map<String, dynamic>> postJson(
    String path,
    Object body, {
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? this.timeout;
    return _send(() => _client
        .post(_uri(path), headers: const {'Content-Type': 'application/json; charset=utf-8'},
            body: jsonEncode(body))
        .timeout(effectiveTimeout));
  }

  Future<Map<String, dynamic>> deleteJson(String path) async {
    return _send(() => _client.delete(_uri(path)).timeout(timeout));
  }

  /// C2-B：下载二进制资源（如 /api/bench/corpus/{id}/audio 的 WAV）。
  Future<Uint8List> getBytes(String path, {Map<String, dynamic>? query}) async {
    late http.Response res;
    try {
      res = await _client.get(_uri(path, query)).timeout(timeout);
    } on TimeoutException {
      throw ApiException.network('连接服务器超时，请确认服务已启动且地址正确');
    } on http.ClientException catch (e) {
      throw ApiException.network('无法连接服务器：${e.message}');
    } catch (e) {
      throw ApiException.network('网络错误：$e');
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return res.bodyBytes;
    }
    String message = 'HTTP ${res.statusCode}';
    try {
      final obj = jsonDecode(utf8.decode(res.bodyBytes));
      if (obj is Map && obj['error'] != null) message = obj['error'].toString();
    } catch (_) {}
    throw ApiException(res.statusCode, message);
  }

  /// C2-B：以原始字节 POST（如 /api/asr?format=wav 的 WAV 请求体），响应仍按 JSON 解析。
  Future<Map<String, dynamic>> postBytes(
    String path,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    Duration? timeout,
  }) async {
    final effectiveTimeout = timeout ?? this.timeout;
    return _send(() => _client
        .post(_uri(path), headers: {'Content-Type': contentType}, body: bytes)
        .timeout(effectiveTimeout));
  }

  Future<Map<String, dynamic>> _send(Future<http.Response> Function() call) async {
    late http.Response res;
    try {
      res = await call();
    } on TimeoutException {
      throw ApiException.network('连接服务器超时，请确认服务已启动且地址正确');
    } on http.ClientException catch (e) {
      throw ApiException.network('无法连接服务器：${e.message}');
    } catch (e) {
      throw ApiException.network('网络错误：$e');
    }

    Map<String, dynamic>? decoded;
    if (res.bodyBytes.isNotEmpty) {
      try {
        final obj = jsonDecode(utf8.decode(res.bodyBytes));
        if (obj is Map<String, dynamic>) decoded = obj;
      } on FormatException {
        // 非 JSON 响应（例如 HTML 报告页）——调用方按场景处理。
      }
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return decoded ?? <String, dynamic>{};
    }
    final err = decoded?['error']?.toString();
    final code = decoded?['code']?.toString();
    throw ApiException(res.statusCode, err ?? 'HTTP ${res.statusCode}', code: code);
  }

  void dispose() => _client.close();
}
