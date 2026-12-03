import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../positioning/rssi_distance_estimator.dart';

/// 当前手机上按标签标识保存连接 RSSI 标定，不能直接跨手机复用。
class DistanceProfileStore {
  String _key(String deviceId) => 'rssi_distance.v1.${Uri.encodeComponent(deviceId)}';

  Future<DistanceCalibration?> load(String deviceId) async {
    final prefs = await SharedPreferences.getInstance();
    final text = prefs.getString(_key(deviceId));
    if (text == null) return null;
    try {
      final data = jsonDecode(text);
      if (data is! Map<String, dynamic> || data['version'] != 1) return null;
      final ref = data['refRssi'];
      final exponent = data['pathLossExponent'];
      if (ref is! num || exponent is! num) return null;
      final value = DistanceCalibration(
        refRssi: ref.toDouble(),
        pathLossExponent: exponent.toDouble(),
        isCalibrated: true,
      );
      return value.isValid ? value : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> save(String deviceId, DistanceCalibration value) async {
    if (!value.isValid || !value.isCalibrated) {
      throw ArgumentError('不能保存无效或未完成的标定');
    }
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(_key(deviceId), jsonEncode({
      'version': 1,
      'refRssi': value.refRssi,
      'pathLossExponent': value.pathLossExponent,
    }));
    if (!saved) throw StateError('标定参数写入失败');
  }

  Future<void> remove(String deviceId) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_key(deviceId))) {
      throw StateError('标定参数清除失败');
    }
  }
}
