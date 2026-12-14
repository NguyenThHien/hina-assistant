import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Tuỳ chọn lưu trên máy. Không chứa dữ liệu nhạy cảm.
class AppPrefs extends ChangeNotifier {
  AppPrefs._(this._store);

  static Future<AppPrefs> load() async =>
      AppPrefs._(await SharedPreferences.getInstance());

  final SharedPreferences _store;

  bool get onboarded => _store.getBool('onboarded') ?? false;
  bool get safetyEnabled => _store.getBool('safetyEnabled') ?? true;

  set onboarded(bool v) => _save(_store.setBool('onboarded', v));
  set safetyEnabled(bool v) => _save(_store.setBool('safetyEnabled', v));

  /// Báo thay đổi ngay vì bộ nhớ đệm đã cập nhật; ghi đĩa tiếp tục bất đồng bộ.
  void _save(Future<bool> write) {
    unawaited(write);
    notifyListeners();
  }
}
