import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/monitoring/monitoring_service.dart';
import '../../../core/storage/offline_queue_store.dart';
import '../../auth/data/auth_repository.dart';
import '../models/crop_item.dart';
import '../models/farmer_alert.dart';
import '../models/farmer_profile.dart';
import '../models/harvest_report.dart';
import '../models/market_price_item.dart';
import '../models/planting_report.dart';
import '../services/farmer_api_service.dart';

class FarmerRepository extends ChangeNotifier {
  FarmerRepository({FarmerApiService? apiService})
    : _apiService = apiService ?? FarmerApiService() {
    _initData();
  }

  static final FarmerRepository instance = FarmerRepository();

  final FarmerApiService _apiService;
  final Set<String> _syncingIds = {};
  final Set<String> _syncingHarvestIds = {};
  Timer? _retryTimer;
  int _localReportSequence = 0;

  late List<CropItem> _crops;
  List<Map<String, String>> _supportedCrops = [];
  late List<PlantingReport> _reports;
  late List<HarvestReport> _harvestReports;
  late List<PendingAlertAction> _pendingAlertActions;
  late List<FarmerAlert> _alerts;
  late List<MarketPriceItem> _marketPrices;
  late FarmerProfile _profile;

  bool _isLoadingApi = false;
  bool _isLiveConnected = false;
  bool _offlineHydrated = false;
  bool _disposed = false;
  bool _profileConsentGiven = true;
  String _profileLanguage = 'si';
  Future<void>? _hydrationFuture;
  RecommendationBatch? _lastBatch;

  @override
  void notifyListeners() {
    if (!_disposed) {
      super.notifyListeners();
    }
  }

  bool get profileConsentGiven => _profileConsentGiven;
  String get profileLanguage => _profileLanguage;

  List<CropItem> get crops => List.unmodifiable(_crops);
  List<Map<String, String>> get supportedCrops =>
      List.unmodifiable(_supportedCrops);
  List<PlantingReport> get reports => List.unmodifiable(_reports);
  List<HarvestReport> get harvestReports => List.unmodifiable(_harvestReports);
  List<PendingAlertAction> get pendingAlertActions =>
      List.unmodifiable(_pendingAlertActions);
  List<FarmerAlert> get alerts => List.unmodifiable(_alerts);
  List<MarketPriceItem> get marketPrices => List.unmodifiable(_marketPrices);
  FarmerProfile get profile => _profile;
  bool get isLoadingApi => _isLoadingApi;
  bool get isLiveConnected => _isLiveConnected;
  bool get isUsingOfflineFallback => !_isLiveConnected;
  RecommendationBatch? get recommendationMeta => _lastBatch;
  String? get profileSaveError => _apiService.lastProfileSaveError;
  List<PlantingReport> get pendingReports =>
      _reports.where((r) => r.status != 'verified').toList();

  int get totalPendingSyncCount =>
      pendingReports.length +
      _harvestReports.where((h) => !h.isVerified).length +
      _pendingAlertActions.length;

  int get unreadAlertsCount => _alerts.where((a) => !a.isRead).length;

  List<HarvestReport> harvestReportsForPlanting(String plantingReportId) =>
      _harvestReports
          .where((h) => h.plantingReportId == plantingReportId)
          .toList();

  String get decPriceSummary {
    if (_marketPrices.isNotEmpty) {
      final p1 = _marketPrices[0];
      final part1 = '${p1.economicCenterEn}: ${p1.cropEn} ${p1.wholesalePrice}';
      if (_marketPrices.length > 1) {
        final p2 = _marketPrices[1];
        return '$part1 · ${p2.cropEn} ${p2.wholesalePrice}';
      }
      return part1;
    }
    return 'Live market prices unavailable';
  }

  void _initData() {
    final user = AuthRepository.instance;
    _profile = const FarmerProfile(
      farmerId: '',
      name: '',
      district: '',
      division: '',
      totalLandAcres: 0,
      primaryCrop: '',
      lastSyncTime: '',
    );
    _profile = _profile.copyWith(
      farmerId: user.pseudonymousId ?? user.username ?? '',
      name: user.name ?? '',
      district: user.district ?? '',
      totalLandAcres: 0,
    );
    _crops = <CropItem>[];
    _supportedCrops = [];
    _reports = <PlantingReport>[];
    _harvestReports = <HarvestReport>[];
    _pendingAlertActions = <PendingAlertAction>[];
    _alerts = <FarmerAlert>[];
    _marketPrices = <MarketPriceItem>[];
  }

