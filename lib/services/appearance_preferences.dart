import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:shared_preferences/shared_preferences.dart';

class AppearancePreferences extends ChangeNotifier {
  static const _key = 'app_appearance';

  ThemeMode _mode = ThemeMode.dark;
  ThemeMode get mode => _mode;
  bool _disposed = false;
  bool _hasSelection = false;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed || _hasSelection) return;
    final saved = prefs.getString(_key) == 'light'
        ? ThemeMode.light
        : ThemeMode.dark;
    if (_mode == saved) return;
    _mode = saved;
    notifyListeners();
  }

  Future<void> setMode(ThemeMode mode) async {
    if (mode == ThemeMode.system || _disposed) return;
    _hasSelection = true;
    if (_mode != mode) {
      _mode = mode;
      notifyListeners();
    }
    final prefs = await SharedPreferences.getInstance();
    if (_disposed || mode != _mode) return;
    await prefs.setString(_key, mode.name);
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
