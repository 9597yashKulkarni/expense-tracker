import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_config.dart';

class ApiException implements Exception {
  ApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({http.Client? client, String? token}) : _client = client ?? http.Client() {
    _token = token;
  }

  final http.Client _client;
  String? _token;

  void setToken(String? token) => _token = token;

  Future<Map<String, dynamic>> _decode(http.Response res) async {
    final body = res.body.isEmpty ? <String, dynamic>{} : jsonDecode(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (body is Map<String, dynamic>) return body;
      return {'data': body};
    }
    if (body is Map && body['error'] != null) {
      final err = body['error'];
      throw ApiException(err is String ? err : 'Request failed');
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
    final body = res.body.isEmpty ? [] : jsonDecode(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      if (body is List) return body;
      throw ApiException('Expected list response');
    }
    if (body is Map && body['error'] != null) {
      throw ApiException('${body['error']}');
    }
    throw ApiException('Request failed (${res.statusCode})');
  }
}
