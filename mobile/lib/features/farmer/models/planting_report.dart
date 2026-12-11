import '../../../core/config/app_config.dart';

class PlantingReport {
  const PlantingReport({
    required this.id,
    required this.cropId,
    required this.cropNameEn,
    required this.cropNameSi,
    required this.cropNameTa,
    required this.district,
    required this.areaAcres,
    required this.plantingDate,
    required this.irrigationType,
    required this.seedSource,
    required this.timestamp,
    this.receiptHash = '',
    this.status = 'pending',
    this.syncState = 'saved_locally',
    this.lastError,
    this.retryCount = 0,
    String? clientId,
    this.plannedAreaHa,
    this.actualAreaHa,
    this.harvestOutcomeMt,
    this.salePriceRsKg,
    this.saleChannel,
    this.consentGiven = true,
    this.pseudonymousId = '',
    this.season = 'Maha 2026',
    this.notes,
    this.recommendedCropId,
    this.reason,
  }) : clientId = clientId ?? id;

  final String clientId;
  final String id;
  final String cropId;
  final String cropNameEn;
  final String cropNameSi;
  final String cropNameTa;
  final String district;
  final double areaAcres;
  final String plantingDate;
  final String irrigationType;
  final String seedSource;
  final String timestamp;
  final String receiptHash;
  final String status;

  /// Exact reconciliation state: 'saved_locally' | 'sending' | 'verified' | 'failed'
  final String syncState;
  final String? lastError;
  final int retryCount;
  bool get hasVerifiedReceipt =>
      status == 'verified' &&
      RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(receiptHash) &&
      id.isNotEmpty;
  String? get verificationUrl => !hasVerifiedReceipt
      ? null
      : Uri.parse(AppConfig.apiBaseUrl)
            .replace(
              path:
                  '/api/feedback/planting-reports/${Uri.encodeComponent(id)}/receipt',
              queryParameters: {'receipt_hash': receiptHash},
              fragment: '',
            )
            .toString();

  PlantingReport withReceipt(PlantingReceipt receipt) => copyWith(
    id: receipt.reportId,
    receiptHash: receipt.hash,
    status: 'verified',
    syncState: 'verified',
    clearError: true,
  );

  // Day 6 Closed-Loop Telemetry fields from farmer_app
  final double? plannedAreaHa;
  final double? actualAreaHa;
  final double? harvestOutcomeMt;
  final double? salePriceRsKg;
  final String? saleChannel;
  final bool consentGiven;
  final String pseudonymousId;
  final String season;
  final String? notes;
  final String? recommendedCropId;
  final String? reason;

  double get effectiveActualHa => actualAreaHa ?? (areaAcres * 0.404686);
  double get effectivePlannedHa => plannedAreaHa ?? (areaAcres * 0.404686);

  PlantingReport copyWith({
    String? id,
    String? cropId,
    String? cropNameEn,
    String? cropNameSi,
    String? cropNameTa,
    String? district,
    double? areaAcres,
    String? plantingDate,
    String? irrigationType,
    String? seedSource,
    String? timestamp,
    String? receiptHash,
    String? status,
    String? syncState,
    String? lastError,
    bool clearError = false,
    int? retryCount,
    double? plannedAreaHa,
    double? actualAreaHa,
    double? harvestOutcomeMt,
    double? salePriceRsKg,
    String? saleChannel,
    bool? consentGiven,
    String? pseudonymousId,
    String? season,
    String? notes,
    String? recommendedCropId,
    String? reason,
  }) {
    return PlantingReport(
      clientId: clientId,
      id: id ?? this.id,
      cropId: cropId ?? this.cropId,
      cropNameEn: cropNameEn ?? this.cropNameEn,
      cropNameSi: cropNameSi ?? this.cropNameSi,
      cropNameTa: cropNameTa ?? this.cropNameTa,
      district: district ?? this.district,
      areaAcres: areaAcres ?? this.areaAcres,
      plantingDate: plantingDate ?? this.plantingDate,
      irrigationType: irrigationType ?? this.irrigationType,
      seedSource: seedSource ?? this.seedSource,
      timestamp: timestamp ?? this.timestamp,
      receiptHash: receiptHash ?? this.receiptHash,
      status: status ?? this.status,
      syncState: syncState ?? this.syncState,
      lastError: clearError ? null : (lastError ?? this.lastError),
      retryCount: retryCount ?? this.retryCount,
      plannedAreaHa: plannedAreaHa ?? this.plannedAreaHa,
      actualAreaHa: actualAreaHa ?? this.actualAreaHa,
      harvestOutcomeMt: harvestOutcomeMt ?? this.harvestOutcomeMt,
      salePriceRsKg: salePriceRsKg ?? this.salePriceRsKg,
      saleChannel: saleChannel ?? this.saleChannel,
      consentGiven: consentGiven ?? this.consentGiven,
      pseudonymousId: pseudonymousId ?? this.pseudonymousId,
      season: season ?? this.season,
      notes: notes ?? this.notes,
      recommendedCropId: recommendedCropId ?? this.recommendedCropId,
      reason: reason ?? this.reason,
    );
  }

