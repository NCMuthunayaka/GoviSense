import 'package:flutter/foundation.dart';

import '../network/api_client.dart';

class AppLifecycleStatus {
  const AppLifecycleStatus({
    this.status = 'ok',
    this.minSupportedVersion = '1.0.0',
    this.latestVersion = '1.0.0',
    this.forceUpdate = false,
    this.maintenanceMode = false,
    this.maintenanceBanner,
    this.incidentBanner,
    this.supportEmail = 'support@govisense.lk',
    this.supportPhone = '+94 11 269 4231',
    this.supportHours = 'Mon-Fri 08:30-16:30 SLST',
  });

  final String status;
  final String minSupportedVersion;
  final String latestVersion;
  final bool forceUpdate;
  final bool maintenanceMode;
  final String? maintenanceBanner;
  final String? incidentBanner;
  final String supportEmail;
  final String supportPhone;
  final String supportHours;

  static const String currentAppVersion = '1.0.0';
  static const String currentBuildNumber = '1';

  bool get needsUpdate =>
      forceUpdate || _compareVersions(currentAppVersion, minSupportedVersion) < 0;

  static int _compareVersions(String a, String b) {
    final pa = a.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final pb = b.split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return 0;
  }
}

class AppStatusService extends ChangeNotifier {
  AppStatusService({ApiClient? apiClient}) : _api = apiClient ?? ApiClient();

  static final AppStatusService instance = AppStatusService();

  final ApiClient _api;
  AppLifecycleStatus _status = const AppLifecycleStatus();
  AppLifecycleStatus get status => _status;

  Future<AppLifecycleStatus> refresh() async {
    try {
      final res = await _api.get('/api/app/status');
      if (res.statusCode == 200 && res.data is Map) {
        final m = Map<String, dynamic>.from(res.data as Map);
        final sup = m['support'] is Map
            ? Map<String, dynamic>.from(m['support'] as Map)
            : const <String, dynamic>{};
        _status = AppLifecycleStatus(
          status: m['status']?.toString() ?? 'ok',
          minSupportedVersion:
              m['min_supported_version']?.toString() ?? '1.0.0',
          latestVersion: m['latest_version']?.toString() ?? '1.0.0',
          forceUpdate: m['force_update'] == true,
          maintenanceMode: m['maintenance_mode'] == true,
          maintenanceBanner: m['maintenance_banner']?.toString(),
          incidentBanner: m['incident_banner']?.toString(),
          supportEmail: sup['email']?.toString() ?? 'support@govisense.lk',
          supportPhone: sup['phone']?.toString() ?? '+94 11 269 4231',
          supportHours:
              sup['hours']?.toString() ?? 'Mon-Fri 08:30-16:30 SLST',
        );
        notifyListeners();
      }
    } catch (_) {}
    return _status;
  }

  Future<bool> submitSurvey({
    required int rating,
    required String category,
    String? comment,
    String? username,
    String? role,
  }) async {
    try {
      final res = await _api.post(
        '/api/feedback/survey',
        data: {
          'rating': rating,
          'category': category,
          if (comment != null && comment.trim().isNotEmpty)
            'comment': comment.trim(),
          'app_version':
              '${AppLifecycleStatus.currentAppVersion}+${AppLifecycleStatus.currentBuildNumber}',
          if (username != null && username.isNotEmpty) 'username': username,
          if (role != null && role.isNotEmpty) 'role': role,
        },
      );
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }
}

