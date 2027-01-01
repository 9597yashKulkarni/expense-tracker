import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';

Widget buildPlatformGoogleButton({
  required bool busy,
  required void Function(String message) onError,
}) {
  return OutlinedButton.icon(
    onPressed: busy
        ? null
        : () async {
            try {
              await GoogleSignIn.instance.authenticate();
            } catch (e) {
              onError(e.toString());
            }
          },
    icon: const Icon(Icons.g_mobiledata, size: 24),
    label: const Padding(
      padding: EdgeInsets.symmetric(vertical: 6),
      child: Text('Continue with Google'),
    ),
  );
}