  Map<String, dynamic> toJson() => {
    'client_id': clientId,
    'id': id,
    'crop_id': cropId,
    'crop_name_en': cropNameEn,
    'crop_name_si': cropNameSi,
    'crop_name_ta': cropNameTa,
    'district': district,
    'area_acres': areaAcres,
    'planting_date': plantingDate,
    'irrigation_type': irrigationType,
    'seed_source': seedSource,
    'timestamp': timestamp,
    'receipt_hash': receiptHash,
    'status': status,
    'sync_state': syncState,
    'last_error': lastError,
    'retry_count': retryCount,
    'planned_area_ha': plannedAreaHa,
    'actual_area_ha': actualAreaHa,
    'harvest_outcome_mt': harvestOutcomeMt,
    'sale_price_rs_kg': salePriceRsKg,
    'sale_channel': saleChannel,
    'consent_given': consentGiven,
    'pseudonymous_id': pseudonymousId,
    'season': season,
    'notes': notes,
    'recommended_crop_shown': recommendedCropId,
    'followed_recommendation': recommendedCropId == null
        ? null
        : (_normalizeCropIdForBackend(cropId) ==
                  _normalizeCropIdForBackend(recommendedCropId!)
              ? 'yes'
              : 'no'),
    'reason': reason,
  };

