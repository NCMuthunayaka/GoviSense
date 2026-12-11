import '../../../core/network/transport_policy.dart';
import '../../../core/notifications/notification_service.dart';

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../../core/config/app_config.dart';
import '../../farmer/data/farmer_repository.dart';

class AuthRepository extends ChangeNotifier {
  AuthRepository({Dio? dio, FlutterSecureStorage? storage})
    : _customDio = dio != null,
      _dio = secureApiDio(
        dio ??
            Dio(
              BaseOptions(
                baseUrl: AppConfig.apiBaseUrl,
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 25),
              ),
            ),
      ),
      _storage = storage ?? const FlutterSecureStorage();
  final bool _customDio;
  Dio get _client {
    if (!_customDio) _dio.options.baseUrl = AppConfig.apiBaseUrl;
    return _dio;
  }

  static final instance = AuthRepository();
  final Dio _dio;
  final FlutterSecureStorage _storage;
  String? _accessToken;
  String? _refreshToken;
  String? _role;
  String? _username;
  String? _name;
  String? _district;
  String? _pseudonymousId;
  bool _emailVerified = false;
  bool _phoneVerified = false;
  bool _termsAccepted = false;
  bool _officerVerified = false;
  bool _consentWithdrawn = false;
  Completer<bool>? _refreshInFlight;

  String? get accessToken => _accessToken;
  String? get refreshToken => _refreshToken;
  String? get role => _role;
  String? get username => _username;
  String? get name => _name;
  String? get district => _district;
  String? get pseudonymousId => _pseudonymousId;
  bool get emailVerified => _emailVerified;
  bool get phoneVerified => _phoneVerified;
  bool get termsAccepted => _termsAccepted;
  bool get officerVerified => _officerVerified;
  bool get consentWithdrawn => _consentWithdrawn;
  bool initialized = false;
  Timer? _timer;
  bool get authenticated => accessToken != null && role != null;
  String get home => role == 'farmer' ? '/farmer' : '/officer';

  Future<void> restore() async {
    try {
      final token = await _storage.read(key: 'access_token');
      _refreshToken = await _storage.read(key: 'refresh_token');
      if (token != null) {
        try {
          await _validate(token);
        } catch (_) {
          if (_refreshToken != null) {
            final ok = await refreshSession();
            if (!ok) await logout();
          } else {
            await logout();
          }
        }
      } else if (_refreshToken != null) {
        final ok = await refreshSession();
        if (!ok) await logout();
      }
    } catch (_) {
      await logout();
    } finally {
      initialized = true;
      notifyListeners();
    }
  }

  Future<void> login(String username, String password) async {
    final response = await _client.post<Map<String, dynamic>>(
      '/api/auth/login',
      data: {'username': username.trim(), 'password': password},
    );
    await _finishSignIn(response);
  }

  /// Farmers are signed in immediately; officers wait for admin approval.
  Future<bool> register({
    required String username,
    required String password,
    required String fullName,
    required String role,
    required String district,
    bool termsAccepted = true,
    bool privacyAccepted = true,
  }) async {
    final response = await _client.post<Map<String, dynamic>>(
      '/api/auth/register',
      data: {
        'username': username.trim(),
        'password': password,
        'full_name': fullName.trim(),
        'role': role,
        'district': district,
        'terms_accepted': termsAccepted,
        'privacy_accepted': privacyAccepted,
      },
    );
    if (response.data?['status'] == 'pending_admin_approval') return false;
    await _finishSignIn(response);
    return true;
  }

  Future<void> verifyOfficerRegistration({
    required String email,
    required String code,
  }) async {
    final res = await _client.post<Map<String, dynamic>>(
      '/api/auth/officer-registration/verify',
      data: {'email': email.trim(), 'code': code.trim()},
    );
    if (res.data?['status'] != 'verified') {
      throw const FormatException(
        'The officer verification code could not be confirmed.',
      );
    }
  }

  Future<bool> refreshSession() async {
    final existingRefresh = _refreshToken;
    if (existingRefresh == null || existingRefresh.isEmpty) return false;
    final current = _refreshInFlight;
    if (current != null) return current.future;

    final completer = Completer<bool>();
    _refreshInFlight = completer;
    try {
      final response = await _client.post<Map<String, dynamic>>(
        '/api/auth/refresh',
        data: {'refresh_token': existingRefresh},
      );
      await _finishSignIn(response);
      completer.complete(true);
      return true;
    } catch (_) {
      completer.complete(false);
      return false;
    } finally {
      _refreshInFlight = null;
    }
  }

  Future<void> forgotPassword(String email) async {
    final res = await _client.post<Map<String, dynamic>>(
      '/api/auth/forgot-password',
      data: {'email': email.trim()},
    );
    if (res.data?['status'] != 'RESET_REQUESTED') {
      throw const FormatException(
        'The password recovery request could not be confirmed.',
      );
    }
  }

  Future<String> verifyPasswordResetOtp({
    required String email,
    required String otp,
  }) async {
    final res = await _client.post<Map<String, dynamic>>(
      '/api/auth/verify-password-reset-otp',
      data: {'email': email.trim(), 'otp': otp.trim()},
    );
    final token = res.data?['reset_token'];
    if (res.data?['status'] != 'OTP_VERIFIED' ||
        token is! String ||
        token.isEmpty) {
      throw const FormatException('The reset code could not be verified.');
    }
    return token;
  }

  Future<void> resetPassword({
    required String token,
    required String newPassword,
    required String confirmPassword,
  }) async {
    final res = await _client.post<Map<String, dynamic>>(
      '/api/auth/reset-password',
      data: {
        'token': token.trim(),
        'new_password': newPassword,
        'confirm_password': confirmPassword,
      },
    );
    if (res.data?['status'] != 'PASSWORD_RESET') {
      throw const FormatException('The password reset could not be confirmed.');
    }
  }

  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    await _client.post<Map<String, dynamic>>(
      '/api/auth/change-password',
      data: {'current_password': currentPassword, 'new_password': newPassword},
      options: Options(
        headers: {
          if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
        },
      ),
    );
  }

  Future<Map<String, dynamic>> requestVerification({
    String channel = 'email',
  }) async {
    final res = await _client.post<Map<String, dynamic>>(
      '/api/auth/verify/request',
      data: {'username': _username, 'channel': channel},
      options: Options(
        headers: {
          if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
        },
      ),
    );
    return Map<String, dynamic>.from(res.data ?? const {});
  }

  Future<void> confirmVerification({
    required String code,
    String channel = 'email',
  }) async {
    final res = await _client.post<Map<String, dynamic>>(
      '/api/auth/verify/confirm',
      data: {'username': _username, 'code': code.trim(), 'channel': channel},
      options: Options(
        headers: {
          if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
        },
      ),
    );
    final data = res.data ?? const {};
    _emailVerified = data['email_verified'] == true || _emailVerified;
    _phoneVerified = data['phone_verified'] == true || _phoneVerified;
    notifyListeners();
  }

  Future<void> withdrawConsent() async {
    await _client.post<Map<String, dynamic>>(
      '/api/auth/consent/withdraw',
      options: Options(
        headers: {
          if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
        },
      ),
    );
    _consentWithdrawn = true;
    notifyListeners();
  }

  Future<void> deactivateAccount({required String password}) async {
    await _client.post<Map<String, dynamic>>(
      '/api/auth/account/deactivate',
      data: {'password': password, 'confirm': true, 'withdraw_consent': true},
      options: Options(
        headers: {
          if (_accessToken != null) 'Authorization': 'Bearer $_accessToken',
        },
      ),
    );
    await logout();
  }

  Future<void> _finishSignIn(Response<Map<String, dynamic>> response) async {
    final token = response.data?['access_token'];
    if (token is! String) throw const FormatException('Missing token');
    final nextRefresh = response.data?['refresh_token'];
    await _validate(token);
    if (nextRefresh is String && nextRefresh.isNotEmpty) {
      _refreshToken = nextRefresh;
    }
    try {
      await _storage.write(key: 'access_token', value: token);
      if (_refreshToken != null) {
        await _storage.write(key: 'refresh_token', value: _refreshToken);
      }
    } catch (_) {
      await logout();
      rethrow;
    }
    unawaited(NotificationService.instance.initForAuthenticatedUser());
    notifyListeners();
  }

  Future<void> _validate(String token) async {
    // The server verifies the signature and role; decoding only reads expiry.
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(token.split('.')[1]))),
    ) as Map<String, dynamic>;
    final exp = claims['exp'];
    if (exp is! num) throw const FormatException('Missing expiry');
    final remaining = DateTime.fromMillisecondsSinceEpoch((exp * 1000).toInt())
        .difference(DateTime.now());
    if (remaining <= Duration.zero) throw const FormatException('Expired');
    final response = await _client.get<Map<String, dynamic>>(
      '/api/auth/me',
      options: Options(
        headers: {
          'Authorization': ['Bearer', token].join(' '),
        },
      ),
    );
    final data = response.data!;
    final profile = data['user'] is Map ? data['user'] as Map : data;
    final verifiedRole = profile['role']?.toString().toLowerCase();
    if (!['farmer', 'officer', 'admin'].contains(verifiedRole)) {
      throw const FormatException('Unsupported role');
    }
    _accessToken = token;
    _role = verifiedRole;
    _username = profile['username']?.toString() ?? claims['sub']?.toString();
    final profileName =
        profile['full_name']?.toString() ?? profile['name']?.toString();
    _name = (profileName != null && profileName.isNotEmpty)
        ? profileName
        : (_username ?? 'Farmer');
    _district =
        profile['district']?.toString() ??
        claims['district']?.toString() ??
        'Anuradhapura';
    _pseudonymousId =
        profile['pseudonymous_id']?.toString() ??
        claims['pseudonymous_id']?.toString();
    _emailVerified = profile['email_verified'] == true;
    _phoneVerified = profile['phone_verified'] == true;
    _termsAccepted = profile['terms_accepted'] == true;
    _officerVerified =
        profile['officer_verified'] == true || verifiedRole == 'admin';
    _consentWithdrawn = profile['consent_withdrawn'] == true;

    if (verifiedRole == 'farmer') {
      FarmerRepository.instance.syncWithAuthUser(
        username: _username ?? '',
        fullName: _name,
        district: _district,
        pseudonymousId: _pseudonymousId,
      );
    }

    _timer?.cancel();
    final refreshLead = remaining - const Duration(seconds: 60);
    if (_refreshToken != null && refreshLead > Duration.zero) {
      _timer = Timer(refreshLead, () async {
        final ok = await refreshSession();
        if (!ok) {
          await logout();
        }
      });
    } else {
      _timer = Timer(remaining, () async {
        final ok = await refreshSession();
        if (!ok) {
          await logout();
        }
      });
    }
  }

  Future<void> logout() async {
    _timer?.cancel();
    final tok = _accessToken;
    final ref = _refreshToken;
    if (tok != null) {
      unawaited(NotificationService.instance.unregisterDeviceToken());
      try {
        await _client.post<Map<String, dynamic>>(
          '/api/auth/logout',
          data: {'refresh_token': ?ref},
          options: Options(headers: {'Authorization': 'Bearer $tok'}),
        );
      } catch (_) {}
    }
    _accessToken = null;
    _refreshToken = null;
    _role = null;
    _username = null;
    _name = null;
    _district = null;
    _pseudonymousId = null;
    _emailVerified = false;
    _phoneVerified = false;
    _termsAccepted = false;
    _officerVerified = false;
    _consentWithdrawn = false;
    FarmerRepository.instance.resetToGuest();
    notifyListeners();
    try {
      await _storage.delete(key: 'access_token');
      await _storage.delete(key: 'refresh_token');
    } catch (_) {}
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
