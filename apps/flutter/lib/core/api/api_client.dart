import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_config.dart';

class ApiException implements Exception {
  ApiException(this.message);
  final String message;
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
  ApiClient({http.Client? client, String? token}) : _client = client ?? http.Client() {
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
      throw ApiException(formatApiError(body['error']));
    }
    throw ApiException('Request failed (${res.statusCode})');
  }

  Uri _uri(String path) => Uri.parse('${ApiConfig.baseUrl}$path');

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (_token != null) 'Authorization': 'Bearer $_token',
      };

  Future<Map<String, dynamic>> post(String path, Map<String, dynamic> json) async {
    final res = await _client.post(_uri(path), headers: _headers, body: jsonEncode(json));
    return _decode(res);
  }

  Future<Map<String, dynamic>> get(String path) async {
    final res = await _client.get(_uri(path), headers: _headers);
    return _decode(res);
  }

  Future<Map<String, dynamic>> put(String path, Map<String, dynamic> json) async {
    final res = await _client.put(_uri(path), headers: _headers, body: jsonEncode(json));
    return _decode(res);
  }

  Future<Map<String, dynamic>> patch(String path, Map<String, dynamic> json) async {
    final res = await _client.patch(_uri(path), headers: _headers, body: jsonEncode(json));
    return _decode(res);
  }

  Future<Map<String, dynamic>> delete(String path) async {
    final res = await _client.delete(_uri(path), headers: _headers);
    return _decode(res);
  }

  Future<List<dynamic>> getList(String path) async {
    final res = await _client.get(_uri(path), headers: _headers);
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
}