  Future<void> restoreOfflineState() {
    if (_offlineHydrated) return Future.value();
    return _hydrationFuture ??= _performRestoreOfflineState();
  }

  Future<void> _performRestoreOfflineState() async {
    try {
      final storedPlantings = await OfflineQueueStore.instance
          .loadPlantingReports();
      final storedHarvests = await OfflineQueueStore.instance
          .loadHarvestReports();
      final storedActions = await OfflineQueueStore.instance
          .loadPendingAlertActions();

      if (storedPlantings.isNotEmpty) {
        final merged = <PlantingReport>[..._reports];
        for (final item in storedPlantings) {
          final normalized = item.syncState == 'sending'
              ? item.copyWith(syncState: 'saved_locally')
              : item;
          if (!merged.any(
            (r) =>
                r.clientId == normalized.clientId ||
                (normalized.id.isNotEmpty && r.id == normalized.id),
          )) {
            merged.add(normalized);
          }
        }
        _reports = merged;
      }

      if (storedHarvests.isNotEmpty) {
        final mergedH = <HarvestReport>[..._harvestReports];
        for (final item in storedHarvests) {
          final normalized = item.syncState == 'sending'
              ? item.copyWith(syncState: 'saved_locally')
              : item;
          if (!mergedH.any((h) => h.clientId == normalized.clientId)) {
            mergedH.add(normalized);
          }
        }
        _harvestReports = mergedH;
      }

      if (storedActions.isNotEmpty) {
        _pendingAlertActions = storedActions;
      }

      if (totalPendingSyncCount > 0) {
        _ensureRetryScheduler();
      }
      _offlineHydrated = true;
      notifyListeners();
    } finally {
      _hydrationFuture = null;
    }
  }

  void _ensureRetryScheduler() {
    if (_retryTimer != null || totalPendingSyncCount == 0) return;
    _retryTimer = Timer.periodic(const Duration(seconds: 45), (_) {
      if (totalPendingSyncCount > 0) {
        unawaited(syncAllPending());
      } else {
        _retryTimer?.cancel();
        _retryTimer = null;
      }
    });
  }

  Future<void> _persistAllQueues() async {
    await OfflineQueueStore.instance.savePlantingReports(_reports);
    await OfflineQueueStore.instance.saveHarvestReports(_harvestReports);
    await OfflineQueueStore.instance.savePendingAlertActions(
      _pendingAlertActions,
    );
  }

  /// Synchronize authenticated user profile and trigger live telemetry refresh
  void syncWithAuthUser({
    required String username,
    String? fullName,
    String? district,
    String? pseudonymousId,
    double? totalLandAcres,
  }) {
    if (pseudonymousId != null && pseudonymousId != _profile.farmerId) {
      resetToGuest();
    }
    final effName = (fullName != null && fullName.isNotEmpty)
        ? fullName
        : (username.isNotEmpty ? username : _profile.name);
    final effDist = (district != null && district.isNotEmpty)
        ? district
        : _profile.district;
    _profile = _profile.copyWith(
      farmerId: pseudonymousId ?? _profile.farmerId,
      name: effName,
      district: effDist,
      division: _profile.division,
      totalLandAcres: totalLandAcres ?? _profile.totalLandAcres,
      lastSyncTime: 'Just now',
    );
    notifyListeners();
    unawaited(restoreOfflineState().then((_) => refreshReportHistory()));
    unawaited(refreshRecommendations());
    refreshAlerts();
    refreshMarketPrices();
  }

  /// Loads saved farmer profile from GET /api/farmer/profile instead of relying on defaults.
  Future<void>? _profileLoad;
  bool _profileLoaded = false;

  Future<void> loadSavedProfile() {
    if (_profileLoaded || _profile.farmerId.isEmpty) return Future.value();
    return _profileLoad ??= _loadSavedProfile().whenComplete(
      () => _profileLoad = null,
    );
  }

