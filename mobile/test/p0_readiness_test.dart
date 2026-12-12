import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:mobile/core/monitoring/monitoring_service.dart';
import 'package:mobile/core/network/api_client.dart';
import 'package:mobile/core/notifications/notification_service.dart';
import 'package:mobile/features/auth/data/auth_repository.dart';
import 'package:mobile/features/farmer/data/farmer_repository.dart';
import 'package:mobile/features/farmer/models/farmer_profile.dart';
import 'package:mobile/features/farmer/services/farmer_api_service.dart';

String _makeJwt({
  required int expOffsetSeconds,
  String sub = 'farmer@test.lk',
}) {
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + expOffsetSeconds;
  final payload = base64Url.encode(
    utf8.encode(jsonEncode({'sub': sub, 'exp': exp})),
  );
  return 'hdr.$payload.sig';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('AuthRepository stores refresh token, rotates session, and revokes on logout', () async {
    String? loggedOutRefresh;
    String? activeAccess = _makeJwt(expOffsetSeconds: 3600);
    String activeRefresh = _makeJwt(expOffsetSeconds: 86400);

    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path.endsWith('/login')) {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'access_token': activeAccess,
                  'refresh_token': activeRefresh,
                },
              ),
            );
          } else if (options.path.endsWith('/refresh')) {
            expect(options.data['refresh_token'], activeRefresh);
            activeAccess = _makeJwt(expOffsetSeconds: 7200);
            activeRefresh = _makeJwt(expOffsetSeconds: 172800);
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'access_token': activeAccess,
                  'refresh_token': activeRefresh,
                },
              ),
            );
          } else if (options.path.endsWith('/logout')) {
            loggedOutRefresh = options.data?['refresh_token']?.toString();
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {'status': 'LOGGED_OUT'},
              ),
            );
          } else if (options.path.endsWith('/me')) {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'username': 'farmer@test.lk',
                  'role': 'farmer',
                  'email_verified': true,
                  'terms_accepted': true,
                  'pseudonymous_id': 'LK-FM-TEST1',
                },
              ),
            );
          } else {
            handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: {}),
            );
          }
        },
      ),
    );

    final auth = AuthRepository(dio: dio);
    await auth.login('farmer@test.lk', 'Secret@123');
    expect(auth.refreshToken, isNotNull);
    expect(auth.emailVerified, isTrue);
    expect(auth.termsAccepted, isTrue);

    final ok = await auth.refreshSession();
    expect(ok, isTrue);
    expect(auth.accessToken, activeAccess);

    final expectedRevoke = auth.refreshToken;
    await auth.logout();
    expect(loggedOutRefresh, expectedRevoke);
    expect(
      await const FlutterSecureStorage().read(key: 'refresh_token'),
      isNull,
    );
    expect(auth.authenticated, isFalse);
    auth.dispose();
  });

  test('FarmerRepository persists pending planting and harvest reports across restart and reconciles duplicates', () async {
    final hash = List.filled(64, 'c').join();
    bool serverOnline = false;
    bool duplicateAlreadySaved = false;

    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (!serverOnline) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
              ),
            );
            return;
          }
          if (options.path == '/api/feedback/planting-report') {
            if (duplicateAlreadySaved) {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'status': 'ERROR',
                    'report_id': 'REP-DUP-1',
                    'message': 'Duplicate planting report detected',
                  },
                ),
              );
            } else {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'status': 'ACCEPTED',
                    'report_id': 'REP-SYNC-1',
                    'receipt_hash': hash,
                  },
                ),
              );
            }
          } else if (options.path == '/api/farmer/reports') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'farmer_id': 'LK-FM-01',
                  'planting_reports': [
                    {
                      'report_id': 'REP-DUP-1',
                      'crop_id': 'big_onion',
                      'season': 'Maha 2026/2027',
                      'actual_area_ha': 0.81,
                      'receipt_hash': hash,
                      'status': 'verified',
                    },
                  ],
                  'harvest_reports': [],
                },
              ),
            );
          } else if (options.path == '/api/feedback/harvest-report') {
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'status': 'ACCEPTED',
                  'harvest_id': 'HVST-9001',
                  'yield_mt_per_ha': 14.5,
                  'flags': [],
                },
              ),
            );
          } else {
            handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: {}),
            );
          }
        },
      ),
    );

    final service = FarmerApiService(apiClient: _TestApiClient(dio));
    final repo1 = FarmerRepository(apiService: service);
    repo1.syncWithAuthUser(
      username: 'farmer1',
      district: 'Anuradhapura',
      pseudonymousId: 'LK-FM-01',
    );

    // 1. Submit while offline -> saved durably locally
    final pending = await repo1.submitPlantingReport(
      cropId: 'big_onion',
      areaAcres: 2.0,
      plantingDate: '2026-11-10',
      irrigationType: 'Minor Tank',
      seedSource: 'Certified DOA Seed',
    );
    expect(pending.hasVerifiedReceipt, isFalse);
    expect(pending.syncState, 'saved_locally');
    repo1.dispose();

    // 2. Simulate app restart -> new FarmerRepository restores queue from SharedPreferences
    final repo2 = FarmerRepository(apiService: service);
    repo2.syncWithAuthUser(
      username: 'farmer1',
      district: 'Anuradhapura',
      pseudonymousId: 'LK-FM-01',
    );
    await repo2.restoreOfflineState();
    expect(repo2.reports, hasLength(1));
    expect(repo2.reports.first.clientId, pending.clientId);

    // 3. Reconnect with uncertain duplicate -> reconciles to server REP-DUP-1 + receipt hash!
    serverOnline = true;
    duplicateAlreadySaved = true;
    final syncedCount = await repo2.retryPendingReports();
    expect(syncedCount, 1);
    final reconciled = repo2.reports.first;
    expect(reconciled.id, 'REP-DUP-1');
    expect(reconciled.hasVerifiedReceipt, isTrue);
    expect(reconciled.syncState, 'verified');

    // 4. Submit linked post-harvest outcome report
    final harvest = await repo2.submitHarvestReport(
      plantingReport: reconciled,
      areaHarvestedHa: 0.81,
      harvestQuantityKg: 11745,
      lossKg: 245,
      quantitySoldKg: 10500,
      quantityStoredKg: 1000,
      salePriceRsKg: 340,
      saleChannel: 'Dambulla DEC',
    );
    expect(harvest.isVerified, isTrue);
    expect(harvest.harvestId, 'HVST-9001');
    expect(repo2.harvestReportsForPlanting('REP-DUP-1'), hasLength(1));
    repo2.dispose();
  });

  test('Recommendations stop honestly when data_available is false and provenance fields map cleanly', () async {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'as_of': '2026-12-05',
                'model_cutoff': '2024-12-01',
                'model_version': 'LightGBM-v2.1',
                'data_version': 'abc123',
                'licence': 'Open Government Data Licence - Sri Lanka',
                'spi_formula':
                    'SPI = (Forecast Supply + Imports) / Projected Demand',
                'data_available': false,
                'message':
                    'Recommendations stopped: verified data unavailable.',
                'recommendation_level': 'preliminary',
                'setup_required': false,
                'top3': [],
              },
            ),
          );
        },
      ),
    );
    final service = FarmerApiService(apiClient: _TestApiClient(dio));
    final batch = await service.getTop3RecommendationsWithMeta(
      const FarmerProfile(
        farmerId: 'LK-FM-01',
        waterSource: 'well',
        waterReliability: 'reliable',
        plantingMonth: 11,
        conditionsConfirmed: true,
        name: 'Kamal',
        district: 'Anuradhapura',
        division: '',
        totalLandAcres: 2,
        primaryCrop: '',
        lastSyncTime: '',
      ),
    );
    expect(batch, isNotNull);
    expect(batch!.dataAvailable, isFalse);
    expect(batch.crops, isEmpty);
    expect(batch.licence, contains('Sri Lanka'));
  });

  test(
    'MonitoringService redacts sensitive tokens and respects opt-out consent',
    () async {
      await MonitoringService.instance.init();
      await MonitoringService.instance.setConsent(true);
      await MonitoringService.instance.recordCrash(
        'Auth failure Bearer secret.jwt.token',
      );
      expect(MonitoringService.instance.recentEvents, isNotEmpty);
      expect(
        MonitoringService.instance.recentEvents.first.message,
        isNot(contains('secret.jwt.token')),
      );
      await MonitoringService.instance.setConsent(false);
      expect(MonitoringService.instance.recentEvents, isEmpty);
    },
  );

  test('NotificationService parses deep link and persists notification preferences', () async {
    final svc = NotificationService();
    svc.handleDeepLinkUri(
      Uri.parse('https://app.govisense.lk/alerts?id=ALT-001'),
    );
    expect(svc.pendingDeepLinkAlertId, 'ALT-001');
    expect(svc.consumeDeepLinkAlertId(), 'ALT-001');
    expect(svc.consumeDeepLinkAlertId(), '');

    await svc.updatePreferences(
      const NotificationPreferences(
        alertsEnabled: true,
        marketAlerts: false,
        weatherAlerts: true,
        officerAlerts: true,
      ),
    );
    expect(svc.preferences.marketAlerts, isFalse);
  });
}

class _TestApiClient extends ApiClient {
  _TestApiClient(Dio dio) : super(dio: dio);
}
