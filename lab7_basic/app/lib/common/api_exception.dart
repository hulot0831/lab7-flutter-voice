/// 与服务端统一错误体 `{code, error}` 对应的客户端异常。
class ApiException implements Exception {
  final int statusCode;
  final String message;
  final String? code;

  ApiException(this.statusCode, this.message, {this.code});

  /// 网络不可达 / 超时 / 响应解析失败等无 HTTP 状态码的错误。
  factory ApiException.network(String message) = _NetworkApiException;

  bool get isNotFound => statusCode == 404;

  @override
  String toString() => statusCode > 0 ? '[$statusCode] $message' : message;
}

class _NetworkApiException extends ApiException {
  _NetworkApiException(String message) : super(0, message);
}
