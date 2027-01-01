import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_config.dart';

class ApiException implements Exception {
  ApiException(this.message, {this.code, this.details = const {}});
  final String message;

  /// The whole error body, for errors that carry extra data.
  final Map<String, dynamic> details;

  /// Machine-readable error code from the API (e.g. `PDF_PASSWORD_REQUIRED`), if any.
  final String? code;
  @override
  String toString() => message;
}

String formatApiError(dynamic err) {
  if (err == null) return 'Request failed';
  if (err is String) return err;
  if (err is Map) {
    final fieldErrors = err['fieldErrors'];
    if (fieldErrors is Map) {
      for (final entry in fieldErrors.entries) {
        final msgs = entry.value;
        if (msgs is List && msgs.isNotEmpty) return msgs.first.toString();
        if (msgs is String) return msgs;
      }
    }
    final formErrors = err['formErrors'];
    if (formErrors is List && formErrors.isNotEmpty) {
      return formErrors.first.toString();
    }
  }
  return err.toString();
}

class ApiClient {
  ApiClient({http.Client? client, String? token})
    : _client = client ?? http.Client() {
    _token = token;
  }

  final http.Client _client;
  String? _token;

  void setToken(String? token) => _token = token;

  dynamic _parseBody(String raw) {
    if (raw.isEmpty) return <String, dynamic>{};
    return jsonDecode(raw);
  }

  Future<Map<String, dynamic>> _decode(http.Response res) async {
    dynamic body;
    try {
      body = _parseBody(res.body);
    } catch (_) {
      throw ApiException('Invalid server response (${res.statusCode})');
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (body is Map<String, dynamic>) return body;
      return {'data': body};
    }
    if (body is Map && body['error'] != null) {
      throw ApiException(
        formatApiError(body['error']),
        code: body['code']?.toString(),
        details: Map<String, dynamic>.from(body),
      );
    }
    throw ApiException('Request failed (${res.statusCode})');
  }

  Uri _uri(String path) => Uri.parse('${ApiConfig.baseUrl}$path');

  Map<String, String> get _jsonHeaders => {
    'Content-Type': 'application/json',
    if (_token != null) 'Authorization': 'Bearer $_token',
  };

  Map<String, String> get _authHeaders => {
    if (_token != null) 'Authorization': 'Bearer $_token',
  };

  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> json,
  ) async {
    final res = await _client.post(
      _uri(path),
      headers: _jsonHeaders,
      body: jsonEncode(json),
    );
    return _decode(res);
  }

  Future<Map<String, dynamic>> get(String path) async {
    final res = await _client.get(_uri(path), headers: _authHeaders);
    return _decode(res);
  }

  Future<Map<String, dynamic>> put(
    String path,
    Map<String, dynamic> json,
  ) async {
    final res = await _client.put(
      _uri(path),
      headers: _jsonHeaders,
      body: jsonEncode(json),
    );
    return _decode(res);
  }

  Future<Map<String, dynamic>> patch(
    String path,
    Map<String, dynamic> json,
  ) async {
    final res = await _client.patch(
      _uri(path),
      headers: _jsonHeaders,
      body: jsonEncode(json),
    );
    return _decode(res);
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final res = await _client.delete(_uri(path), headers: _authHeaders);
    return _decode(res);
  }

  Future<List<dynamic>> getList(String path) async {
    final res = await _client.get(_uri(path), headers: _authHeaders);
    dynamic body;
    try {
      body = res.body.isEmpty ? [] : jsonDecode(res.body);
    } catch (_) {
      throw ApiException('Invalid server response (${res.statusCode})');
    }
    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (body is List) return body;
      throw ApiException('Expected list response');
    }
    if (body is Map && body['error'] != null) {
      throw ApiException(formatApiError(body['error']));
    }
    throw ApiException('Request failed (${res.statusCode})');
  }

  /// List endpoint that also reports the unpaginated total (`X-Total-Count`).
  Future<({List<dynamic> items, int total})> getListWithTotal(
    String path,
  ) async {
    final res = await _client.get(_uri(path), headers: _authHeaders);
    dynamic body;
    try {
      body = res.body.isEmpty ? [] : jsonDecode(res.body);
    } catch (_) {
      throw ApiException('Invalid server response (${res.statusCode})');
    }
    if (res.statusCode >= 200 && res.statusCode < 300 && body is List) {
      final total =
          int.tryParse(res.headers['x-total-count'] ?? '') ?? body.length;
      return (items: body, total: total);
    }
    if (body is Map && body['error'] != null) {
      throw ApiException(formatApiError(body['error']));
    }
    throw ApiException('Request failed (${res.statusCode})');
  }

  /// Multipart upload for Excel/PDF statement import.
  Future<Map<String, dynamic>> uploadStatementFile({
    required String endpoint,
    required String fileName,
    required List<int> bytes,
    required String accountId,
    bool incremental = true,
    bool replace = false,
    bool dryRun = false,
    String? password,
    Map<String, int>? columns,
    List<Map<String, dynamic>> corrections = const [],
  }) async {
    final req = http.MultipartRequest('POST', _uri(endpoint));
    req.headers.addAll(_authHeaders);
    req.fields['accountId'] = accountId;
    req.fields['incremental'] = incremental.toString();
    req.fields['replace'] = replace.toString();
    req.fields['dryRun'] = dryRun.toString();
    if (password != null && password.isNotEmpty) {
      req.fields['password'] = password;
    }
    if (columns != null) req.fields['columns'] = jsonEncode(columns);
    if (corrections.isNotEmpty) {
      req.fields['corrections'] = jsonEncode(corrections);
    }
    req.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: fileName),
    );
    final streamed = await _client.send(req);
    final res = await http.Response.fromStream(streamed);
    return _decode(res);
  }

  /// Generic multipart upload (one `file` part plus text fields).
  Future<Map<String, dynamic>> uploadMultipart({
    required String endpoint,
    required String fileName,
    required List<int> bytes,
    Map<String, String> fields = const {},
  }) async {
    final req = http.MultipartRequest('POST', _uri(endpoint));
    req.headers.addAll(_authHeaders);
    req.fields.addAll(fields);
    req.files.add(
      http.MultipartFile.fromBytes('file', bytes, filename: fileName),
    );
    final streamed = await _client.send(req);
    final res = await http.Response.fromStream(streamed);
    return _decode(res);
  }
}
