import '../core/platform/platform_io.dart';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// تهيئة محرك قاعدة البيانات:
/// - أندرويد/iOS: لا نحتاج شيئًا إضافيًا.
/// - ويندوز/لينكس: نفعّل sqflite_common_ffi قبل فتح قاعدة البيانات.
Future<void> initDbFactory() async {
  if (isDesktopPlatform) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
}

/// مجلد حفظ قاعدة البيانات:
/// - أندرويد/iOS: المسار الافتراضي للنظام (يحافظ على كل البيانات السابقة عند التحديث).
/// - ويندوز/لينكس: مجلد بيانات التطبيق الآمن داخل حساب المستخدم.
Future<String> dbDirectory() async {
  if (isDesktopPlatform) {
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir.path;
  }
  return getDatabasesPath();
}