  factory PlantingReport.fromJson(Map<String, dynamic> json) {
    final rid = (json['id'] ?? json['report_id'])?.toString() ?? '';
    final hash = json['receipt_hash']?.toString() ?? '';
    final verified =
        (json['status'] == 'verified' ||
            (rid.startsWith('REP-') &&
                RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash))) &&
        rid.isNotEmpty;
    final actualHa = (json['actual_area_ha'] as num?)?.toDouble();
    final plannedHa = (json['planned_area_ha'] as num?)?.toDouble();
    final acres =
        (json['area_acres'] as num?)?.toDouble() ??
        ((actualHa ?? plannedHa ?? 0.0) / 0.404686);
    final rawCrop = json['crop_id']?.toString() ?? '';
    return PlantingReport(
      clientId:
          json['client_id']?.toString() ??
          (rid.isNotEmpty ? rid : 'LOCAL-RESTORED'),
      id: rid,
      cropId: rawCrop,
      cropNameEn: json['crop_name_en']?.toString() ?? rawCrop,
      cropNameSi: json['crop_name_si']?.toString() ?? rawCrop,
      cropNameTa: json['crop_name_ta']?.toString() ?? rawCrop,
      district: json['district']?.toString() ?? 'Anuradhapura',
      areaAcres: double.parse(acres.toStringAsFixed(2)),
      plantingDate: json['planting_date']?.toString() ?? '',
      irrigationType:
          (json['irrigation_type'] ?? json['irrigation_code'])?.toString() ??
          'irrigated',
      seedSource: json['seed_source']?.toString() ?? 'Certified DOA Seed',
      timestamp: (json['timestamp'] ?? json['submitted_at'])?.toString() ?? '',
      receiptHash: hash,
      status: verified ? 'verified' : (json['status']?.toString() ?? 'pending'),
      syncState:
          json['sync_state']?.toString() ??
          (verified ? 'verified' : 'saved_locally'),
      lastError: json['last_error']?.toString(),
      retryCount: (json['retry_count'] as num?)?.toInt() ?? 0,
      plannedAreaHa: plannedHa,
      actualAreaHa: actualHa,
      harvestOutcomeMt: (json['harvest_outcome_mt'] as num?)?.toDouble(),
      salePriceRsKg: (json['sale_price_rs_kg'] as num?)?.toDouble(),
      saleChannel: json['sale_channel']?.toString(),
      consentGiven: json['consent_given'] != false,
      pseudonymousId: json['pseudonymous_id']?.toString() ?? '',
      season: json['season']?.toString() ?? 'Maha 2026',
      notes: json['notes']?.toString(),
      recommendedCropId: json['recommended_crop_shown']?.toString(),
      reason: json['reason']?.toString(),
    );
  }

  Map<String, dynamic> toApiPayload() {
    return {
      'crop_id': _normalizeCropIdForBackend(cropId),
      'season': _normalizeSeasonForBackend(season),
      'planned_area_ha': double.parse(effectivePlannedHa.toStringAsFixed(2)),
      'actual_area_ha': double.parse(effectiveActualHa.toStringAsFixed(2)),
      'district': district,
      'planting_date': plantingDate,
      'irrigation_type': _normalizeIrrigation(irrigationType),
      'consent_given': consentGiven,
      'pseudonymous_id': pseudonymousId,
      'notes':
          notes ??
          'Self-reported planting declaration. Seed source: $seedSource',
      'recommended_crop_shown': recommendedCropId == null
          ? null
          : _normalizeCropIdForBackend(recommendedCropId!),
      'followed_recommendation': recommendedCropId == null
          ? null
          : (_normalizeCropIdForBackend(cropId) ==
                    _normalizeCropIdForBackend(recommendedCropId!)
                ? 'yes'
                : 'no'),
      'reason': reason,
    };
  }

  static String _normalizeSeasonForBackend(String season) {
    final singleYearMaha = RegExp(
      r'^Maha (\d{4})$',
      caseSensitive: false,
    ).firstMatch(season.trim());
    if (singleYearMaha != null) {
      final year = int.parse(singleYearMaha.group(1)!);
      return 'Maha $year/${year + 1}';
    }
    return season.trim();
  }

  static String _normalizeIrrigation(String value) {
    final normalized = value.trim().toLowerCase().replaceAll(' ', '_');
    return switch (normalized) {
      'rainfed' => 'rainfed',
      'minor_tank' => 'minor_tank',
      'major_irrigation' || 'major_scheme' => 'major_irrigation',
      'agro_well' || 'well' => 'agro_well',
      _ => 'irrigated',
    };
  }

  static String _normalizeCropIdForBackend(String id) {
    if (id == 'crop-bigonion' || id == 'big_onion') return 'big_onion';
    if (id == 'crop-chilli' || id == 'chilli' || id == 'chilli_green') {
      return 'chilli';
    }
    if (id == 'crop-greengram' || id == 'green_gram') return 'green_gram';
    if (id == 'crop-maize' || id == 'maize') return 'maize';
    return id.replaceFirst('crop-', '');
  }
}

class PlantingReceipt {
  const PlantingReceipt._(this.reportId, this.hash);
  final String reportId;
  final String hash;

  factory PlantingReceipt.fromJson(Map<String, dynamic> data) {
    final id = data['report_id'];
    final hash = data['receipt_hash'];
    if (data['status'] != 'ACCEPTED' ||
        id is! String ||
        id.trim().isEmpty ||
        hash is! String ||
        !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash)) {
      throw const FormatException('No accepted server receipt');
    }
    return PlantingReceipt._(id, hash.toLowerCase());
  }
}
