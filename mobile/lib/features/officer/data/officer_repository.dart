import 'dart:async';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_exceptions.dart';
import '../../auth/data/auth_repository.dart';

import 'package:flutter/foundation.dart';

import '../../farmer/data/farmer_repository.dart';

class MonthlySupplyPoint {
  const MonthlySupplyPoint({
    required this.month,
    required this.supply,
    required this.demand,
    required this.spi,
  });

  final String month;
  final double supply;
  final double demand;
  final double spi;
}

class GapTimelineEntry {
  const GapTimelineEntry({
    required this.cropId,
    required this.cropName,
    required this.season,
    required this.targetPeriod,
    required this.decisionDeadline,
    required this.daysRemaining,
    required this.importLeadWeeks,
    required this.gapMidMt,
    required this.gapBestMt,
    required this.gapWorstMt,
    required this.recommendedAction,
    required this.status,
    this.options = const [],
  });

  final String cropId;
  final String cropName;
  final String season;
  final String targetPeriod;
  final String decisionDeadline;
  final int daysRemaining;
  final int importLeadWeeks;
  final double gapMidMt;
  final double gapBestMt;
  final double gapWorstMt;
  final String recommendedAction;
  final String status;
  final List<Map<String, dynamic>> options;
}

class AdoptionRow {
  const AdoptionRow({
    required this.crop,
    required this.recommendedHa,
    required this.reportedHa,
    this.adherencePct,
    this.harvestReportsCount = 0,
    this.totalHarvestKg = 0,
    this.avgYieldMtHa,
    this.avgSalePriceRsKg,
    this.dataAvailable = true,
  });

  final String crop;
  final double recommendedHa;
  final double reportedHa;
  final double? adherencePct;
  final int harvestReportsCount;
  final double totalHarvestKg;
  final double? avgYieldMtHa;
  final double? avgSalePriceRsKg;
  final bool dataAvailable;
}

class OfficerDecision {
  const OfficerDecision({
    required this.id,
    required this.runId,
    required this.decision,
    required this.date,
    required this.assumptions,
    required this.recordHash,
  });

  final String id;
  final String runId;
  final String decision;
  final String date;
  final String assumptions;
  final String recordHash;
}

class OfficerRepository extends ChangeNotifier {
  OfficerRepository({ApiClient? apiClient, AuthRepository? auth})
    : _client = apiClient ?? ApiClient(),
      _auth = auth ?? AuthRepository.instance;

  final ApiClient _client;
  final AuthRepository _auth;
  Timer? _debounce;
  int _simulationGeneration = 0;
  bool _disposed = false;
  bool loadingForecast = false;
  bool simulating = false;
  bool savingDecision = false;
  bool loadingAdoption = false;
  bool loadingDecisions = false;
  bool loadingTimeline = false;
  bool loadingSources = false;
  String? forecastError;
  String? adoptionError;
  String? simulationError;
  String? decisionError;
  String? decisionsError;
  String? timelineError;
  String? modelVersion;
  String? dataVersion;
  String? forecastNote;
  double? simulatedSupply;
  double? simulatedSpi;
  double? simulatedGap;
  double? _baselineSupply;
  String _selectedCrop = 'big_onion';
  double? _customImportVolumeMt;
  double? _customLossPct;
  List<MonthlySupplyPoint> _points = [];
  List<AdoptionRow> _adoptionRows = [];
  List<GapTimelineEntry> _timelines = [];
  List<Map<String, dynamic>> _catalogueEntries = [];
  Map<String, dynamic>? _sourcesSummary;
  List<Map<String, dynamic>> _scoreboard = [];
  final List<OfficerDecision> _decisions = [];

