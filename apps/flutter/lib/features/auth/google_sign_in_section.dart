import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:provider/provider.dart';

import '../../core/auth/auth_state.dart';
import 'google_button_stub.dart' if (dart.library.js_interop) 'google_button_web.dart';

class GoogleSignInSection extends StatefulWidget {
  const GoogleSignInSection({super.key, required this.onError});

  final void Function(String? error) onError;

  @override
  State<GoogleSignInSection> createState() => _GoogleSignInSectionState();
}

class _GoogleSignInSectionState extends State<GoogleSignInSection> {
  static Future<void>? _initFuture;
  static String? _initializedClientId;

  StreamSubscription<GoogleSignInAuthenticationEvent>? _sub;
  String? _clientId;
  bool _ready = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _setup();
  }

  Future<void> _setup() async {
    final auth = context.read<AuthState>();
    final cid = await auth.loadAuthConfig();
    if (!mounted) return;
    if (cid == null || cid.isEmpty) {
      setState(() {
        _clientId = null;
        _ready = true;
      });
      return;
    }
    try {
      if (_initFuture == null || _initializedClientId != cid) {
        _initializedClientId = cid;
        _initFuture = GoogleSignIn.instance.initialize(clientId: cid);
      }
      await _initFuture;
      if (!mounted) return;
      _sub = GoogleSignIn.instance.authenticationEvents.listen(
        _onAuthEvent,
        onError: (Object e) {
          if (mounted) widget.onError('Google sign-in failed: $e');
        },
      );
      setState(() {
        _clientId = cid;
        _ready = true;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _clientId = null;
          _ready = true;
        });
        widget.onError('Could not initialize Google sign-in: $e');
      }
    }
  }

  Future<void> _onAuthEvent(GoogleSignInAuthenticationEvent event) async {
    if (event is! GoogleSignInAuthenticationEventSignIn) return;
    final idToken = event.user.authentication.idToken;
    if (idToken == null || idToken.isEmpty) {
      widget.onError('Google did not return an ID token.');
      return;
    }
    setState(() => _busy = true);
    widget.onError(null);
    try {
      await context.read<AuthState>().loginWithGoogle(idToken);
      if (mounted) context.go('/');
    } catch (e) {
      if (mounted) widget.onError(e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        Row(
          children: [
            const Expanded(child: Divider()),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                'or',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
            ),
            const Expanded(child: Divider()),
          ],
        ),
        const SizedBox(height: 16),
        if (_clientId != null)
          buildPlatformGoogleButton(
            busy: _busy,
            onError: (msg) => widget.onError(msg),
          )
        else
          OutlinedButton.icon(
            onPressed: () => widget.onError(
              'Set GOOGLE_CLIENT_ID in apps/api_django/.env and restart the API to enable Google sign-in.',
            ),
            icon: const Icon(Icons.g_mobiledata, size: 24),
            label: const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text('Continue with Google'),
            ),
          ),
      ],
    );
  }
}
