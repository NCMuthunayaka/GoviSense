import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile/core/config/app_status_service.dart';
import 'package:mobile/core/network/api_client.dart';
import 'package:mobile/features/auth/data/auth_repository.dart';
import 'package:mobile/features/farmer/data/farmer_repository.dart';
import 'package:mobile/features/farmer/presentation/verify_receipt_page.dart';
import 'package:mobile/features/farmer/services/farmer_api_service.dart';
import 'package:mobile/features/officer/data/officer_repository.dart';
import 'package:mobile/shared/widgets/global_status_banner.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestClient extends ApiClient {
  _TestClient(Dio dio) : super(dio: dio);
}

class _TestAuth extends AuthRepository {
  @override
  bool get authenticated => true;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('AppStatusService parses maintenance, force update, and submits survey', () async {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/api/app/status') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'status': 'maintenance',
                  'min_supported_version': '2.0.0',
                  'latest_version': '2.1.0',
                  'force_update': true,
                  'maintenance_mode': true,
                  'maintenance_banner': 'Planned DB upgrade',
                  'incident_banner': 'Weather feed delayed',
                  'support': {'email': 'help@govisense.lk', 'phone': '+94110000000'},
                },
              ),
            );
          } else if (options.path == '/api/feedback/survey') {
            handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: {'status': 'RECORDED'}),
            );
          } else {
            handler.resolve(Response(requestOptions: options, statusCode: 200, data: {}));
          }
        },
      ),
    );

    final svc = AppStatusService(apiClient: _TestClient(dio));
    final st = await svc.refresh();
    expect(st.needsUpdate, isTrue);
    expect(st.maintenanceMode, isTrue);
    expect(st.maintenanceBanner, 'Planned DB upgrade');
    expect(st.incidentBanner, 'Weather feed delayed');
    expect(st.supportEmail, 'help@govisense.lk');

    final sent = await svc.submitSurvey(rating: 5, category: 'usability', comment: 'Helpful');
    expect(sent, isTrue);
  });

  test('FarmerApiService parses QR receipt URL and verifies checksum without PII', () async {
    final hash = List.filled(64, 'd').join();
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/api/feedback/planting-reports/REP-P1-1/receipt') {
            final match = options.queryParameters['receipt_hash'] == hash;
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'report_id': 'REP-P1-1', 'verified': match},
              ),
            );
          } else {
            handler.resolve(Response(requestOptions: options, statusCode: 404, data: {}));
          }
        },
      ),
    );

    final url = 'https://api.govisense.lk/api/feedback/planting-reports/REP-P1-1/receipt?receipt_hash=$hash';
    final parsed = FarmerApiService.parseReceiptQrUrl(url);
    expect(parsed, isNotNull);
    expect(parsed!.reportId, 'REP-P1-1');
    expect(parsed.receiptHash, hash);

    final api = FarmerApiService(apiClient: _TestClient(dio));
    expect(await api.verifyReceipt('REP-P1-1', hash), isTrue);
    expect(await api.verifyReceipt('REP-P1-1', List.filled(64, 'e').join()), isFalse);
  });

  test('FarmerRepository loads saved profile from server instead of defaults', () async {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/api/farmer/profile') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'status': 'OK',
                  'profile': {
                    'pseudonymous_id': 'LK-MAT-99',
                    'district': 'Matale',
                    'divisional_secretariat': 'Dambulla',
                    'total_land_ha': 2.0,
                    'irrigation_type': 'rainfed',
                    'soil_ph': 6.8,
                    'consent_given': true,
                    'language': 'ta',
                  },
                },
              ),
            );
          } else if (options.path == '/api/farmer/top3') {
            handler.resolve(Response(requestOptions: options, statusCode: 200, data: {'data_available': true, 'top3': []}));
          } else {
            handler.resolve(Response(requestOptions: options, statusCode: 200, data: {}));
          }
        },
      ),
    );

    final repo = FarmerRepository(apiService: FarmerApiService(apiClient: _TestClient(dio)));
    repo.syncWithAuthUser(username: 'f99', pseudonymousId: 'LK-MAT-99');
    await repo.loadSavedProfile();
    expect(repo.profile.district, 'Matale');
    expect(repo.profile.isRainfed, isTrue);
    expect(repo.profile.soilPh, 6.8);
    expect(repo.profileLanguage, 'ta');
    repo.dispose();
  });

  test('OfficerRepository loads server timeline, decision ledger, sources, and custom assumptions', () async {
    final hash = List.filled(64, 'b').join();
    final capturedSim = <Map<String, dynamic>>[];
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path == '/api/forecasts/gap-timeline') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'timelines': [
                    {
                      'crop_id': 'big_onion',
                      'crop_name': 'Big Onion',
                      'season': 'Maha 2025/2026',
                      'target_period': '2026-10',
                      'decision_deadline': '2026-12-20',
                      'days_remaining': 14,
                      'import_lead_weeks': 7,
                      'gap_mid_mt': -2500.0,
                      'gap_best_mt': -1750.0,
                      'gap_worst_mt': -3500.0,
                      'recommended_action': 'Dynamic JIT Import',
                      'status': 'Action Required',
                      'options': [],
                    },
                  ],
                },
              ),
            );
          } else if (options.path == '/api/decisions') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: [
                  {
                    'decision_id': 'DEC-P1-1',
                    'run_id': 'RUN-P1-1',
                    'rationale': 'Hold buffer stock',
                    'timestamp': '2026-12-01T00:00:00Z',
                    'record_hash': hash,
                    'assumptions': {'loss_pct': 0.12},
                  },
                ],
              ),
            );
          } else if (options.path == '/api/catalogue') {
            handler.resolve(Response(requestOptions: options, statusCode: 200, data: [{'dataset_id': 'cbsl', 'title': 'CBSL'}]));
          } else if (options.path == '/api/catalogue/sources-summary') {
            handler.resolve(Response(requestOptions: options, statusCode: 200, data: {'total_records': 100, 'real_count': 60, 'real_pct': 60.0}));
          } else if (options.path == '/api/evaluation/scoreboard') {
            handler.resolve(Response(requestOptions: options, statusCode: 200, data: {'scoreboard': [{'crop': 'big_onion', 'module': 'A2'}]}));
          } else if (options.path == '/api/simulate') {
            capturedSim.add(Map<String, dynamic>.from(options.data as Map));
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'simulated_supply_mt': 21000,
                  'simulated_spi_ratio': 0.95,
                  'simulated_gap_mt': -400,
                },
              ),
            );
          } else {
            handler.resolve(Response(requestOptions: options, statusCode: 200, data: {}));
          }
        },
      ),
    );

    final auth = _TestAuth();
    final repo = OfficerRepository(apiClient: _TestClient(dio), auth: auth);
    await repo.loadTimeline();
    await repo.loadDecisions();
    await repo.loadDataSources();
    expect(repo.timelines, hasLength(1));
    expect(repo.timelines.first.recommendedAction, 'Dynamic JIT Import');
    expect(repo.decisions, hasLength(1));
    expect(repo.decisions.first.id, 'DEC-P1-1');
    expect(repo.catalogueEntries, hasLength(1));
    expect(repo.sourcesSummary?['real_pct'], 60.0);
    expect(repo.scoreboard, hasLength(1));

    repo.updateWhatIf(area: 2200, yieldValue: 16, importVolumeMt: 1200, lossPct: 0.12);
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(capturedSim.last['custom_import_volume_mt'], 1200.0);
    expect(capturedSim.last['custom_loss_pct'], 0.12);

    repo.dispose();
    auth.dispose();
  });

  testWidgets('VerifyReceiptPage and GlobalStatusBanner render cleanly', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              GlobalStatusBanner(
                isOffline: true,
                pendingCount: 2,
                autoRefresh: false,
              ),
              Expanded(child: VerifyReceiptPage()),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Offline mode'), findsOneWidget);
    expect(find.text('Verify Against Server'), findsOneWidget);
  });
}