  String get selectedCrop => _selectedCrop;
  double? get customImportVolumeMt => _customImportVolumeMt;
  double? get customLossPct => _customLossPct;
  List<GapTimelineEntry> get timelines => List.unmodifiable(_timelines);
  List<Map<String, dynamic>> get catalogueEntries => List.unmodifiable(_catalogueEntries);
  Map<String, dynamic>? get sourcesSummary => _sourcesSummary;
  List<Map<String, dynamic>> get scoreboard => List.unmodifiable(_scoreboard);
  bool get hasSimulation =>
      simulatedSupply != null && !simulating && simulationError == null;

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  Future<void> loadForecast() async {
    if (loadingForecast) return;
    loadingForecast = true;
    forecastError = null;
    _changed();
    try {
      final response = await _client.get<Map<String, dynamic>>(
        '/api/forecasts/latest',
        queryParameters: {'crop': _selectedCrop},
      );
      final data = response.data!;
      if (data['data_available'] == false) {
        throw const FormatException('No forecast available');
      }
      final crop = (data['crops'] as Map)[_selectedCrop] as Map;
      final series = crop['monthly_series'] as List;
      final parsed = series.map((item) {
        final row = item as Map;
        if (!RegExp(r'^\d{4}-(0[1-9]|1[0-2])$')
            .hasMatch(row['period'] as String)) {
          throw const FormatException('Invalid monthly period');
        }
        for (final key in ['supply_mt', 'demand_mt', 'spi_ratio']) {
          final value = (row[key] as num).toDouble();
          if (!value.isFinite || value < 0) {
            throw const FormatException('Invalid monthly value');
          }
        }
        return MonthlySupplyPoint(
          month: row['period'] as String,
          supply: (row['supply_mt'] as num).toDouble(),
          demand: (row['demand_mt'] as num).toDouble(),
          spi: (row['spi_ratio'] as num).toDouble(),
        );
      }).toList();
      if (parsed.isEmpty) {
        throw const FormatException('No monthly forecast available');
      }
      if (_disposed) return;
      _points = parsed;
      _selectedMonthIndex = parsed.length - 1;
      modelVersion = data['model_version'] as String?;
      dataVersion = data['data_version'] as String?;
      forecastNote = crop['monthly_series_note'] as String?;
    } catch (_) {
      if (!_disposed) {
        forecastError =
            'Unable to load forecasts. Check your connection and retry.';
      }
    } finally {
      loadingForecast = false;
      _changed();
    }
  }

  Future<void> simulate() async {
    _debounce?.cancel();
    final generation = ++_simulationGeneration;
    final requestedArea = _area;
    final requestedYield = _yieldValue;
    simulating = true;
    simulationError = null;
    _changed();
    try {
      final response = await _client.post<Map<String, dynamic>>(
        '/api/simulate',
        data: {
          'crop': _selectedCrop,
          if (requestedArea > 0) 'custom_planted_extent_ha': requestedArea,
          if (requestedYield > 0) 'custom_yield_mt_ha': requestedYield,
          if (_customImportVolumeMt != null)
            'custom_import_volume_mt': _customImportVolumeMt,
          if (_customLossPct != null) 'custom_loss_pct': _customLossPct,
        },
      );
      final data = response.data!;
      final serverArea = (data['area_ha'] as num?)?.toDouble();
      final serverYield = (data['yield_mt_ha'] as num?)?.toDouble();
      if (requestedArea <= 0 && serverArea != null && serverArea > 0) {
        _area = serverArea;
      }
      if (requestedYield <= 0 && serverYield != null && serverYield > 0) {
        _yieldValue = serverYield;
      }
      final supply = (data['simulated_supply_mt'] as num).toDouble();
      final spi = (data['simulated_spi_ratio'] as num).toDouble();
      final gap = (data['simulated_gap_mt'] as num).toDouble();
      if (!supply.isFinite ||
          !spi.isFinite ||
          !gap.isFinite ||
          supply < 0 ||
          spi < 0) {
        throw const FormatException('Invalid simulation result');
      }
      if (_disposed || generation != _simulationGeneration) return;
      simulatedSupply = supply;
      simulatedSpi = spi;
      simulatedGap = gap;
      if (_baselineSupply == null &&
          requestedArea <= 0 &&
          requestedYield <= 0) {
        _baselineSupply = supply;
      }
      modelVersion = data['model_version'] as String?;
      dataVersion = data['data_version'] as String?;
    } catch (_) {
      if (!_disposed && generation == _simulationGeneration) {
        simulatedSupply = null;
        simulatedSpi = null;
        simulatedGap = null;
        simulationError = 'Simulation failed. Check your connection and retry.';
      }
    } finally {
      if (generation == _simulationGeneration) {
        simulating = false;
        _changed();
      }
    }
  }

  static final OfficerRepository instance = OfficerRepository();

  double _area = 0;
  double _yieldValue = 0;
  int _selectedMonthIndex = 0;

