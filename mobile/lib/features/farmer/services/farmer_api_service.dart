import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_client.dart';
import '../models/crop_item.dart';
import '../models/farmer_alert.dart';
import '../models/farmer_profile.dart';
import '../models/harvest_report.dart';
import '../models/market_price_item.dart';
import '../models/planting_report.dart';

const _cropImageUrls = <String, String>{
  'big_onion': 'https://images.unsplash.com/photo-1600807644626-fb3c8c8ba40d?auto=format&fit=crop&w=800&q=80',
  'chilli': 'https://images.unsplash.com/photo-1546860255-95536c19724e?auto=format&fit=crop&w=800&q=80',
  'chilli_green': 'https://images.unsplash.com/photo-1546860255-95536c19724e?auto=format&fit=crop&w=800&q=80',
  'green_gram': 'https://images.unsplash.com/photo-1719846923269-6fdf75444cb8?auto=format&fit=crop&w=800&q=80',
  'mung_bean': 'https://images.unsplash.com/photo-1719846923269-6fdf75444cb8?auto=format&fit=crop&w=800&q=80',
  'maize': 'https://images.unsplash.com/photo-1551754655-cd27e38d2076?auto=format&fit=crop&w=800&q=80',
  'brinjal': 'https://images.unsplash.com/photo-1659261200833-ec8761558af7?auto=format&fit=crop&w=800&q=80',
  'tomato': 'https://images.unsplash.com/photo-1560806887-1e4cd0b6cbd6?auto=format&fit=crop&w=800&q=80',
  'bitter_gourd': 'https://images.unsplash.com/photo-1726745991973-78ba39a28a37?auto=format&fit=crop&w=800&q=80',
  'snake_gourd': 'https://images.unsplash.com/photo-1627988499399-e7d0cb5b4d5a?auto=format&fit=crop&w=800&q=80',
  'long_bean': 'https://images.unsplash.com/photo-1567306295427-94503f8300d7?auto=format&fit=crop&w=800&q=80',
  'cowpea': 'https://images.unsplash.com/photo-1567306295427-94503f8300d7?auto=format&fit=crop&w=800&q=80',
  'sesame': 'https://images.unsplash.com/photo-1612257999756-db4b7beebe41?auto=format&fit=crop&w=800&q=80',
};

const _defaultCropImageUrl =
    'https://images.unsplash.com/photo-1592417817098-8f3d6ef23a41?auto=format&fit=crop&w=800&q=80';

class RecommendationBatch {
  const RecommendationBatch({
    required this.crops,
    required this.dataAvailable,
    this.isDemo = false,
    this.asOf = '',
    this.generatedAt = '',
    this.modelCutoff = '',
    this.dataAgeDays,
    this.dataVersion = '',
    this.modelVersion = '',
    this.dataQuality = '',
    this.licence = '',
    this.spiFormula = '',
    this.demandBasis = '',
    this.message,
    this.recommendationLevel = 'general',
    this.setupRequired = false,
    this.missingInputs = const [],
  });

  final List<CropItem> crops;
  final bool dataAvailable;
  final bool isDemo;
  final String asOf;
  final String generatedAt;
  final String modelCutoff;
  final int? dataAgeDays;
  final String dataVersion;
  final String modelVersion;
  final String dataQuality;
  final String licence;
  final String spiFormula;
  final String demandBasis;
  final String? message;
  final String recommendationLevel;
  final bool setupRequired;
  final List<String> missingInputs;
}

class FarmerApiService {
  FarmerApiService({ApiClient? apiClient}) : _client = apiClient ?? ApiClient();

  final ApiClient _client;
  RecommendationBatch? lastRecommendationBatch;
  String? lastProfileSaveError;

  Future<List<Map<String, String>>> getSupportedCropCatalog() async {
    final response = await _client.get('/api/farmer/crops');
    final root = _asMap(response.data);
    final items = root['crops'];
    if (response.statusCode != 200 || items is! List) {
      throw const FormatException('Invalid crop catalogue response');
    }
    return items
        .whereType<Map>()
        .map(
          (item) => {
            'crop_id': item['crop_id']?.toString() ?? '',
            'name_en':
                item['crop_name']?.toString() ??
                item['crop_id']?.toString() ??
                '',
            'name_si':
                item['crop_name_si']?.toString() ??
                item['crop_name']?.toString() ??
                '',
            'name_ta':
                item['crop_name_ta']?.toString() ??
                item['crop_name']?.toString() ??
                '',
          },
        )
        .where((item) => item['crop_id']!.isNotEmpty)
        .toList();
  }

