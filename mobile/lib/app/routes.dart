import 'package:flutter/material.dart';

abstract final class Routes {
  static const home = '/home';
  static const permissions = '/permissions';
  static const camera = '/camera';
  static const settings = '/settings';
}

/// Trang chủ là gốc; các trang khác nằm trên nó.
void goTo(BuildContext context, String route) {
  final nav = Navigator.of(context);
  if (route == Routes.home) {
    nav.pushNamedAndRemoveUntil(Routes.home, (_) => false);
  } else {
    nav.pushNamed(route);
  }
}