  double get area => _area;
  double get yieldValue => _yieldValue;
  int get selectedMonthIndex => _selectedMonthIndex;

  List<OfficerDecision> get decisions => List.unmodifiable(_decisions);

  void setSelectedCrop(String cropId) {
    if (_selectedCrop == cropId) return;
    _selectedCrop = cropId;
    _baselineSupply = null;
    loadForecast();
    simulate();
    _changed();
  }

  void updateWhatIf({
    required double area,
    required double yieldValue,
    double? importVolumeMt,
    double? lossPct,
  }) {
    _area = area;
    _yieldValue = yieldValue;
    if (importVolumeMt != null) _customImportVolumeMt = importVolumeMt;
    if (lossPct != null) _customLossPct = lossPct;
    // Invalidate in-flight results as soon as the inputs change.
    ++_simulationGeneration;
    simulatedSupply = null;
    simulatedSpi = null;
    simulatedGap = null;
    simulating = true;
    simulationError = null;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), simulate);
    _changed();
  }

  void resetWhatIf() {
    _area = 0;
    _yieldValue = 0;
    _customImportVolumeMt = null;
    _customLossPct = null;
    simulatedSupply = null;
    simulatedSpi = null;
    simulatedGap = null;
    simulationError = null;
    simulate();
    _changed();
  }

  void setSelectedMonth(int index) {
    _selectedMonthIndex = index;
    notifyListeners();
  }

  bool _showGroundTruthOverlay = false;
  bool get showGroundTruthOverlay => _showGroundTruthOverlay;

  void toggleGroundTruthOverlay() {
    _showGroundTruthOverlay = !_showGroundTruthOverlay;
    notifyListeners();
  }

  int get totalFarmerReportsCount => FarmerRepository.instance.reports.length;

  double get totalReportedHectares {
    return FarmerRepository.instance.reports.fold(
      0.0,
      (sum, r) => sum + (r.areaAcres * 0.404686),
    );
  }

  dynamic get latestReport => FarmerRepository.instance.reports.isNotEmpty
      ? FarmerRepository.instance.reports.first
      : null;

  double getExtraReportedHaForCrop(String cropKeyword) {
    return FarmerRepository.instance.reports
        .where(
          (r) =>
              r.cropId.toLowerCase().contains(cropKeyword.toLowerCase()) ||
              r.cropNameEn.toLowerCase().contains(cropKeyword.toLowerCase()),
        )
        .fold(0.0, (sum, r) => sum + (r.areaAcres * 0.404686));
  }

  double get projectedAnnualHarvest => simulatedSupply ?? 0;
  double get percentageChange =>
      _baselineSupply == null || _baselineSupply == 0 || simulatedSupply == null
      ? 0
      : (simulatedSupply! / _baselineSupply! - 1) * 100;
  List<MonthlySupplyPoint> getMonthlyPoints({bool useGroundTruth = false}) =>
      List.unmodifiable(_points);

  List<AdoptionRow> getAdoptionRows() {
    return List.unmodifiable(_adoptionRows);
  }

  Future<void> loadTimeline() async {
    if (loadingTimeline) return;
    loadingTimeline = true;
    timelineError = null;
    _changed();
    try {
      final res = await _client.get<Map<String, dynamic>>(
        '/api/forecasts/gap-timeline',
      );
      final root = res.data!;
      final raw = root['timelines'] as List? ?? const [];
      _timelines = raw.whereType<Map>().map((item) {
        final m = Map<String, dynamic>.from(item);
        return GapTimelineEntry(
          cropId: m['crop_id']?.toString() ?? '',
          cropName: m['crop_name']?.toString() ?? m['crop_id']?.toString() ?? '',
          season: m['season']?.toString() ?? '',
          targetPeriod: m['target_period']?.toString() ?? '',
          decisionDeadline: m['decision_deadline']?.toString() ?? '',
          daysRemaining: (m['days_remaining'] as num?)?.toInt() ?? 0,
          importLeadWeeks: (m['import_lead_weeks'] as num?)?.toInt() ?? 0,
          gapMidMt: (m['gap_mid_mt'] as num?)?.toDouble() ?? 0,
          gapBestMt: (m['gap_best_mt'] as num?)?.toDouble() ?? 0,
          gapWorstMt: (m['gap_worst_mt'] as num?)?.toDouble() ?? 0,
          recommendedAction: m['recommended_action']?.toString() ?? '',
          status: m['status']?.toString() ?? 'Monitoring',
          options: (m['options'] as List? ?? const [])
              .whereType<Map>()
              .map((o) => Map<String, dynamic>.from(o))
              .toList(),
        );
      }).toList();
    } catch (_) {
      if (!_disposed) {
        timelineError = 'Unable to load gap & import timeline. Check connection.';
      }
    } finally {
      loadingTimeline = false;
      _changed();
    }
  }

  Future<void> loadDecisions() async {
    if (loadingDecisions) return;
    loadingDecisions = true;
    decisionsError = null;
    _changed();
    try {
      dynamic resData;
      try {
        final r1 = await _client.get<dynamic>('/api/decisions');
        resData = r1.data;
      } catch (_) {
        final r2 = await _client.get<dynamic>('/api/history/decisions');
        resData = r2.data;
      }
      if (resData is List) {
        final loaded = resData.whereType<Map>().map((item) {
          final m = Map<String, dynamic>.from(item);
          final assump = m['assumptions'];
          final assumpText = assump is Map
              ? assump.entries.map((e) => '${e.key}: ${e.value}').join('; ')
              : (m['rationale']?.toString() ?? '');
          return OfficerDecision(
            id: m['decision_id']?.toString() ?? '',
            runId: m['run_id']?.toString() ?? '',
            decision: m['rationale']?.toString() ??
                '${m['action_type'] ?? 'Action'} (${m['crop_id'] ?? ''})',
            date: m['timestamp']?.toString() ?? m['decided_at']?.toString() ?? '',
            assumptions: assumpText,
            recordHash: (m['record_hash'] ?? m['hash'])?.toString() ?? '',
          );
        }).where((d) => d.id.isNotEmpty).toList();
        if (!_disposed) {
          _decisions
            ..clear()
            ..addAll(loaded);
        }
      }
    } catch (_) {
      if (!_disposed) {
        decisionsError = 'Unable to refresh server decision ledger.';
      }
    } finally {
      loadingDecisions = false;
      _changed();
    }
  }

  Future<void> loadDataSources() async {
    if (loadingSources) return;
    loadingSources = true;
    _changed();
    try {
      try {
        final cRes = await _client.get<dynamic>('/api/catalogue');
        if (cRes.data is List) {
          _catalogueEntries = (cRes.data as List)
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      } catch (_) {}
      try {
        final sRes = await _client.get<Map<String, dynamic>>(
          '/api/catalogue/sources-summary',
        );
        if (sRes.data != null) {
          _sourcesSummary = Map<String, dynamic>.from(sRes.data!);
        }
      } catch (_) {}
      try {
        final eRes = await _client.get<Map<String, dynamic>>(
          '/api/evaluation/scoreboard',
        );
        final sb = eRes.data?['scoreboard'];
        if (sb is List) {
          _scoreboard = sb
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList();
        }
      } catch (_) {}
    } finally {
      loadingSources = false;
      _changed();
    }
  }

  Future<void> loadAdoption() async {
    if (loadingAdoption) return;
    loadingAdoption = true;
    adoptionError = null;
    _changed();
    try {
      final loaded = <AdoptionRow>[];
      final response = await _client.get<Map<String, dynamic>>(
        '/api/adoption/summary',
        queryParameters: {'crop_id': 'big_onion', 'season': 'Maha 2025/2026'},
      );
      loaded.add(_parseAdoptionRow(response.data!, fallbackCrop: 'big_onion'));
      try {
        final chilliRes = await _client.get<Map<String, dynamic>>(
          '/api/adoption/summary',
          queryParameters: {'crop_id': 'chilli', 'season': 'Maha 2025/2026'},
        );
        if (chilliRes.data != null) {
          loaded.add(_parseAdoptionRow(chilliRes.data!, fallbackCrop: 'chilli'));
        }
      } catch (_) {}
      _adoptionRows = loaded;
    } catch (_) {
      _adoptionRows = [];
      adoptionError = 'Unable to load adoption data. Check your connection.';
    } finally {
      loadingAdoption = false;
      _changed();
    }
  }

  static AdoptionRow _parseAdoptionRow(
    Map<String, dynamic> data, {
    required String fallbackCrop,
  }) {
    final acreage = data['acreage'];
    if (acreage is! Map) {
      throw const FormatException('Invalid adoption response');
    }
    final target = (acreage['target_area_ha'] as num?)?.toDouble();
    final reported = (acreage['reported_planted_area_ha'] as num?)?.toDouble();
    if (target == null || reported == null || target < 0 || reported < 0) {
      throw const FormatException('Invalid adoption acreage');
    }
    final recAdh = data['recommendation_adherence'] as Map?;
    final outcomes = data['realized_outcomes'] as Map?;
    return AdoptionRow(
      crop: data['crop_id']?.toString() ?? fallbackCrop,
      recommendedHa: target,
      reportedHa: reported,
      adherencePct: (recAdh?['adherence_pct'] as num?)?.toDouble(),
      harvestReportsCount: (outcomes?['reports_count'] as num?)?.toInt() ?? 0,
      totalHarvestKg: (outcomes?['total_harvest_kg'] as num?)?.toDouble() ?? 0,
      avgYieldMtHa: (outcomes?['average_yield_mt_ha'] as num?)?.toDouble(),
      avgSalePriceRsKg: (outcomes?['average_sale_price_rs_kg'] as num?)?.toDouble(),
      dataAvailable: data['data_available'] == true,
    );
  }

  Future<OfficerDecision?> recordDecision(
    String decisionText, {
    String crop = 'Big onion',
    String actionType = 'adjust_area',
    double? quantity,
    String unit = 'ha',
  }) async {
    if (savingDecision) return null;
    savingDecision = true;
    decisionError = null;
    _changed();
    try {
      final me = await _client.get<Map<String, dynamic>>('/api/auth/me');
      final profile = me.data!['user'] is Map
          ? me.data!['user'] as Map
          : me.data!;
      if (![
            'officer',
            'admin',
          ].contains(profile['role']?.toString().toLowerCase()) ||
          !_auth.authenticated) {
        throw const FormatException('Officer sign-in required');
      }
      final officerId =
          profile['officer_id'] ?? profile['username'] ?? profile['sub'];
      if (officerId is! String || officerId.isEmpty) {
        throw const FormatException('Missing identity');
      }
      final response = await _client.post<Map<String, dynamic>>(
        '/api/history/log-action',
        data: {
          'crop_id': 'big_onion',
          'officer_id': officerId,
          'action_type': actionType,
          'quantity': quantity ?? _area,
          'unit': unit,
          'rationale': decisionText,
          if (modelVersion != null) 'model_version': modelVersion,
          if (dataVersion != null) 'data_version': dataVersion,
          'assumptions': {
            'area_ha': _area,
            'yield_mt_ha': _yieldValue,
            'simulated_supply_mt': simulatedSupply,
            'simulated_spi_ratio': simulatedSpi,
          },
        },
      );
      final data = response.data!;
      final hash = data['record_hash'];
      final runId = data['run_id'];
      final id = data['decision_id'];
      final timestamp = data['timestamp'];
      if (hash is! String ||
          !RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(hash) ||
          runId is! String ||
          runId.isEmpty ||
          id is! String ||
          id.isEmpty ||
          timestamp is! String ||
          timestamp.isEmpty) {
        throw const FormatException(
          'The server response is missing a valid decision ID, run ID, timestamp, or SHA-256 record hash.',
        );
      }
      final decision = OfficerDecision(
        id: id,
        runId: runId,
        recordHash: hash,
        decision: decisionText,
        date: timestamp,
        assumptions: 'Area: $_area ha; yield: $_yieldValue t/ha',
      );
      if (_disposed) return null;
      _decisions.insert(0, decision);
      return decision;
    } catch (error) {
      if (!_disposed) {
        final detail = switch (error) {
          ApiRequestException(:final message) =>
            'Server request failed: $message. Check your connection, API address, and officer sign-in.',
          FormatException(:final message) =>
            'The server response could not be verified: $message',
          _ => 'Unexpected ${error.runtimeType} while recording the directive.',
        };
        decisionError =
            '$detail If the request may have reached the server, check the server ledger before retrying.';
      }
      return null;
    } finally {
      savingDecision = false;
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    ++_simulationGeneration;
    super.dispose();
  }
}
