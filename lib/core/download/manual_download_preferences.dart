/// 手动添加下载「上次保存位置」持久化。
///
/// SharedPreferences JSON 存储；缺失/损坏一律回落到应用下载目录。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

import 'model/manual_download_request.dart';

class ManualDownloadPreferences {
  ManualDownloadPreferences._();

  static const String storageKey = 'manual_download_destination_v1';

  /// 读取上次保存位置；缺失或数据损坏回落应用下载目录。
  static Future<ManualDownloadDestination> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.trim().isEmpty) {
        return const ManualDownloadDestination.appDirectory();
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const ManualDownloadDestination.appDirectory();
      }
      final map = <String, Object?>{
        for (final entry in decoded.entries)
          entry.key.toString(): entry.value,
      };
      return ManualDownloadDestination.fromJson(map);
    } catch (error) {
      debugPrint('ManualDownloadPreferences: 读取失败（回落应用下载目录） - $error');
      return const ManualDownloadDestination.appDirectory();
    }
  }

  /// 保存上次选择的保存位置。
  static Future<void> save(ManualDownloadDestination destination) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(storageKey, jsonEncode(destination.toJson()));
    } catch (error) {
      debugPrint('ManualDownloadPreferences: 保存失败 - $error');
    }
  }

  /// 清除已保存位置。
  static Future<void> reset() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(storageKey);
    } catch (error) {
      debugPrint('ManualDownloadPreferences: 重置失败 - $error');
    }
  }
}
