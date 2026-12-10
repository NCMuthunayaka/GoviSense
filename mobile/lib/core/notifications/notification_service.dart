import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/auth/data/auth_repository.dart';
import '../../features/farmer/data/farmer_repository.dart';
import '../network/api_client.dart';

class NotificationPreferences {
  const NotificationPreferences({
    this.alertsEnabled = true,
    this.marketAlerts = true,
    this.weatherAlerts = true,
    this.officerAlerts = true,
  });

  final bool alertsEnabled;
  final bool marketAlerts;
  final bool weatherAlerts;
  final bool officerAlerts;

  NotificationPreferences copyWith({
    bool? alertsEnabled,
    bool? marketAlerts,
    bool? weatherAlerts,
    bool? officerAlerts,
  }) => NotificationPreferences(
    alertsEnabled: alertsEnabled ?? this.alertsEnabled,
    marketAlerts: marketAlerts ?? this.marketAlerts,
    weatherAlerts: weatherAlerts ?? this.weatherAlerts,
    officerAlerts: officerAlerts ?? this.officerAlerts,
  );

  Map<String, dynamic> toJson() => {
    'alerts_enabled': alertsEnabled,
    'market_alerts': marketAlerts,
    'weather_alerts': weatherAlerts,
    'officer_alerts': officerAlerts,
  };

  factory NotificationPreferences.fromJson(Map<String, dynamic> json) =>
      NotificationPreferences(
        alertsEnabled: json['alerts_enabled'] != false,
        marketAlerts: json['market_alerts'] != false,
        weatherAlerts: json['weather_alerts'] != false,
        officerAlerts: json['officer_alerts'] != false,
      );
}

class NotificationService extends ChangeNotifier {
  NotificationService({ApiClient? apiClient}) : _client = apiClient ?? ApiClient();

  static final NotificationService instance = NotificationService();

  static const String _prefDeviceToken = 'govisense_push_device_token';
  static const String _prefSettings = 'govisense_notification_prefs';

  final ApiClient _client;
  Timer? _pollTimer;
  String? _deviceToken;
  String? _pendingDeepLinkAlertId;
  NotificationPreferences _prefs = const NotificationPreferences();

  NotificationPreferences get preferences => _prefs;
  String? get deviceToken => _deviceToken;
  String? get pendingDeepLinkAlertId => _pendingDeepLinkAlertId;

  String consumeDeepLinkAlertId() {
    final id = _pendingDeepLinkAlertId ?? '';
    _pendingDeepLinkAlertId = null;
    return id;
  }

  void handleDeepLinkUri(Uri uri) {
    final alertId = uri.queryParameters['id'];
    if (alertId != null && alertId.isNotEmpty) {
      _pendingDeepLinkAlertId = alertId;
      notifyListeners();
    }
  }

  Future<void> initForAuthenticatedUser() async {
    await _loadPrefs();
    await registerDeviceToken();
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      if (AuthRepository.instance.authenticated && _prefs.alertsEnabled) {
        unawaited(FarmerRepository.instance.refreshAlerts());
      }
    });
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefSettings);
      if (raw != null && raw.isNotEmpty) {
        _prefs = NotificationPreferences.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        );
      }
      _deviceToken = prefs.getString(_prefDeviceToken);
      if (_deviceToken == null || _deviceToken!.isEmpty) {
        final rand = Random.secure();
        final suffix = List.generate(
          16,
          (_) => rand.nextInt(16).toRadixString(16),
        ).join();
        _deviceToken = 'gs-dev-$suffix';
        await prefs.setString(_prefDeviceToken, _deviceToken!);
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> registerDeviceToken() async {
    if (!AuthRepository.instance.authenticated) return;
    if (_deviceToken == null || _deviceToken!.isEmpty) {
      await _loadPrefs();
    }
    final platform = kIsWeb
        ? 'web'
        : defaultTargetPlatform == TargetPlatform.iOS
        ? 'ios'
        : 'android';
    try {
      await _client.post(
        '/api/notifications/device-token',
        data: {
          'device_token': _deviceToken ?? 'gs-dev-fallback',
          'platform': platform,
          ..._prefs.toJson(),
        },
      );
    } catch (_) {}
  }

  Future<void> unregisterDeviceToken() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    if (_deviceToken == null || _deviceToken!.isEmpty) return;
    try {
      await _client.delete(
        '/api/notifications/device-token',
        queryParameters: {'device_token': _deviceToken},
      );
    } catch (_) {}
  }

  Future<void> updatePreferences(NotificationPreferences updated) async {
    _prefs = updated;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefSettings, jsonEncode(updated.toJson()));
    } catch (_) {}
    if (AuthRepository.instance.authenticated) {
      try {
        await _client.put(
          '/api/notifications/preferences',
          data: updated.toJson(),
        );
      } catch (_) {}
    }
  }
}

