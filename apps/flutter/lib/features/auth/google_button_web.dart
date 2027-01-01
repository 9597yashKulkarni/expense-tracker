import 'package:flutter/material.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:google_sign_in_web/google_sign_in_web.dart' as web;

Widget buildPlatformGoogleButton({
  required bool busy,
  required void Function(String message) onError,
}) {
  final plugin = GoogleSignInPlatform.instance as web.GoogleSignInPlugin;
  return AbsorbPointer(
    absorbing: busy,
    child: Opacity(
      opacity: busy ? 0.5 : 1.0,
      child: SizedBox(
        height: 44,
        child: plugin.renderButton(
          configuration: web.GSIButtonConfiguration(
            type: web.GSIButtonType.standard,
            theme: web.GSIButtonTheme.outline,
            size: web.GSIButtonSize.large,
            text: web.GSIButtonText.continueWith,
            shape: web.GSIButtonShape.rectangular,
          ),
        ),
      ),
    ),
  );
}
