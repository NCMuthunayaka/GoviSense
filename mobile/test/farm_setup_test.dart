import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mobile/core/network/api_client.dart';
import 'package:mobile/features/farmer/models/farmer_profile.dart';
import 'package:mobile/features/farmer/services/farmer_api_service.dart';
import 'package:mobile/features/farmer/data/farmer_repository.dart';
import 'package:mobile/features/farmer/presentation/widgets/farm_setup_form.dart';
import 'package:mobile/features/farmer/presentation/farmer_page.dart';

void main() {
  const empty = FarmerProfile(
    farmerId: '',
    name: '',
    district: '',
    division: '',
    totalLandAcres: 0,
    primaryCrop: '',
    lastSyncTime: '',
  );
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('older backend results and ignored setup saves are rejected', () async {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (r, h) {
          h.resolve(
            Response(
              requestOptions: r,
              statusCode: 200,
              data: r.method == 'POST'
                  ? {
                      'profile': {'soil_ph': 6.5},
                    }
                  : {
                      'top3': [
                        {'crop_id': 'tomato', 'crop_name': 'Tomato'},
                      ],
                    },
            ),
          );
        },
      ),
    );
    final api = FarmerApiService(apiClient: ApiClient(dio: dio));
    final complete = empty.copyWith(
      farmerId: 'test',
      district: 'Matale',
      totalLandAcres: 1,
      waterSource: 'well',
      waterReliability: 'limited',
      plantingMonth: 11,
      isRainfed: false,
      conditionsConfirmed: true,
    );
    final batch = await api.getTop3RecommendationsWithMeta(complete);
    expect(batch!.crops, isEmpty);
    expect(batch.message, contains('server has not been updated'));
    expect(await api.saveFarmerProfile(complete), isFalse);
    expect(api.lastProfileSaveError, contains('did not confirm'));
  });

  testWidgets(
    'home shows farm setup before crops and never calls top3 without inputs',
    (tester) async {
      int recommendations = 0;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, h) {
            if (r.path == '/api/farmer/top3') recommendations++;
            h.resolve(Response(requestOptions: r, statusCode: 200, data: {}));
          },
        ),
      );
      final repo = FarmerRepository(
        apiService: FarmerApiService(apiClient: ApiClient(dio: dio)),
      );
      await tester.pumpWidget(MaterialApp(home: FarmerPage(repository: repo)));
      await tester.pumpAndSettle();
      expect(find.text('Tell us about your farm first'), findsOneWidget);
      expect(find.byType(FarmSetupForm), findsOneWidget);
      expect(recommendations, 0);
      await tester.pumpWidget(const SizedBox());
      repo.dispose();
    },
  );

  test(
    'new farm has unknown measurements and request does not invent them',
    () async {
      expect(empty.soilPh, isNull);
      expect(empty.isRainfed, isNull);
      expect(empty.setupComplete, isFalse);
      final dio = Dio();
      Map<String, dynamic>? query;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, h) {
            query = r.queryParameters;
            h.resolve(
              Response(
                requestOptions: r,
                statusCode: 200,
                data: {
                  'data_available': false,
                  'top3': [],
                  'recommendation_level': 'general',
                  'setup_required': true,
                  'missing_inputs': ['district', 'water_source'],
                  'message': 'Complete farm setup',
                },
              ),
            );
          },
        ),
      );
      final api = FarmerApiService(apiClient: ApiClient(dio: dio));
      final result = await api.getTop3RecommendationsWithMeta(empty);
      expect(query, isNull, reason: 'No recommendation request before setup');
      expect(result!.setupRequired, isTrue);
      expect(result.crops, isEmpty);
    },
  );

  test(
    'saved profile loads before recommendations; clearing pH persists null',
    () async {
      final profileReady = Completer<void>();
      final calls = <String>[];
      final queries = <Map<String, dynamic>>[];
      Map<String, dynamic>? savedBody;
      bool failSave = false;
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (r, h) async {
            calls.add('${r.method} ${r.path}');
            Object body = {};
            if (r.path == '/api/farmer/profile' && r.method == 'GET') {
              await profileReady.future;
              body = {
                'profile': {
                  'district': 'Matale',
                  'total_land_ha': 1.0,
                  'soil_ph': 7.2,
                  'irrigation_type': 'rainfed',
                  'water_source': 'rainfall',
                  'water_reliability': 'uncertain',
                  'planting_month': 11,
                  'conditions_confirmed': true,
                },
              };
            } else if (r.path == '/api/farmer/profile') {
              savedBody = Map<String, dynamic>.from(r.data as Map);
              body = {'profile': savedBody};
            } else if (r.path == '/api/farmer/top3') {
              queries.add(Map.of(r.queryParameters));
              body = {
                'data_available': true,
                'top3': [],
                'recommendation_level': 'preliminary',
                'setup_required': false,
              };
            }
            h.resolve(
              Response(
                requestOptions: r,
                statusCode: failSave && r.method == 'POST' ? 503 : 200,
                data: body,
              ),
            );
          },
        ),
      );
      final repo = FarmerRepository(
        apiService: FarmerApiService(apiClient: ApiClient(dio: dio)),
      );
      repo.syncWithAuthUser(username: 'test', pseudonymousId: 'test-farm');
      final refresh = repo.refreshRecommendations();
      await Future<void>.delayed(Duration.zero);
      expect(queries, isEmpty);
      profileReady.complete();
      await refresh;
      expect(queries, hasLength(1));
      expect(queries.single['soil_ph'], 7.2);
      expect(queries.single['district'], 'Matale');
      expect(queries.single['conditions_confirmed'], isTrue);
      expect(await repo.updateProfile(clearSoilPh: true), isTrue);
      expect(savedBody!['soil_ph'], isNull);
      expect(repo.profile.soilPh, isNull);
      expect(queries.last.containsKey('soil_ph'), isFalse);
      expect(
        await repo.updateProfile(
          soilPh: 5.4,
          waterSource: 'well',
          isRainfed: false,
          waterReliability: 'limited',
          plantingMonth: 3,
        ),
        isTrue,
      );
      expect(queries.last['soil_ph'], 5.4);
      expect(queries.last['water_source'], 'well');
      expect(queries.last['water_reliability'], 'limited');
      expect(queries.last['planting_month'], 3);
      failSave = true;
      expect(await repo.updateProfile(soilPh: 6.1), isFalse);
      expect(repo.profile.soilPh, 5.4);
      repo.dispose();
    },
  );

  testWidgets(
    'setup asks for measured pH or an explicit unknown choice before proceeding',
    (tester) async {
      final repo = FarmerRepository();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: FarmSetupForm(repository: repo)),
          ),
        ),
      );
      expect(find.text('I do not know my soil pH'), findsOneWidget);
      expect(find.text('Measured soil pH (0–14)'), findsOneWidget);
      await tester.ensureVisible(find.text('Save and get recommendations'));
      await tester.tap(find.text('Save and get recommendations'));
      await tester.pump();
      expect(find.text('Please select Water source'), findsOneWidget);
      expect(find.text('Please select Planting month'), findsOneWidget);
      expect(
        find.text('Enter a measured pH from 0 to 14, or choose unknown'),
        findsOneWidget,
      );
      expect(repo.profile.conditionsConfirmed, isFalse);
      await tester.ensureVisible(find.text('I do not know my soil pH'));
      await tester.tap(find.text('I do not know my soil pH'));
      await tester.pump();
      expect(find.text('Measured soil pH (0–14)'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      repo.dispose();
    },
  );
}