  Future<bool> checkHealth() async {
    try {
      return (await _client.get('/api/health')).statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<RecommendationBatch?> getTop3RecommendationsWithMeta(
    FarmerProfile profile,
  ) async {
    if (!profile.setupComplete) {
      return const RecommendationBatch(
        crops: [],
        dataAvailable: false,
        setupRequired: true,
        message: 'Enter and confirm your farm details first. Recommendations will use the details you save.',
      );
    }
    try {
      final response = await _client.get(
        '/api/farmer/top3',
        queryParameters: {
          if (profile.farmerId.isNotEmpty) 'farmer_id': profile.farmerId,
          if (profile.district.isNotEmpty) 'district': profile.district,
          if (profile.isRainfed != null) 'is_rainfed': profile.isRainfed,
          if (profile.waterSource != null) 'water_source': profile.waterSource,
          if (profile.waterReliability != null)
            'water_reliability': profile.waterReliability,
          if (profile.plantingMonth != null)
            'planting_month': profile.plantingMonth,
          if (profile.soilType != null) 'soil_type': profile.soilType,
          'conditions_confirmed': profile.conditionsConfirmed,
          if (profile.landHectares > 0) 'land_ha': profile.landHectares,
          if (profile.soilPh != null) 'soil_ph': profile.soilPh,
        },
      );
      if (response.statusCode != 200 || response.data == null) return null;
      final root = _asMap(response.data);
      if (!root.containsKey('recommendation_level') ||
          !root.containsKey('setup_required')) {
        return const RecommendationBatch(
          crops: [],
          dataAvailable: false,
          message: 'This server has not been updated to use confirmed farm setup. Recommendations are unavailable until the server is updated.',
        );
      }
      final dataAvailable = root['data_available'] != false;
      final isDemo = root['is_demo'] == true;
      final items = root['top3'];
      if (!dataAvailable) {
        return RecommendationBatch(
          crops: const [],
          dataAvailable: false,
          isDemo: isDemo,
          asOf: root['as_of']?.toString() ?? '',
          generatedAt: root['generated_at']?.toString() ?? '',
          modelCutoff: root['model_cutoff']?.toString() ?? '',
          dataAgeDays: (root['data_age_days'] as num?)?.toInt(),
          dataVersion: root['data_version']?.toString() ?? '',
          modelVersion: root['model_version']?.toString() ?? '',
          dataQuality: root['data_quality']?.toString() ?? 'no_data',
          licence: root['licence']?.toString() ?? '',
          spiFormula: root['spi_formula']?.toString() ?? '',
          demandBasis: root['demand_basis']?.toString() ?? '',
          message: root['message']?.toString(),
          recommendationLevel:
              root['recommendation_level']?.toString() ?? 'general',
          setupRequired: root['setup_required'] == true,
          missingInputs: (root['missing_inputs'] as List? ?? [])
              .map((e) => e.toString())
              .toList(),
        );
      }
      if (items is! List) return null;
      final mapped = items
          .whereType<Map>()
          .map((item) => _mapCrop(Map<String, dynamic>.from(item), root: root))
          .toList();
      return RecommendationBatch(
        crops: mapped,
        dataAvailable: dataAvailable,
        isDemo: isDemo,
        asOf: root['as_of']?.toString() ?? '',
        generatedAt: root['generated_at']?.toString() ?? '',
        modelCutoff: root['model_cutoff']?.toString() ?? '',
        dataAgeDays: (root['data_age_days'] as num?)?.toInt(),
        dataVersion: root['data_version']?.toString() ?? '',
        modelVersion: root['model_version']?.toString() ?? '',
        dataQuality: root['data_quality']?.toString() ?? '',
        licence: root['licence']?.toString() ?? '',
        spiFormula: root['spi_formula']?.toString() ?? '',
        demandBasis: root['demand_basis']?.toString() ?? '',
        message: root['message']?.toString(),
        recommendationLevel:
            root['recommendation_level']?.toString() ?? 'general',
        setupRequired: root['setup_required'] == true,
        missingInputs: (root['missing_inputs'] as List? ?? [])
            .map((e) => e.toString())
            .toList(),
      );
    } catch (error) {
      debugPrint('Recommendations API failed: $error');
      return null;
    }
  }

  Future<List<CropItem>?> getTop3Recommendations(FarmerProfile profile) async {
    final batch = await getTop3RecommendationsWithMeta(profile);
    lastRecommendationBatch = batch;
    if (batch == null) return null;
    if (!batch.dataAvailable) return const <CropItem>[];
    return batch.crops;
  }

  Future<PlantingReceipt?> submitPlantingReport(PlantingReport report) async {
    try {
      final response = await _client.post(
        '/api/feedback/planting-report',
        data: report.toApiPayload(),
      );
      if (response.statusCode != 200 && response.statusCode != 201) return null;
      return PlantingReceipt.fromJson(_asMap(response.data));
    } catch (error) {
      debugPrint('Planting report API failed: $error');
      return null;
    }
  }

  Future<PlantingReceipt?> updatePlantingReport(PlantingReport report) async {
    try {
      final response = await _client.put(
        '/api/feedback/planting-reports/${Uri.encodeComponent(report.id)}',
        data: report.toApiPayload(),
      );
      if (response.statusCode != 200 && response.statusCode != 201) return null;
      return PlantingReceipt.fromJson(_asMap(response.data));
    } catch (error) {
      debugPrint('Update planting report API failed: $error');
      return null;
    }
  }

  Future<HarvestReport?> submitHarvestReport(HarvestReport report) async {
    try {
      final response = await _client.post(
        '/api/feedback/harvest-report',
        data: report.toApiPayload(),
      );
      if (response.statusCode != 200 && response.statusCode != 201) return null;
      final data = _asMap(response.data);
      final harvestId = data['harvest_id']?.toString() ?? '';
      if (data['status'] != 'ACCEPTED' || harvestId.isEmpty) return null;
      return report.copyWith(
        harvestId: harvestId,
        yieldMtPerHa: (data['yield_mt_per_ha'] as num?)?.toDouble(),
        flags:
            (data['flags'] as List?)?.map((e) => e.toString()).toList() ??
            const [],
        syncState: 'verified',
        clearError: true,
      );
    } catch (error) {
      debugPrint('Harvest report API failed: $error');
      return null;
    }
  }

  Future<({List<PlantingReport> plantings, List<HarvestReport> harvests})?>
  getFarmerReports(String farmerId) async {
    if (farmerId.trim().isEmpty) return null;
    try {
      final response = await _client.get(
        '/api/farmer/reports',
        queryParameters: {'farmer_id': farmerId},
      );
      if (response.statusCode != 200 || response.data == null) return null;
      final root = _asMap(response.data);
      final pList = (root['planting_reports'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => PlantingReport.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      final hList = (root['harvest_reports'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => HarvestReport.fromJson(Map<String, dynamic>.from(m)))
          .toList();
      return (plantings: pList, harvests: hList);
    } catch (error) {
      debugPrint('Farmer history API failed: $error');
      return null;
    }
  }

  Future<List<MarketPriceItem>?> getMarketPrices({String? category}) async {
    try {
      final response = await _client.get(
        '/api/market-prices',
        queryParameters: category != null && category != 'all'
            ? {'category': category}
            : null,
      );
      if (response.statusCode != 200 || response.data == null) return null;
      final items = _asMap(response.data)['prices'];
      if (items is! List) return null;
      return items
          .whereType<Map>()
          .map(
            (item) => MarketPriceItem.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList();
    } catch (error) {
      debugPrint('Market prices API failed: $error');
      return null;
    }
  }

  Future<bool> acknowledgeAlert(String alertId, String farmerId) async {
    try {
      final response = await _client.post(
        '/api/alerts/$alertId/acknowledge',
        data: {'farmer_id': farmerId},
      );
      return response.statusCode == 200;
    } catch (error) {
      debugPrint('Acknowledge alert API failed: $error');
      return false;
    }
  }

  Future<bool> askOfficer(
    String alertId,
    String farmerId,
    String question,
  ) async {
    try {
      final response = await _client.post(
        '/api/alerts/$alertId/ask',
        data: {'farmer_id': farmerId, 'question': question},
      );
      return response.statusCode == 200;
    } catch (error) {
      debugPrint('Ask officer API failed: $error');
      return false;
    }
  }

  Future<List<FarmerAlert>?> getAlerts() async {
    try {
      final response = await _client.get('/api/alerts');
      if (response.statusCode != 200 || response.data == null) return null;
      final items = _asMap(response.data)['alerts'];
      if (items is! List) return null;
      return items.whereType<Map>().map((item) {
        final map = Map<String, dynamic>.from(item);
        final type = (map['category'] ?? map['type'] ?? map['type_code'] ?? '')
            .toString()
            .toLowerCase();
        final alertType = type.contains('weather')
            ? AlertType.weather
            : type.contains('market') ||
                  type.contains('glut') ||
                  type.contains('shortage')
            ? AlertType.market
            : AlertType.officer;
        final title = map['title']?.toString() ?? '';
        final message = map['message']?.toString() ?? '';
        final inquiry = map['inquiry'] is Map ? map['inquiry'] as Map : null;
        return FarmerAlert(
          id: (map['alert_id'] ?? map['id'])?.toString() ?? '',
          type: alertType,
          titleEn: map['title_en']?.toString() ?? title,
          titleSi: map['title_si']?.toString() ?? title,
          titleTa: map['title_ta']?.toString() ?? title,
          messageEn: map['message_en']?.toString() ?? message,
          messageSi: map['message_si']?.toString() ?? message,
          messageTa: map['message_ta']?.toString() ?? message,
          timestamp: map['created_at']?.toString() ?? '',
          isRead: map['is_read'] == true,
          isAcknowledged: map['acknowledged'] == true,
          questionAsked: inquiry?['question']?.toString(),
          officerResponse: inquiry?['officer_response']?.toString(),
          severity: map['severity']?.toString() ?? 'warning',
          category: type.isEmpty ? 'market' : type,
          deepLink: map['deep_link']?.toString(),
          cropId: map['crop_id']?.toString(),
          district: map['district']?.toString(),
        );
      }).toList();
    } catch (error) {
      debugPrint('Alerts API failed: $error');
      return null;
    }
  }

  CropItem _mapCrop(Map<String, dynamic> json, {Map<String, dynamic>? root}) {
    final id = json['crop_id']?.toString() ?? '';
    if (id.isEmpty) {
      throw const FormatException('Recommendation has no crop id');
    }
    final range = json['expected_net_profit_per_acre'] is Map
        ? Map<String, dynamic>.from(json['expected_net_profit_per_acre'] as Map)
        : const <String, dynamic>{};
    final p10Raw = range['p10_rs_per_acre'];
    final p90Raw = range['p90_rs_per_acre'];
    final hasProfitData =
        p10Raw is num && p10Raw.isFinite && p90Raw is num && p90Raw.isFinite;
    final p10 = _number(p10Raw);
    final p90 = _number(p90Raw);
    final score = _number(json['fit_score']);
    final fitLabel = json['suitability_score_available'] == false
        ? 'Fit not assessed'
        : json['recommendation_level'] == 'preliminary'
        ? '${score.round()}% partial fit'
        : '${score.round()}% Fit';
    final water = _number(json['water_need_mm_season']);
    final duration = _number(json['growing_duration_days']);
    final name = json['crop_name']?.toString() ?? id;
    final riskText = json['spi_band_at_harvest']?.toString() ?? '';
    final reason = (json['suitability_reasons'] as List?)
        ?.map((item) => item.toString())
        .join(' ');
    final risk = riskText.toLowerCase().contains('shortage')
        ? MarketRisk.shortage
        : riskText.toLowerCase().contains('glut')
        ? MarketRisk.oversupply
        : MarketRisk.balanced;
    final spiRaw = json['spi_ratio_at_harvest'];
    final hasSpiData = spiRaw is num && spiRaw.isFinite;
    final priceJson = json['price_forecast'] is Map
        ? Map<String, dynamic>.from(json['price_forecast'] as Map)
        : null;
    final hasPriceData = priceJson != null &&
            priceJson['p10_rs_kg'] is num &&
            priceJson['p50_rs_kg'] is num &&
            priceJson['p90_rs_kg'] is num &&
            (priceJson['p10_rs_kg'] as num).isFinite &&
            (priceJson['p50_rs_kg'] as num).isFinite &&
            (priceJson['p90_rs_kg'] as num).isFinite;
    final harvestPriceForecast = hasPriceData
        ? PriceForecastPoint(
            month: priceJson['target_month']?.toString() ?? '',
            p10: _number(priceJson['p10_rs_kg']),
            p50: _number(priceJson['p50_rs_kg']),
            p90: _number(priceJson['p90_rs_kg']),
            retailP50: priceJson['retail_p50_rs_kg'] is num
                ? _number(priceJson['retail_p50_rs_kg'])
                : null,
          )
        : null;
    final monthlyPriceForecasts = (json['monthly_price_ranges_12m'] as List? ?? const [])
        .whereType<Map>()
        .where((point) => point['p10_rs_kg'] is num && point['p50_rs_kg'] is num && point['p90_rs_kg'] is num)
        .map((point) => PriceForecastPoint(
              month: point['target_month']?.toString() ?? '',
              p10: _number(point['p10_rs_kg']),
              p50: _number(point['p50_rs_kg']),
              p90: _number(point['p90_rs_kg']),
              retailP50: point['retail_p50_rs_kg'] is num
                  ? _number(point['retail_p50_rs_kg'])
                  : null,
            ))
        .toList(growable: false);
    final costVal = json['estimated_cost_per_acre_rs'];
    final costStr = (costVal is num && costVal.isFinite && costVal > 0)
        ? 'Rs ${costVal.round()} / acre'
        : '';
    return CropItem(
      id: id,
      nameEn: name,
      nameSi: json['crop_name_si']?.toString() ?? name,
      nameTa: json['crop_name_ta']?.toString() ?? name,
      scientificName: json['scientific_name']?.toString() ?? '',
      imageUrl: _cropImageUrl(json, id),
      photoCredit: json['photo_credit']?.toString() ?? '',
      profitMin: p10.round(),
      profitMax: p90.round(),
      profitFormattedEn: hasProfitData
          ? _range(p10, p90)
          : 'Margin estimate unavailable',
      profitFormattedSi: hasProfitData ? _range(p10, p90) : 'මිල දත්ත නොමැත',
      profitFormattedTa: hasProfitData ? _range(p10, p90) : 'விலை தரவு இல்லை',
      risk: risk,
      spiScore: hasSpiData ? spiRaw.toDouble() : 0.0,
      riskTextEn: hasSpiData ? riskText : 'Supply pressure data unavailable',
      riskTextSi: hasSpiData ? riskText : 'සැපයුම් පීඩන දත්ත නොමැත',
      riskTextTa: hasSpiData ? riskText : 'வழங்கல் அழுத்த தரவு இல்லை',
      waterNeed: water <= 0
          ? 0
          : water <= 400
          ? 1
          : water >= 600
          ? 3
          : 2,
      plantWindowEn: json['planting_window']?.toString() ?? '',
      plantWindowSi: json['planting_window']?.toString() ?? '',
      plantWindowTa: json['planting_window']?.toString() ?? '',
      harvestWindowEn: json['harvest_period']?.toString() ?? '',
      harvestWindowSi: json['harvest_period']?.toString() ?? '',
      harvestWindowTa: json['harvest_period']?.toString() ?? '',
      maturityDays: duration.round(),
      fitBadgeEn: fitLabel,
      fitBadgeSi: fitLabel,
      fitBadgeTa: fitLabel,
      fieldTipEn: '${json['message'] ?? ''} ${reason ?? ''}'.trim(),
      fieldTipSi: '${json['message'] ?? ''} ${reason ?? ''}'.trim(),
      fieldTipTa: '${json['message'] ?? ''} ${reason ?? ''}'.trim(),
      expectedYieldEn: _yield(json['expected_yield_mt_ha']),
      expectedYieldSi: _yield(json['expected_yield_mt_ha']),
      expectedYieldTa: _yield(json['expected_yield_mt_ha']),
      cultivationCostEn: costStr,
      cultivationCostSi: costStr,
      cultivationCostTa: costStr,
      sourceNote: json['source_note']?.toString() ?? '',
      licence:
          json['licence']?.toString() ?? root?['licence']?.toString() ?? '',
      dataQuality:
          json['supply_data_quality']?.toString() ??
          root?['data_quality']?.toString() ??
          '',
      spiFormula:
          json['spi_formula']?.toString() ??
          root?['spi_formula']?.toString() ??
          '',
      demandBasis:
          json['demand_basis']?.toString() ??
          root?['demand_basis']?.toString() ??
          '',
      hasSpiData: hasSpiData,
      hasPriceData: hasPriceData,
      stopRuleTriggered:
          json['stop_rule_triggered'] == true || json['status'] == 'PAUSED',
      asOf: root?['as_of']?.toString() ?? '',
      modelVersion: root?['model_version']?.toString() ?? '',
      dataVersion: root?['data_version']?.toString() ?? '',
      forecastLabel: json['forecast_label']?.toString() ?? '',
      harvestPriceForecast: harvestPriceForecast,
      monthlyPriceForecasts: monthlyPriceForecasts,
    );
  }

  String _cropImageUrl(Map<String, dynamic> json, String cropId) {
    final serverUrl = json['image_url']?.toString().trim() ?? '';
    if (serverUrl.isNotEmpty) return serverUrl;
    return _cropImageUrls[cropId.toLowerCase()] ?? _defaultCropImageUrl;
  }

  Future<Map<String, dynamic>?> getFarmerProfile({String? farmerId}) async {
    try {
      final response = await _client.get(
        '/api/farmer/profile',
        queryParameters: farmerId != null && farmerId.isNotEmpty
            ? {'farmer_id': farmerId}
            : null,
      );
      if (response.statusCode != 200 || response.data == null) return null;
      final root = _asMap(response.data);
      final p = root['profile'];
      if (p is! Map) return null;
      return Map<String, dynamic>.from(p);
    } catch (_) {
      return null;
    }
  }

  Future<bool> saveFarmerProfile(
    FarmerProfile profile, {
    bool consentGiven = true,
    String language = 'si',
  }) async {
    lastProfileSaveError = null;
    if (profile.farmerId.isEmpty ||
        profile.district.isEmpty ||
        profile.landHectares <= 0 ||
        profile.isRainfed == null) {
      return false;
    }
    try {
      final res = await _client.post(
        '/api/farmer/profile',
        data: {
          'pseudonymous_id': profile.farmerId,
          'district': profile.district,
          if (profile.division.isNotEmpty)
            'divisional_secretariat': profile.division,
          'total_land_ha': profile.landHectares,
          'irrigation_type': profile.isRainfed == true
              ? 'rainfed'
              : 'irrigated',
          'soil_ph': profile.soilPh,
          'soil_type': profile.soilType,
          'water_source': profile.waterSource,
          'water_reliability': profile.waterReliability,
          'planting_month': profile.plantingMonth,
          'conditions_confirmed': profile.conditionsConfirmed,
          'consent_given': consentGiven,
          'language': language,
        },
      );
      if (res.statusCode != 200 && res.statusCode != 201) return false;
      final saved = _asMap(res.data)['profile'];
      if (profile.conditionsConfirmed &&
          (saved is! Map ||
              saved['conditions_confirmed'] != true ||
              saved['water_source'] != profile.waterSource ||
              saved['water_reliability'] != profile.waterReliability ||
              saved['planting_month'] != profile.plantingMonth)) {
        lastProfileSaveError = 'The server did not confirm your farm details. Update the backend before generating recommendations.';
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<bool?> verifyReceipt(String reportId, String receiptHash) async {
    try {
      final res = await _client.get(
        '/api/feedback/planting-reports/${Uri.encodeComponent(reportId)}/receipt',
        queryParameters: {'receipt_hash': receiptHash.trim().toLowerCase()},
      );
      if (res.statusCode != 200 || res.data == null) return null;
      return _asMap(res.data)['verified'] == true;
    } catch (_) {
      return null;
    }
  }

  static ({String reportId, String receiptHash})? parseReceiptQrUrl(
    String raw,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final hash =
        uri.queryParameters['receipt_hash'] ??
        uri.queryParameters['hash'] ??
        '';
    String reportId = uri.queryParameters['report_id'] ?? '';
    if (reportId.isEmpty) {
      final segs = uri.pathSegments;
      final idx = segs.indexOf('planting-reports');
      if (idx >= 0 && idx + 1 < segs.length) {
        reportId = segs[idx + 1];
      }
    }
    if (reportId.isEmpty || !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash)) {
      return null;
    }
    return (reportId: reportId, receiptHash: hash.toLowerCase());
  }

  static Map<String, dynamic> _asMap(dynamic value) {
    final decoded = value is String ? jsonDecode(value) : value;
    if (decoded is! Map) throw const FormatException('Invalid API response');
    return Map<String, dynamic>.from(decoded);
  }

  static double _number(dynamic value) =>
      value is num && value.isFinite ? value.toDouble() : 0;

  static String _range(double min, double max) =>
      min == 0 && max == 0 ? '' : 'Rs ${min.round()} – ${max.round()} / kg';

  static String _yield(dynamic value) {
    final amount = _number(value);
    return amount > 0 ? '$amount mt/ha' : '';
  }
}