  Future<void> _loadSavedProfile() async {
    final farmerId = _profile.farmerId;
    try {
      final saved = await _apiService.getFarmerProfile(farmerId: farmerId);
      if (saved == null || _disposed || farmerId != _profile.farmerId) return;
      final ha = (saved['total_land_ha'] as num?)?.toDouble();
      final acres = ha != null && ha > 0
          ? double.parse((ha * 2.47105).toStringAsFixed(2))
          : null;
      final irr = (saved['irrigation_type'] ?? saved['irrigation_code'] ?? '')
          .toString()
          .toLowerCase();
      final ph = (saved['soil_ph'] as num?)?.toDouble();
      final dist = saved['district']?.toString();
      final div = saved['divisional_secretariat']?.toString();
      final lang =
          saved['lang_code']?.toString() ?? saved['language']?.toString();
      if (saved['consent_given'] is bool) {
        _profileConsentGiven = saved['consent_given'] == true;
      }
      if (lang != null && lang.isNotEmpty) {
        _profileLanguage = lang;
      }
      _profile = _profile.copyWith(
        district: (dist != null && dist.isNotEmpty) ? dist : null,
        division: (div != null && div.isNotEmpty) ? div : null,
        totalLandAcres: acres,
        isRainfed: irr.isNotEmpty ? irr == 'rainfed' : null,
        soilPh: (ph != null && ph >= 0 && ph <= 14) ? ph : null,
        clearSoilPh: ph == null,
        waterSource: saved['water_source'] as String?,
        waterReliability: saved['water_reliability'] as String?,
        plantingMonth: saved['planting_month'] as int?,
        soilType: (saved['soil_code'] ?? saved['soil_type']) as String?,
        clearSoilType: saved['soil_type'] == null,
        conditionsConfirmed: saved['conditions_confirmed'] == true,
        lastSyncTime: 'Profile synced',
      );
      _profileLoaded = true;
      notifyListeners();
    } catch (_) {}
  }

