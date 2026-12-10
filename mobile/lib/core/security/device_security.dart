import 'package:flutter/services.dart';

class DeviceIntegrityReport {
  const DeviceIntegrityReport({
    required this.isRooted,
    required this.isDebuggable,
    required this.secureScreenActive,
  });

  final bool isRooted;
  final bool isDebuggable;
  final bool secureScreenActive;
}

class DeviceSecurity {
  DeviceSecurity._();

  static const MethodChannel _channel = MethodChannel(
    'lk.govisense.mobile/security',
  );

  static bool _secureScreenActive = false;
  static bool get secureScreenActive => _secureScreenActive;

  static Future<bool> setSecureScreen(bool enabled) async {
    _secureScreenActive = enabled;
    try {
      final result = await _channel.invokeMethod<bool>(
        'setSecureScreen',
        {'enabled': enabled},
      );
      return result ?? enabled;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<DeviceIntegrityReport> checkIntegrity() async {
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'checkDeviceIntegrity',
      );
      return DeviceIntegrityReport(
        isRooted: map?['isRooted'] == true,
        isDebuggable: map?['isDebuggable'] == true,
        secureScreenActive: _secureScreenActive,
      );
    } on MissingPluginException {
      return DeviceIntegrityReport(
        isRooted: false,
        isDebuggable: false,
        secureScreenActive: _secureScreenActive,
      );
    } on PlatformException {
      return DeviceIntegrityReport(
        isRooted: false,
        isDebuggable: false,
        secureScreenActive: _secureScreenActive,
      );
    }
  }
}

