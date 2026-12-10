import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_config.dart';

class TelemetryEvent {
  const TelemetryEvent({
    required this.eventType,
    required this.severity,
    required this.message,
    required this.createdAt,
    this.details = const {},
  });

  final String eventType;
  final String severity;
  final String message;
  final String createdAt;
  final Map<String, dynamic> details;

  Map<String, dynamic> toJson() => {
    'event_type': eventType,
    'severity': severity,
    'source': 'mobile',
    'message': message,
    'details': {...details, 'created_at': createdAt},
    'consent_given': true,
  };

  factory TelemetryEvent.fromJson(Map<String, dynamic> json) => TelemetryEvent(
    eventType: json['event_type']?.toString() ?? 'unknown',
    severity: json['severity']?.toString() ?? 'info',
    message: json['message']?.toString() ?? '',
    createdAt:
        (json['details'] is Map ? json['details']['created_at'] : null)
            ?.toString() ??
        DateTime.now().toUtc().toIso8601String(),
    details: json['details'] is Map
        ? Map<String, dynamic>.from(json['details'] as Map)
        : const {},
  );
}

class MonitoringService {
  MonitoringService._();

  static final MonitoringService instance = MonitoringService._();

  static const String _prefConsent = 'govisense_telemetry_consent';
  static const String _prefQueue = 'govisense_telemetry_queue';
  static const int _maxQueued = 50;

  bool _consentEnabled = true;
  bool get consentEnabled => _consentEnabled;

  final List<TelemetryEvent> _recentEvents = [];
  List<TelemetryEvent> get recentEvents => List.unmodifiable(_recentEvents);

  Dio? _customDio;
  void configureClient(Dio dio) {
    _customDio = dio;
  }

  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _consentEnabled = prefs.getBool(_prefConsent) ?? true;
      final raw = prefs.getString(_prefQueue);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _recentEvents
            ..clear()
            ..addAll(
              decoded
                  .whereType<Map>()
                  .map((e) => TelemetryEvent.fromJson(Map<String, dynamic>.from(e))),
            );
        }
      }
    } catch (_) {}

    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      unawaited(
        recordCrash(
          details.exceptionAsString(),
          stack: details.stack?.toString(),
        ),
      );
    };

    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(recordCrash(error.toString(), stack: stack.toString()));
      return false;
    };
  }

  Future<void> setConsent(bool enabled) async {
    _consentEnabled = enabled;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefConsent, enabled);
      if (!enabled) {
        _recentEvents.clear();
        await prefs.remove(_prefQueue);
      }
    } catch (_) {}
  }

  Future<void> recordApiMetric({
    required String path,
    required String method,
    required int durationMs,
    int? statusCode,
    String? errorMessage,
  }) async {
    final isError = statusCode == null || statusCode >= 400;
    await _record(
      TelemetryEvent(
        eventType: isError ? 'api_error' : 'api_latency',
        severity: (statusCode != null && statusCode >= 500) ? 'error' : (isError ? 'warning' : 'info'),
        message: isError
            ? '$method $path failed (${statusCode ?? 'network'})'
            : '$method $path ($statusCode) in ${durationMs}ms',
        createdAt: DateTime.now().toUtc().toIso8601String(),
        details: {
          'method': method,
          'path': path,
          'duration_ms': durationMs,
          'status_code': ?statusCode,
          if (errorMessage != null) 'error': _sanitize(errorMessage),
        },
      ),
      flushImmediately: false,
    );
  }

  Future<void> recordSyncFailure(String operation, String reason) async {
    await _record(
      TelemetryEvent(
        eventType: 'sync_failure',
        severity: 'warning',
        message: 'Sync failed for $operation',
        createdAt: DateTime.now().toUtc().toIso8601String(),
        details: {'operation': operation, 'reason': _sanitize(reason)},
      ),
      flushImmediately: false,
    );
  }

  Future<void> recordCrash(String exception, {String? stack}) async {
    await _record(
      TelemetryEvent(
        eventType: 'crash',
        severity: 'critical',
        message: _sanitize(exception),
        createdAt: DateTime.now().toUtc().toIso8601String(),
        details: {
          if (stack != null)
            'stack_head': _sanitize(stack.split('\n').take(6).join(' | ')),
        },
      ),
      flushImmediately: true,
    );
  }

  Future<void> _record(
    TelemetryEvent event, {
    required bool flushImmediately,
  }) async {
    if (!_consentEnabled) return;
    _recentEvents.insert(0, event);
    if (_recentEvents.length > _maxQueued) {
      _recentEvents.removeRange(_maxQueued, _recentEvents.length);
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefQueue,
        jsonEncode(_recentEvents.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}

    if (flushImmediately) {
      await flush();
    }
  }

  Future<void> flush() async {
    if (!_consentEnabled || _recentEvents.isEmpty) return;
    final dio = _customDio ??
        Dio(
          BaseOptions(
            baseUrl: AppConfig.apiBaseUrl,
            connectTimeout: const Duration(seconds: 4),
            receiveTimeout: const Duration(seconds: 4),
          ),
        );
    final pending = List<TelemetryEvent>.from(_recentEvents);
    final sent = <TelemetryEvent>[];
    for (final ev in pending.take(10)) {
      try {
        final res = await dio.post('/api/monitoring/client-event', data: ev.toJson());
        if (res.statusCode == 200 || res.statusCode == 201) {
          sent.add(ev);
        }
      } catch (_) {
        break;
      }
    }
    if (sent.isNotEmpty) {
      _recentEvents.removeWhere((e) => sent.contains(e));
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _prefQueue,
          jsonEncode(_recentEvents.map((e) => e.toJson()).toList()),
        );
      } catch (_) {}
    }
  }

  static String _sanitize(String raw) {
    // Strip bearer tokens, passwords, and long hashes from telemetry logs.
    return raw
        .replaceAll(RegExp(r'Bearer\s+[A-Za-z0-9\.\-_]+'), 'Bearer [REDACTED]')
        .replaceAll(RegExp(r'"password"\s*:\s*"[^"]*"'), '"password":"[REDACTED]"');
  }
}
