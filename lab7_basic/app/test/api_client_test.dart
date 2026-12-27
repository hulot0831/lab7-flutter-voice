import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:voice_lab/common/api_client.dart';

/// 记录最终请求 URL 的最小假客户端（不发起真实网络）。
class _RecordingClient extends http.BaseClient {
  Uri? lastUrl;
  String lastMethod = '';

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    lastUrl = request.url;
    lastMethod = request.method;
    final bytes = utf8.encode('{}');
    return http.StreamedResponse(
      Stream<List<int>>.value(bytes),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
      contentLength: bytes.length,
    );
  }
}

void main() {
  test('postBytes：path 内嵌查询串不被百分号编码（C2-B 真机 404 回归）', () async {
    final httpClient = _RecordingClient();
    final api = ApiClient('http://127.0.0.1:8776', client: httpClient);

    await api.postBytes(
      '/api/asr?format=wav',
      Uint8List.fromList(<int>[82, 73, 70, 70]),
      contentType: 'audio/wav',
    );

    expect(httpClient.lastMethod, 'POST');
    expect(httpClient.lastUrl.toString(), 'http://127.0.0.1:8776/api/asr?format=wav');
    expect(httpClient.lastUrl!.path, '/api/asr');
    expect(httpClient.lastUrl!.queryParameters['format'], 'wav');
  });

  test('getJson：独立 query 参数仍正常拼接', () async {
    final httpClient = _RecordingClient();
    final api = ApiClient('http://127.0.0.1:8776', client: httpClient);

    await api.getJson('/api/bench/report', query: <String, dynamic>{
      'batch_id': 'b1',
      'test_mode': 'server_wav_batch',
      'empty': null,
    });

    expect(httpClient.lastUrl!.path, '/api/bench/report');
    expect(httpClient.lastUrl!.queryParameters['batch_id'], 'b1');
    expect(httpClient.lastUrl!.queryParameters['test_mode'], 'server_wav_batch');
    expect(httpClient.lastUrl!.queryParameters.containsKey('empty'), isFalse);
  });

  test('内嵌查询串与显式 query 合并，同名键以显式 query 为准', () async {
    final httpClient = _RecordingClient();
    final api = ApiClient('http://127.0.0.1:8776', client: httpClient);

    await api.getJson('/api/x?a=1&b=old', query: <String, dynamic>{'b': '2', 'c': '3'});

    expect(httpClient.lastUrl!.queryParameters, <String, String>{
      'a': '1',
      'b': '2',
      'c': '3',
    });
  });
}
