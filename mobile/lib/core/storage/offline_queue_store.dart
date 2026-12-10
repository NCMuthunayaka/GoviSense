import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../features/farmer/models/harvest_report.dart';
import '../../features/farmer/models/planting_report.dart';

class PendingAlertAction {
  const PendingAlertAction({
    required this.clientId,
    required this.actionType, // 'acknowledge' | 'ask_officer'
    required this.alertId,
    required this.farmerId,
    this.question,
    this.syncState = 'saved_locally',
    this.retryCount = 0,
    this.lastError,
  });

  final String clientId;
  final String actionType;
  final String alertId;
  final String farmerId;
  final String? question;
  final String syncState;
  final int retryCount;
  final String? lastError;

  PendingAlertAction copyWith({
    String? syncState,
    int? retryCount,
    String? lastError,
    bool clearError = false,
  }) {
    return PendingAlertAction(
      clientId: clientId,
      actionType: actionType,
      alertId: alertId,
      farmerId: farmerId,
      question: question,
      syncState: syncState ?? this.syncState,
      retryCount: retryCount ?? this.retryCount,
      lastError: clearError ? null : (lastError ?? this.lastError),
    );
  }

  Map<String, dynamic> toJson() => {
    'client_id': clientId,
    'action_type': actionType,
    'alert_id': alertId,
    'farmer_id': farmerId,
    'question': question,
    'sync_state': syncState,
    'retry_count': retryCount,
    'last_error': lastError,
  };

  factory PendingAlertAction.fromJson(Map<String, dynamic> json) =>
      PendingAlertAction(
        clientId: json['client_id']?.toString() ?? '',
        actionType: json['action_type']?.toString() ?? 'acknowledge',
        alertId: json['alert_id']?.toString() ?? '',
        farmerId: json['farmer_id']?.toString() ?? '',
        question: json['question']?.toString(),
        syncState: json['sync_state']?.toString() ?? 'saved_locally',
        retryCount: (json['retry_count'] as num?)?.toInt() ?? 0,
        lastError: json['last_error']?.toString(),
      );
}

class OfflineQueueStore {
  OfflineQueueStore._();

  static final OfflineQueueStore instance = OfflineQueueStore._();

  static const String _keyPlantingReports = 'govisense_offline_planting_reports_v1';
  static const String _keyHarvestReports = 'govisense_offline_harvest_reports_v1';
  static const String _keyAlertActions = 'govisense_offline_alert_actions_v1';
  static const String _keyDraftForm = 'govisense_draft_form_v1';

  Future<List<PlantingReport>> loadPlantingReports() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyPlantingReports);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => PlantingReport.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> savePlantingReports(List<PlantingReport> reports) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _keyPlantingReports,
        jsonEncode(reports.map((r) => r.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<List<HarvestReport>> loadHarvestReports() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyHarvestReports);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => HarvestReport.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveHarvestReports(List<HarvestReport> reports) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _keyHarvestReports,
        jsonEncode(reports.map((r) => r.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<List<PendingAlertAction>> loadPendingAlertActions() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyAlertActions);
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => PendingAlertAction.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> savePendingAlertActions(List<PendingAlertAction> actions) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _keyAlertActions,
        jsonEncode(actions.map((a) => a.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> saveFormDraft(String formId, Map<String, dynamic> data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyDraftForm);
      final map = raw != null && raw.isNotEmpty
          ? Map<String, dynamic>.from(jsonDecode(raw) as Map)
          : <String, dynamic>{};
      map[formId] = {...data, 'saved_at': DateTime.now().toUtc().toIso8601String()};
      await prefs.setString(_keyDraftForm, jsonEncode(map));
    } catch (_) {}
  }

  Future<Map<String, dynamic>?> loadFormDraft(String formId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyDraftForm);
      if (raw == null || raw.isEmpty) return null;
      final map = jsonDecode(raw);
      if (map is! Map || map[formId] is! Map) return null;
      return Map<String, dynamic>.from(map[formId] as Map);
    } catch (_) {
      return null;
    }
  }

  Future<void> clearFormDraft(String formId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_keyDraftForm);
      if (raw == null || raw.isEmpty) return;
      final map = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      map.remove(formId);
      await prefs.setString(_keyDraftForm, jsonEncode(map));
    } catch (_) {}
  }
}

