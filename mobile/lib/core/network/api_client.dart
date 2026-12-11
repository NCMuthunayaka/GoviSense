import 'transport_policy.dart';
import '../../features/auth/data/auth_repository.dart';
import '../monitoring/monitoring_service.dart';

import 'package:dio/dio.dart';

import '../config/app_config.dart';
import 'api_exceptions.dart';

class ApiClient {
  ApiClient({Dio? dio})
    : _customDio = dio,
      _client = secureApiDio(
        dio ??
            Dio(
              BaseOptions(
                baseUrl: AppConfig.apiBaseUrl,
                headers: {
                  'Accept': 'application/json',
                  'Content-Type': 'application/json',
                },
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 10),
              ),
            ),
      );

  final Dio? _customDio;
  final Dio _client;

  Dio get _dio {
    if (_customDio == null) _client.options.baseUrl = AppConfig.apiBaseUrl;
    return _client;
  }

  Options get _authOptions => Options(
    headers: {
      if (AuthRepository.instance.accessToken != null)
        'Authorization': [
          'Bearer',
          AuthRepository.instance.accessToken,
        ].join(' '),
    },
  );

  String _requestErrorMessage(DioException error) {
    final responseData = error.response?.data;
    if (responseData is Map && responseData['detail'] is String) {
      return responseData['detail'] as String;
    }
    final statusCode = error.response?.statusCode;
    if (statusCode != null) return 'Server returned HTTP $statusCode.';
    return error.message ?? 'The request could not be completed.';
  }

  Future<Response<T>> _executeWithRefresh<T>(
    String method,
    String path,
    Future<Response<T>> Function() requestFn,
  ) async {
    final sw = Stopwatch()..start();
    try {
      final response = await requestFn();
      sw.stop();
      MonitoringService.instance.recordApiMetric(
        path: path,
        method: method,
        durationMs: sw.elapsedMilliseconds,
        statusCode: response.statusCode,
      );
      return response;
    } on DioException catch (error) {
      if (error.response?.statusCode == 401) {
        final refreshed = await AuthRepository.instance.refreshSession();
        if (refreshed) {
          try {
            final retried = await requestFn();
            sw.stop();
            MonitoringService.instance.recordApiMetric(
              path: path,
              method: method,
              durationMs: sw.elapsedMilliseconds,
              statusCode: retried.statusCode,
            );
            return retried;
          } on DioException catch (retryError) {
            sw.stop();
            MonitoringService.instance.recordApiMetric(
              path: path,
              method: method,
              durationMs: sw.elapsedMilliseconds,
              statusCode: retryError.response?.statusCode,
              errorMessage: retryError.message,
            );
            if (retryError.response?.statusCode == 401) {
              await AuthRepository.instance.logout();
            }
            throw ApiRequestException(_requestErrorMessage(retryError));
          }
        }
        await AuthRepository.instance.logout();
      }
      sw.stop();
      MonitoringService.instance.recordApiMetric(
        path: path,
        method: method,
        durationMs: sw.elapsedMilliseconds,
        statusCode: error.response?.statusCode,
        errorMessage: error.message,
      );
      throw ApiRequestException(_requestErrorMessage(error));
    }
  }

  Future<Response<T>> get<T>(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) => _executeWithRefresh(
    'GET',
    path,
    () => _dio.get<T>(
      path,
      queryParameters: queryParameters,
      options: _authOptions,
    ),
  );

  Future<Response<T>> post<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
  }) => _executeWithRefresh(
    'POST',
    path,
    () => _dio.post<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: _authOptions,
    ),
  );

  Future<Response<T>> put<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
  }) => _executeWithRefresh(
    'PUT',
    path,
    () => _dio.put<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: _authOptions,
    ),
  );

  Future<Response<T>> delete<T>(
    String path, {
    dynamic data,
    Map<String, dynamic>? queryParameters,
  }) => _executeWithRefresh(
    'DELETE',
    path,
    () => _dio.delete<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      options: _authOptions,
    ),
  );
}
