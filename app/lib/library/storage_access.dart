import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';

/// Makes sure the app may read CBZ files from shared storage.
///
/// Android 11+ only lets apps read non-media files (like .cbz) anywhere on
/// shared storage with "All files access"; older Android uses the classic
/// storage permission. Desktop needs nothing.
Future<bool> ensureStorageAccess() async {
  if (!Platform.isAndroid) return true;
  final sdk = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
  if (sdk >= 30) {
    if (await Permission.manageExternalStorage.isGranted) return true;
    return (await Permission.manageExternalStorage.request()).isGranted;
  }
  if (await Permission.storage.isGranted) return true;
  return (await Permission.storage.request()).isGranted;
}

Future<void> openPermissionSettings() => openAppSettings();
