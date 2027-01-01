import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';

class AuthState extends ChangeNotifier {
  AuthState(this._api);

  final ApiClient _api;
  static const _tokenKey = 'expense_token';

  Map<String, dynamic>? _user;
  bool _loading = true;
  String? _googleClientId;
  bool _configLoaded = false;

  Map<String, dynamic>? get user => _user;
  bool get isAuthenticated => _user != null;
  bool get loading => _loading;
  String? get googleClientId => _googleClientId;

  Future<String?> loadAuthConfig() async {
    if (_configLoaded) return _googleClientId;
    try {
      final res = await _api.get('/auth/config');
      final cid = res['googleClientId'];
      _googleClientId = (cid is String && cid.isNotEmpty) ? cid : null;
    } catch (_) {
      _googleClientId = null;
    }
    _configLoaded = true;
    notifyListeners();
    return _googleClientId;
  }

  Future<void> bootstrap() async {
    _loading = true;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_tokenKey);
    if (token == null) {
      _user = null;
      _loading = false;
      notifyListeners();
      return;
    }
    _api.setToken(token);
    try {
      _user = await _api.get('/me');
    } catch (_) {
      await prefs.remove(_tokenKey);
      _api.setToken(null);
      _user = null;
    }
    _loading = false;
    notifyListeners();
  }

  Future<void> login(String email, String password) async {
    final res = await _api.post('/auth/login', {
      'email': email,
      'password': password,
    });
    await _persistSession(res);
  }

  Future<void> loginWithGoogle(String idToken) async {
    final res = await _api.post('/auth/google', {
      'idToken': idToken,
    });
    await _persistSession(res);
  }

  Future<void> register(
    String email,
    String password,
    String displayName,
  ) async {
    final res = await _api.post('/auth/register', {
      'email': email,
      'password': password,
      'displayName': displayName,
    });
    await _persistSession(res);
  }

  Future<void> _persistSession(Map<String, dynamic> res) async {
    final token = res['token'] as String;
    final u = res['user'] as Map<String, dynamic>;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, token);
    _api.setToken(token);
    _user = {
      'id': u['id'],
      'email': u['email'],
      'displayName': u['displayName'],
    };
    notifyListeners();
  }

  Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    _api.setToken(null);
    _user = null;
    notifyListeners();
  }
}