  /// Reset to clean guest state on logout
  void resetToGuest() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _offlineHydrated = false;
    _hydrationFuture = null;
    _lastBatch = null;
    _profileLoad = null;
    _profileLoaded = false;
    _recommendationGeneration++;
    _initData();
    notifyListeners();
  }

  /// Refreshes market prices from live API
  Future<void> refreshMarketPrices() async {
    try {
      final prices = await _apiService.getMarketPrices();
      if (prices != null && prices.isNotEmpty) {
        _marketPrices = prices;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Refreshes alerts from live API
  Future<void> refreshAlerts() async {
    try {
      final liveAlerts = await _apiService.getAlerts();
      if (liveAlerts != null && liveAlerts.isNotEmpty) {
        _alerts = liveAlerts;
        notifyListeners();
      }
    } catch (_) {}
  }

  /// Fetches server planting and harvest report history and merges with local durable queue.
  Future<void> refreshReportHistory() async {
    if (_profile.farmerId.isEmpty) return;
    try {
      final history = await _apiService.getFarmerReports(_profile.farmerId);
      if (history == null) return;
      final mergedPlantings = <PlantingReport>[...history.plantings];
      for (final local in _reports) {
        final alreadyOnServer = mergedPlantings.any(
          (srv) =>
              srv.id == local.id ||
              (local.cropId.replaceFirst('crop-', '') ==
                      srv.cropId.replaceFirst('crop-', '') &&
                  local.season == srv.season &&
                  (local.effectiveActualHa - srv.effectiveActualHa).abs() <
                      0.02),
        );
        if (!alreadyOnServer) {
          mergedPlantings.insert(0, local);
        }
      }
      _reports = mergedPlantings;

      final mergedHarvests = <HarvestReport>[...history.harvests];
      for (final localH in _harvestReports) {
        if (!mergedHarvests.any(
          (srv) =>
              srv.harvestId == localH.harvestId && localH.harvestId != null,
        )) {
          if (!localH.isVerified) {
            mergedHarvests.insert(0, localH);
          }
        }
      }
      _harvestReports = mergedHarvests;
      await _persistAllQueues();
      notifyListeners();
    } catch (_) {}
  }

  /// Updates farmer profile parcel conditions, persists them to server, and recalibrates recommendations
  Future<bool> updateProfile({
    double? totalLandAcres,
    bool? isRainfed,
    double? soilPh,
    String? waterSource,
    String? waterReliability,
    int? plantingMonth,
    String? soilType,
    bool? conditionsConfirmed,
    bool clearSoilPh = false,
    bool clearSoilType = false,
    String? district,
    String? division,
    bool? consentGiven,
    String? language,
  }) async {
    final nextConsent = consentGiven ?? _profileConsentGiven;
    final nextLanguage = language != null && language.isNotEmpty
        ? language
        : _profileLanguage;
    final updated = _profile.copyWith(
      totalLandAcres: totalLandAcres,
      isRainfed: isRainfed,
      soilPh: soilPh,
      clearSoilPh: clearSoilPh,
      clearSoilType: clearSoilType,
      soilType: soilType,
      waterSource: waterSource,
      waterReliability: waterReliability,
      plantingMonth: plantingMonth,
      conditionsConfirmed: conditionsConfirmed,
      district: district,
      division: division,
      lastSyncTime: 'Just now',
    );
    final saved = await _apiService.saveFarmerProfile(
      updated,
      consentGiven: nextConsent,
      language: nextLanguage,
    );
    if (!saved) return false;
    if (_disposed || updated.farmerId != _profile.farmerId) return false;
    _profileConsentGiven = nextConsent;
    _profileLanguage = nextLanguage;
    _profile = updated;
    _profileLoaded = true;
    await refreshRecommendations();
    return true;
  }

  int _recommendationGeneration = 0;

  /// Queries the live FastAPI backend (/api/farmer/top3).
  Future<void> refreshRecommendations() async {
    final generation = ++_recommendationGeneration;
    _isLoadingApi = true;
    _crops = [];
    _lastBatch = null;
    notifyListeners();

    try {
      if (!_profileLoaded) await loadSavedProfile();
      if (_disposed || generation != _recommendationGeneration) return;
      try {
        _supportedCrops = await _apiService.getSupportedCropCatalog();
      } catch (_) {
        _supportedCrops = [];
      }
      if (_disposed || generation != _recommendationGeneration) return;
      if (!_profile.setupComplete) {
        _lastBatch = const RecommendationBatch(
          crops: [],
          dataAvailable: false,
          setupRequired: true,
          message: 'Enter and confirm your farm details first. Recommendations will use the details you save.',
        );
        return;
      }
      final liveCrops = await _apiService.getTop3Recommendations(_profile);
      if (_disposed || generation != _recommendationGeneration) return;
      _lastBatch = _apiService.lastRecommendationBatch;
      if (_lastBatch != null && !_lastBatch!.dataAvailable) {
        _crops = <CropItem>[];
        _isLiveConnected = true;
      } else if (liveCrops != null && liveCrops.isNotEmpty) {
        _crops = liveCrops;
        _isLiveConnected = true;
        if (!_disposed) unawaited(syncAllPending());
      } else if (_lastBatch != null) {
        _crops = [];
        _isLiveConnected = true;
      } else {
        _crops = <CropItem>[];
        _isLiveConnected = false;
      }
    } catch (_) {
      if (generation == _recommendationGeneration) {
        _crops = <CropItem>[];
        _isLiveConnected = false;
      }
    } finally {
      if (generation == _recommendationGeneration) {
        _isLoadingApi = false;
        notifyListeners();
      }
    }
  }

  /// Checks if backend server is online
  Future<bool> checkBackendConnection() async {
    final ok = await _apiService.checkHealth();
    _isLiveConnected = ok;
    if (ok) {
      unawaited(syncAllPending());
    }
    notifyListeners();
    return ok;
  }

  static ({String en, String si, String ta}) _cropNamesForId(String cropId) {
    final normalized = cropId.toLowerCase();
    if (normalized == 'crop-bigonion' || normalized == 'big_onion') {
      return (en: 'Big Onion', si: 'ලොකු ලූණු', ta: 'பெரிய வெங்காயம்');
    }
    if (normalized == 'crop-chilli' ||
        normalized == 'chilli' ||
        normalized == 'chilli_green') {
      return (en: 'Green Chilli', si: 'අමු මිරිස්', ta: 'பச்சை மிளகாய்');
    }
    if (normalized == 'tomato') {
      return (en: 'Tomato', si: 'තක්කාලි', ta: 'தக்காளி');
    }
    if (normalized == 'brinjal') {
      return (en: 'Brinjal (Eggplant)', si: 'වම්බටු', ta: 'கத்தரிக்காய்');
    }
    if (normalized == 'bitter_gourd') {
      return (en: 'Bitter Gourd', si: 'කරවිල', ta: 'பாகற்காய்');
    }
    if (normalized == 'snake_gourd') {
      return (en: 'Snake Gourd', si: 'පතෝල', ta: 'புடலங்காய்');
    }
    if (normalized == 'long_bean') {
      return (en: 'Long Bean', si: 'මෑකරල්', ta: 'பயத்தங்காய்');
    }
    if (normalized == 'cowpea') {
      return (en: 'Cowpea', si: 'කව්පි', ta: 'கௌபீ');
    }
    if (normalized == 'sesame') {
      return (en: 'Sesame', si: 'තල', ta: 'எள்');
    }
    if (normalized == 'mung_bean' ||
        normalized == 'green_gram' ||
        normalized == 'crop-greengram') {
      return (en: 'Mung Bean (Green Gram)', si: 'මුං ඇට', ta: 'பாசிப்பயறு');
    }
    if (normalized.contains('maize')) {
      return (en: 'Maize', si: 'බඩ ඉරිඟු', ta: 'சோளம்');
    }
    final fallback = cropId.replaceFirst('crop-', '').replaceAll('_', ' ');
    return (en: fallback, si: fallback, ta: fallback);
  }

  /// Submits planting report with durable local persistence and reconciliation.
  Future<PlantingReport> submitPlantingReport({
    required String cropId,
    required double areaAcres,
    required String plantingDate,
    required String irrigationType,
    required String seedSource,
    double? harvestOutcomeMt,
    double? salePriceRsKg,
    String? saleChannel,
    bool consentGiven = true,
    String? recommendedCropId,
    String? reason,
  }) async {
    final matchedCrop = _crops.where((c) => c.id == cropId).firstOrNull;
    final names = matchedCrop != null
        ? (
            en: matchedCrop.nameEn,
            si: matchedCrop.nameSi,
            ta: matchedCrop.nameTa,
          )
        : _cropNamesForId(cropId);
    final localId =
        'LOCAL-${DateTime.now().microsecondsSinceEpoch}-${++_localReportSequence}';

    PlantingReport report = PlantingReport(
      id: localId,
      cropId: cropId,
      cropNameEn: names.en,
      cropNameSi: names.si,
      cropNameTa: names.ta,
      district: _profile.district,
      areaAcres: areaAcres,
      plantingDate: plantingDate,
      irrigationType: irrigationType,
      seedSource: seedSource,
      timestamp: DateTime.now().toString().substring(0, 16),
      receiptHash: '',
      status: 'pending',
      syncState: 'sending',
      harvestOutcomeMt: harvestOutcomeMt,
      salePriceRsKg: salePriceRsKg,
      saleChannel: saleChannel,
      consentGiven: consentGiven,
      pseudonymousId: _profile.farmerId,
      season: _seasonForPlantingDate(plantingDate),
      recommendedCropId: recommendedCropId,
      reason: reason,
    );

    _syncingIds.add(report.clientId);
    _reports.insert(0, report);
    await _persistAllQueues();
    notifyListeners();

    PlantingReceipt? receipt;
    String? failureReason;
    try {
      receipt = await _apiService.submitPlantingReport(report);
    } catch (e) {
      debugPrint('Planting report submission exception: $e');
      failureReason = e.toString();
      receipt = null;
    } finally {
      _syncingIds.remove(report.clientId);
    }

    if (receipt != null) {
      report = report.withReceipt(receipt);
      _updateReportInList(report);

      _alerts.insert(
        0,
        FarmerAlert(
          id: 'alert-${DateTime.now().millisecondsSinceEpoch}',
          type: AlertType.success,
          titleEn: 'Planting Declaration Confirmed (${names.en})',
          titleSi: 'වගා වාර්තාව තහවුරු විය (${names.si})',
          titleTa: 'நடவு அறிக்கை உறுதிப்படுத்தப்பட்டது (${names.ta})',
          messageEn:
              'Successfully submitted $areaAcres acres for ${report.season}. Receipt ID: ${report.id}. Telemetry synced with ${_profile.district} Agrarian Ledger.',
          messageSi:
              'අක්කර $areaAcres ක් සාර්ථකව වාර්තා කරන ලදී. රිසිට්පත් අංකය: ${report.id}. දත්ත අනුරාධපුර ගොවිජන ලේඛනය සමඟ සමමුහුර්ත විය.',
          messageTa:
              'மகா 2026 க்கான $areaAcres ஏக்கர் வெற்றிகரமாக சமர்ப்பிக்கப்பட்டது. ரசீது எண்: ${report.id}.',
          timestamp: 'Just now',
          isRead: false,
        ),
      );
    } else {
      // Check whether the server already persisted it during an uncertain response
      final reconciled = await _reconcileDuplicateOnServer(report);
      if (reconciled != null) {
        report = reconciled;
        _updateReportInList(report);
      } else {
        final nextState = failureReason != null ? 'failed' : 'saved_locally';
        report = report.copyWith(
          status: 'pending',
          syncState: nextState,
          lastError:
              failureReason ?? 'Saved locally offline · awaiting connection',
          retryCount: report.retryCount + 1,
        );
        _updateReportInList(report);
        _ensureRetryScheduler();
        unawaited(
          MonitoringService.instance.recordSyncFailure(
            'planting_report',
            report.lastError ?? 'offline',
          ),
        );

        _alerts.insert(
          0,
          FarmerAlert(
            id: 'alert-pending-${DateTime.now().millisecondsSinceEpoch}',
            type: AlertType.market,
            titleEn: 'Submission Saved Locally (${names.en})',
            titleSi: 'වාර්තාව දේශීයව සුරැකිණි (${names.si})',
            titleTa: 'அறிக்கை உள்ளூரில் சேமிக்கப்பட்டது (${names.ta})',
            messageEn:
                'Unable to reach ${_profile.district} Agrarian Ledger. Report ${report.clientId} is saved locally and queued for automatic retry.',
            messageSi:
                'අනුරාධපුර ගොවිජන ලේඛනය වෙත සම්බන්ධ විය නොහැක. වාර්තාව ${report.clientId} දේශීයව සුරකින ලද අතර සබඳතාව යථා තත්ත්වයට පත් වූ විට ස්වයංක්‍රීයව නැවත උත්සාහ කරනු ඇත.',
            messageTa:
                'விவசாய லெட்ஜரை இணைக்க முடியவில்லை. அறிக்கை ${report.clientId} உள்ளூரில் சேமிக்கப்பட்டது, இணைப்பு கிடைத்ததும் மீண்டும் அனுப்பப்படும்.',
            timestamp: 'Just now',
            isRead: false,
          ),
        );
      }
    }

    await _persistAllQueues();
    notifyListeners();
    return report;
  }

  Future<PlantingReport?> _reconcileDuplicateOnServer(
    PlantingReport local,
  ) async {
    if (local.pseudonymousId.isEmpty) return null;
    try {
      final serverHistory = await _apiService.getFarmerReports(
        local.pseudonymousId,
      );
      if (serverHistory == null) return null;
      final normCrop = local.cropId.replaceFirst('crop-', '');
      for (final srv in serverHistory.plantings) {
        final srvCrop = srv.cropId.replaceFirst('crop-', '');
        if (srvCrop == normCrop &&
            srv.season == local.season &&
            (srv.effectiveActualHa - local.effectiveActualHa).abs() < 0.02 &&
            srv.hasVerifiedReceipt) {
          return local.copyWith(
            id: srv.id,
            receiptHash: srv.receiptHash,
            status: 'verified',
            syncState: 'verified',
            clearError: true,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  /// Edits and resubmits a planting report (supports pending, failed, or verified corrections).
  Future<PlantingReport?> editPlantingReport(
    String clientId, {
    required double areaAcres,
    required String irrigationType,
    String? plantingDate,
    String? notes,
  }) async {
    final idx = _reports.indexWhere((r) => r.clientId == clientId);
    if (idx < 0) return null;
    var target = _reports[idx].copyWith(
      areaAcres: areaAcres,
      irrigationType: irrigationType,
      plantingDate: plantingDate,
      notes: notes,
      syncState: 'sending',
      clearError: true,
    );
    _updateReportInList(target);
    await _persistAllQueues();
    notifyListeners();

    PlantingReceipt? receipt;
    try {
      if (target.hasVerifiedReceipt && target.id.startsWith('REP-')) {
        receipt = await _apiService.updatePlantingReport(target);
      } else {
        receipt = await _apiService.submitPlantingReport(target);
      }
    } catch (_) {
      receipt = null;
    }

    if (receipt != null) {
      target = target.withReceipt(receipt);
    } else {
      target = target.copyWith(
        syncState: 'failed',
        lastError: 'Update could not reach server. Retry when online.',
      );
    }
    _updateReportInList(target);
    await _persistAllQueues();
    notifyListeners();
    return target;
  }

  /// Submits Stage 2 post-harvest telemetry linked to a planting report.
  Future<HarvestReport> submitHarvestReport({
    required PlantingReport plantingReport,
    required double areaHarvestedHa,
    required double harvestQuantityKg,
    required double lossKg,
    required double quantitySoldKg,
    required double quantityStoredKg,
    double? salePriceRsKg,
    String? saleChannel,
    String? harvestDate,
    String? notes,
  }) async {
    final localId =
        'HVST-LOCAL-${DateTime.now().microsecondsSinceEpoch}-${++_localReportSequence}';
    var report = HarvestReport(
      clientId: localId,
      plantingReportId: plantingReport.id,
      pseudonymousId: plantingReport.pseudonymousId.isNotEmpty
          ? plantingReport.pseudonymousId
          : _profile.farmerId,
      cropId: plantingReport.cropId,
      season: plantingReport.season,
      areaHarvestedHa: areaHarvestedHa,
      harvestQuantityKg: harvestQuantityKg,
      lossKg: lossKg,
      quantitySoldKg: quantitySoldKg,
      quantityStoredKg: quantityStoredKg,
      salePriceRsKg: salePriceRsKg,
      saleChannel: saleChannel,
      harvestDate: harvestDate,
      notes: notes,
      syncState: 'sending',
      createdAt: DateTime.now().toUtc().toIso8601String(),
    );

    _harvestReports.insert(0, report);
    _syncingHarvestIds.add(localId);
    await _persistAllQueues();
    notifyListeners();

    HarvestReport? confirmed;
    try {
      confirmed = await _apiService.submitHarvestReport(report);
    } catch (_) {
      confirmed = null;
    } finally {
      _syncingHarvestIds.remove(localId);
    }

    if (confirmed != null) {
      report = confirmed;
    } else {
      report = report.copyWith(
        syncState: 'saved_locally',
        lastError: 'Saved locally offline · queued for harvest sync',
        retryCount: 1,
      );
      _ensureRetryScheduler();
    }

    _harvestReports = _harvestReports
        .map((h) => h.clientId == report.clientId ? report : h)
        .toList();
    await _persistAllQueues();
    notifyListeners();
    return report;
  }

  Future<int> syncAllPending() async {
    var synced = await retryPendingReports();
    synced += await _retryPendingHarvests();
    synced += await _retryPendingAlertActions();
    return synced;
  }

  Future<int> _retryPendingHarvests() async {
    final pending = _harvestReports.where((h) => !h.isVerified).toList();
    if (pending.isEmpty) return 0;
    int count = 0;
    for (final item in pending) {
      if (item.plantingReportId.startsWith('LOCAL-')) continue;
      if (!_syncingHarvestIds.add(item.clientId)) continue;
      try {
        final confirmed = await _apiService.submitHarvestReport(item);
        if (confirmed != null) {
          _harvestReports = _harvestReports
              .map((h) => h.clientId == item.clientId ? confirmed : h)
              .toList();
          count++;
        }
      } catch (_) {
      } finally {
        _syncingHarvestIds.remove(item.clientId);
      }
    }
    if (count > 0) {
      await _persistAllQueues();
      notifyListeners();
    }
    return count;
  }

  Future<int> _retryPendingAlertActions() async {
    if (_pendingAlertActions.isEmpty) return 0;
    final remaining = <PendingAlertAction>[];
    int synced = 0;
    for (final act in _pendingAlertActions) {
      bool ok = false;
      try {
        if (act.actionType == 'ask_officer' && act.question != null) {
          ok = await _apiService.askOfficer(
            act.alertId,
            act.farmerId,
            act.question!,
          );
        } else {
          ok = await _apiService.acknowledgeAlert(act.alertId, act.farmerId);
        }
      } catch (_) {
        ok = false;
      }
      if (ok) {
        synced++;
      } else {
        remaining.add(
          act.copyWith(syncState: 'failed', retryCount: act.retryCount + 1),
        );
      }
    }
    _pendingAlertActions = remaining;
    await _persistAllQueues();
    if (synced > 0) notifyListeners();
    return synced;
  }

  /// Retries all pending offline reports against the live API
  Future<int> retryPendingReports() async {
    final pending = _reports.where((r) => r.status == 'pending').toList();
    if (pending.isEmpty) return 0;

    int syncedCount = 0;
    for (final rep in pending) {
      if (!_syncingIds.add(rep.clientId)) continue;
      _updateReportInList(rep.copyWith(syncState: 'sending', clearError: true));
      notifyListeners();
      try {
        final receipt = await _apiService.submitPlantingReport(rep);
        if (receipt != null) {
          final updated = rep.withReceipt(receipt);
          _updateReportInList(updated);
          syncedCount++;

          _alerts.insert(
            0,
            FarmerAlert(
              id: 'alert-synced-${DateTime.now().millisecondsSinceEpoch}',
              type: AlertType.success,
              titleEn: 'Pending Report Synced (${rep.cropNameEn})',
              titleSi: 'පොරොත්තු වාර්තාව සමමුහුර්ත විය (${rep.cropNameSi})',
              titleTa: 'நிலுவை அறிக்கை ஒத்திசைக்கப்பட்டது (${rep.cropNameTa})',
              messageEn:
                  'Report ${updated.id} has been successfully synced with Anuradhapura Agrarian Ledger.',
              messageSi:
                  'වාර්තාව ${rep.id} අනුරාධපුර ගොවිජන ලේඛනය සමඟ සාර්ථකව සමමුහුර්ත විය.',
              messageTa:
                  'அறிக்கை ${rep.id} விவசாய லெட்ஜருடன் வெற்றிகரமாக ஒத்திசைக்கப்பட்டது.',
              timestamp: 'Just now',
              isRead: false,
            ),
          );
        } else {
          final reconciled = await _reconcileDuplicateOnServer(rep);
          if (reconciled != null) {
            _updateReportInList(reconciled);
            syncedCount++;
          } else {
            _updateReportInList(
              rep.copyWith(
                syncState: 'failed',
                retryCount: rep.retryCount + 1,
                lastError: 'Server did not confirm receipt',
              ),
            );
          }
        }
      } catch (e) {
        debugPrint('Retry sync failed for ${rep.id}: $e');
        _updateReportInList(
          rep.copyWith(
            syncState: 'failed',
            retryCount: rep.retryCount + 1,
            lastError: e.toString(),
          ),
        );
      } finally {
        _syncingIds.remove(rep.clientId);
      }
    }

    await _persistAllQueues();
    notifyListeners();
    return syncedCount;
  }

  static String _seasonForPlantingDate(String value) {
    final date = DateTime.parse(value);
    if (date.month >= 10) return 'Maha ${date.year}/${date.year + 1}';
    if (date.month <= 3) return 'Maha ${date.year - 1}/${date.year}';
    return 'Yala ${date.year}';
  }

  void _updateReportInList(PlantingReport updated) {
    _reports = _reports
        .map((r) => r.clientId == updated.clientId ? updated : r)
        .toList();
  }

  void markAlertRead(String alertId) {
    _alerts = _alerts.map((a) {
      if (a.id == alertId) {
        return a.copyWith(isRead: true);
      }
      return a;
    }).toList();
    notifyListeners();
  }

  /// Acknowledges an alert and syncs status durably with backend
  void acknowledgeAlert(String alertId) {
    _alerts = _alerts.map((a) {
      if (a.id == alertId) {
        return a.copyWith(isRead: true, isAcknowledged: true);
      }
      return a;
    }).toList();
    notifyListeners();

    unawaited(() async {
      final ok = await _apiService.acknowledgeAlert(alertId, _profile.farmerId);
      if (!ok) {
        _pendingAlertActions.add(
          PendingAlertAction(
            clientId: 'ACK-${DateTime.now().microsecondsSinceEpoch}',
            actionType: 'acknowledge',
            alertId: alertId,
            farmerId: _profile.farmerId,
          ),
        );
        await _persistAllQueues();
        _ensureRetryScheduler();
      }
    }());
  }

  /// Records a farmer inquiry and syncs durably with backend
  void askOfficer(String alertId, String question) {
    _alerts = _alerts.map((a) {
      if (a.id == alertId) {
        return a.copyWith(questionAsked: question);
      }
      return a;
    }).toList();
    notifyListeners();

    unawaited(() async {
      final ok = await _apiService.askOfficer(
        alertId,
        _profile.farmerId,
        question,
      );
      if (!ok) {
        _pendingAlertActions.add(
          PendingAlertAction(
            clientId: 'ASK-${DateTime.now().microsecondsSinceEpoch}',
            actionType: 'ask_officer',
            alertId: alertId,
            farmerId: _profile.farmerId,
            question: question,
          ),
        );
        await _persistAllQueues();
        _ensureRetryScheduler();
      }
    }());
  }

  void addOfficerDecisionAlert(String decision, String crop) {
    _alerts.insert(
      0,
      FarmerAlert(
        id: 'officer-decision-${DateTime.now().millisecondsSinceEpoch}',
        type: AlertType.market,
        titleEn: 'Agrarian Decision: $decision ($crop)',
        titleSi: 'කෘෂිකාර්මික නිල තීරණය: $decision ($crop)',
        titleTa: 'විவசாய உத்தியோகபூர்வ முடிவு: $decision ($crop)',
        messageEn:
            'District Planning Officer registered decision "$decision". National import windows adjusted to safeguard local farmgate prices.',
        messageSi:
            'දිස්ත්‍රික් සැලසුම් නිලධාරී විසින් "$decision" තීරණය අනුමත කරන ලදී. දේශීය ගොවිපළ මිල සුරැකීමට ආනයන කාලසීමා සංශෝධනය විය.',
        messageTa:
            'மாவட்ட திட்டமிடல் அதிகாரி "$decision" முடிவை அங்கீகரித்தார். உள்ளூர் விலையைப் பாதுகாக்க இறக்குமதி அட்டவணை மாற்றப்பட்டது.',
        timestamp: 'Just now',
        isRead: false,
        officerName: 'D. Nimal (Planning Officer)',
        officerPhone: '+94 25 226 7100',
      ),
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _retryTimer?.cancel();
    super.dispose();
  }
}
