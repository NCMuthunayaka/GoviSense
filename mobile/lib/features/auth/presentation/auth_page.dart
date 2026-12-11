import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../data/auth_repository.dart';
import '../../../core/storage/offline_queue_store.dart';
import '../../../shared/widgets/brand_mark.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/localization/app_locale.dart';
import '../../../core/localization/localized_text.dart';

const _districts = [
  'Anuradhapura',
  'Polonnaruwa',
  'Kurunegala',
  'Matale',
  'Kandy',
  'Puttalam',
  'Ampara',
  'Hambantota',
  'Badulla',
  'Monaragala',
  'Vavuniya',
  'Colombo',
];

class AuthPage extends StatefulWidget {
  const AuthPage({super.key});
  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final _form = GlobalKey<FormState>();
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirmPassword = TextEditingController();
  final _fullName = TextEditingController();
  final _verificationCode = TextEditingController();
  bool _signUp = false;
  bool _awaitingOfficerCode = false;
  String _role = 'farmer';
  String _district = 'Anuradhapura';
  bool _loading = false;
  bool _obscure = true;
  bool _termsAccepted = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _restoreAuthDraft();
  }

  Future<void> _restoreAuthDraft() async {
    final draft = await OfflineQueueStore.instance.loadFormDraft('auth_login');
    if (draft != null && mounted) {
      setState(() {
        final savedUser = draft['username']?.toString();
        if (savedUser != null &&
            savedUser.isNotEmpty &&
            _username.text.isEmpty) {
          _username.text = savedUser;
        }
        final savedRole = draft['role']?.toString();
        if (savedRole == 'farmer' || savedRole == 'officer') {
          _role = savedRole!;
        }
      });
    }
  }

  void _saveAuthDraft() {
    OfflineQueueStore.instance.saveFormDraft('auth_login', {
      'username': _username.text.trim(),
      'role': _role,
      'district': _district,
    });
  }

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    _confirmPassword.dispose();
    _fullName.dispose();
    _verificationCode.dispose();
    super.dispose();
  }

  void _toggleMode() => setState(() {
    _signUp = !_signUp;
    _awaitingOfficerCode = false;
    _confirmPassword.clear();
    _verificationCode.clear();
    _error = null;
  });

  String _messageFor(Object e) {
    if (e is StateError) return e.message.toString();
    if (e is FormatException) return e.message;
    if (e is DioException) {
      if (e.response?.statusCode == 401) {
        return 'Username or password is incorrect. Check your details and try again.';
      }
      if (e.response?.statusCode == 403) {
        return 'This account is not permitted to sign in yet. Check its approval status.';
      }
      final data = e.response?.data;
      if (data is Map) {
        final detail = data['detail'];
        if (detail is String && detail.trim().isNotEmpty) {
          return detail;
        }
        if (detail is List && detail.isNotEmpty) {
          final messages = detail
              .whereType<Map>()
              .map((item) => item['msg']?.toString().trim() ?? '')
              .where((msg) => msg.isNotEmpty)
              .toList();
          if (messages.isNotEmpty) {
            return messages.join(' ');
          }
        }
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return 'The server took too long to respond. Please try again.';
      }
      if (e.response == null) {
        return 'Cannot reach the server. Check your connection and API address.';
      }
    }
    return _signUp
        ? 'Unable to create account. Please try again.'
        : 'Unable to sign in. Check your credentials and connection.';
  }

  Future<void> _showForgotPasswordDialog() async {
    final loginIdentifier = _username.text.trim();
    final recoveryEmail =
        RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(loginIdentifier)
        ? loginIdentifier
        : '';
    final userCtrl = TextEditingController(text: recoveryEmail);
    final otpCtrl = TextEditingController();
    final newPassCtrl = TextEditingController();
    final confirmPassCtrl = TextEditingController();
    String? statusMsg;
    String? dialogError;
    String? resetToken;
    bool busy = false;
    String step = 'email';

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Recover Password'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (step == 'email')
                  TextField(
                    controller: userCtrl,
                    enabled: !busy,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Registered email',
                    ),
                  ),
                if (step == 'otp') ...[
                  const Text(
                    'If an account exists for this email, a 6-digit code has been sent. It expires in 5 minutes.',
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: otpCtrl,
                    enabled: !busy,
                    keyboardType: TextInputType.number,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    maxLength: 6,
                    decoration: const InputDecoration(
                      labelText: '6-digit code',
                    ),
                  ),
                  TextButton(
                    onPressed: busy
                        ? null
                        : () async {
                            setDialogState(() {
                              busy = true;
                              dialogError = null;
                            });
                            try {
                              await AuthRepository.instance.forgotPassword(
                                userCtrl.text,
                              );
                              if (!ctx.mounted) return;
                              otpCtrl.clear();
                              setDialogState(() {
                                busy = false;
                                statusMsg = 'If an account exists for this email, a new code has been sent.';
                              });
                            } catch (e) {
                              if (!ctx.mounted) return;
                              setDialogState(() {
                                busy = false;
                                dialogError = _messageFor(e);
                              });
                            }
                          },
                    child: const Text('Resend code'),
                  ),
                ],
                if (step == 'password') ...[
                  TextField(
                    controller: newPassCtrl,
                    enabled: !busy,
                    obscureText: true,
                    autofillHints: const [AutofillHints.newPassword],
                    decoration: const InputDecoration(
                      labelText: 'New password (min 8 characters)',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: confirmPassCtrl,
                    enabled: !busy,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Confirm new password',
                    ),
                  ),
                ],
                if (statusMsg != null) ...[
                  const SizedBox(height: 8),
                  Text(statusMsg!, style: const TextStyle(fontSize: 12)),
                ],
                if (dialogError != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    dialogError!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() {
                        busy = true;
                        dialogError = null;
                      });
                      try {
                        if (step == 'email') {
                          final trimmedEmail = userCtrl.text.trim();
                          if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                              .hasMatch(trimmedEmail)) {
                            setDialogState(() {
                              busy = false;
                              dialogError =
                                  'Enter a valid registered email address.';
                            });
                            return;
                          }
                          await AuthRepository.instance.forgotPassword(
                            trimmedEmail,
                          );
                          if (!ctx.mounted) return;
                          setDialogState(() {
                            busy = false;
                            step = 'otp';
                            statusMsg = 'If an account exists for this email, a 6-digit code has been sent.';
                          });
                        } else if (step == 'otp') {
                          if (!RegExp(r'^\d{6}$')
                              .hasMatch(otpCtrl.text.trim())) {
                            setDialogState(() {
                              busy = false;
                              dialogError = 'Enter the 6-digit code.';
                            });
                            return;
                          }
                          resetToken = await AuthRepository.instance
                              .verifyPasswordResetOtp(
                                email: userCtrl.text,
                                otp: otpCtrl.text,
                              );
                          if (!ctx.mounted) return;
                          setDialogState(() {
                            busy = false;
                            step = 'password';
                            statusMsg = 'Email code verified.';
                          });
                        } else {
                          if (newPassCtrl.text.length < 8) {
                            setDialogState(() {
                              busy = false;
                              dialogError =
                                  'Password must be at least 8 characters.';
                            });
                            return;
                          }
                          if (newPassCtrl.text != confirmPassCtrl.text) {
                            setDialogState(() {
                              busy = false;
                              dialogError = 'Passwords do not match.';
                            });
                            return;
                          }
                          final token = resetToken;
                          if (token == null) {
                            throw const FormatException(
                              'Verify the email code before resetting the password.',
                            );
                          }
                          await AuthRepository.instance.resetPassword(
                            token: token,
                            newPassword: newPassCtrl.text,
                            confirmPassword: confirmPassCtrl.text,
                          );
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Password reset complete. You can now sign in.',
                                ),
                              ),
                            );
                          }
                        }
                      } catch (e) {
                        if (!ctx.mounted) return;
                        setDialogState(() {
                          busy = false;
                          dialogError = _messageFor(e);
                        });
                      }
                    },
              child: Text(
                busy
                    ? 'Please wait...'
                    : step == 'email'
                    ? 'Send code'
                    : step == 'otp'
                    ? 'Verify code'
                    : 'Reset password',
              ),
            ),
          ],
        ),
      ),
    );
    userCtrl.dispose();
    otpCtrl.dispose();
    newPassCtrl.dispose();
    confirmPassCtrl.dispose();
  }

  Future<void> _submit() async {
    if (_loading || !_form.currentState!.validate()) return;
    if (_signUp && !_awaitingOfficerCode && !_termsAccepted) {
      setState(() {
        _error = 'Accept the Terms of Use and Privacy Policy to continue.';
      });
      return;
    }
    _saveAuthDraft();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_awaitingOfficerCode) {
        await AuthRepository.instance.verifyOfficerRegistration(
          email: _username.text,
          code: _verificationCode.text,
        );
        if (_username.text.trim().isEmpty || _password.text.isEmpty) {
          await OfflineQueueStore.instance.clearFormDraft('auth_login');
          if (mounted) {
            setState(() {
              _awaitingOfficerCode = false;
              _signUp = false;
              _verificationCode.clear();
              _error = null;
            });
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Email verified. You can now sign in.'),
              ),
            );
          }
          return;
        }
        try {
          await AuthRepository.instance.login(_username.text, _password.text);
        } catch (loginError) {
          if (mounted) {
            setState(() {
              _awaitingOfficerCode = false;
              _signUp = false;
              _verificationCode.clear();
              _error = 'Email verified. ${_messageFor(loginError)}';
            });
          }
          return;
        }
      } else if (_signUp) {
        final signedIn = await AuthRepository.instance.register(
          username: _username.text,
          password: _password.text,
          fullName: _fullName.text,
          role: _role,
          district: _district,
          termsAccepted: _termsAccepted,
          privacyAccepted: _termsAccepted,
        );
        if (!signedIn) {
          setState(() {
            _awaitingOfficerCode = true;
            _verificationCode.clear();
            _error = 'Your registration is waiting for administrator approval. An email code will be sent after approval.';
          });
          return;
        }
      } else {
        await AuthRepository.instance.login(_username.text, _password.text);
        if (AuthRepository.instance.role != _role) {
          final verifiedRole = AuthRepository.instance.role;
          await AuthRepository.instance.logout();
          throw StateError(
            'This account belongs to the $verifiedRole workspace.',
          );
        }
      }
      await OfflineQueueStore.instance.clearFormDraft('auth_login');
      if (mounted) {
        context.go(AuthRepository.instance.home);
      }
    } catch (e) {
      if (mounted) {
        final message = _messageFor(e);
        setState(() => _error = message);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFEAF5EF), AppTheme.background],
          stops: [0, 0.42],
        ),
      ),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const BrandMark(),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: AppTheme.cardBorder),
                    ),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                      child: LanguagePicker(),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 34),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: AppTheme.primary,
                  borderRadius: BorderRadius.circular(26),
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.primary.withValues(alpha: 0.22),
                      blurRadius: 22,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.auto_awesome_rounded,
                        color: AppTheme.accent,
                        size: 22,
                      ),
                    ),
                    const SizedBox(height: 18),
                    const LocalizedText(
                      'Smarter decisions for every season.',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 24,
                        height: 1.15,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const LocalizedText(
                      'Live market intelligence, trusted forecasts and practical guidance for Sri Lankan agriculture.',
                      style: TextStyle(
                        color: Color(0xFFD8EDE0),
                        fontSize: 13,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 18),
                    const Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _TrustBadge(
                          icon: Icons.insights_rounded,
                          label: 'AI insights',
                        ),
                        _TrustBadge(
                          icon: Icons.storefront_rounded,
                          label: 'Live prices',
                        ),
                        _TrustBadge(
                          icon: Icons.verified_user_outlined,
                          label: 'Secure access',
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 22),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: AppTheme.cardBorder),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x0A14211B),
                      blurRadius: 18,
                      offset: Offset(0, 7),
                    ),
                  ],
                ),
                child: Form(
                  key: _form,
                  child: AutofillGroup(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        LocalizedText(
                          _signUp ? 'Create your account' : 'Welcome back',
                          style: Theme.of(context).textTheme.headlineSmall,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _signUp
                              ? 'Join GoviSense as a farmer or an officer.'
                              : 'Sign in with your GoviSense account.',
                        ),
                        const SizedBox(height: 20),
                        if (!_awaitingOfficerCode) ...[
                          SegmentedButton<String>(
                            segments: const [
                              ButtonSegment(
                                value: 'farmer',
                                icon: Icon(Icons.agriculture_outlined),
                                label: Text('Farmer'),
                              ),
                              ButtonSegment(
                                value: 'officer',
                                icon: Icon(Icons.badge_outlined),
                                label: Text('Officer'),
                              ),
                            ],
                            selected: {_role},
                            onSelectionChanged: _loading
                                ? null
                                : (s) => setState(() => _role = s.first),
                          ),
                          if (_signUp) ...[
                            const SizedBox(height: 14),
                            TextFormField(
                              controller: _fullName,
                              enabled: !_loading,
                              textCapitalization: TextCapitalization.words,
                              autofillHints: const [AutofillHints.name],
                              decoration: const InputDecoration(
                                labelText: 'Full name',
                                prefixIcon: Icon(Icons.badge_outlined),
                              ),
                              validator: (v) => v == null || v.trim().length < 2
                                  ? 'Enter your name'
                                  : null,
                            ),
                            const SizedBox(height: 14),
                            DropdownButtonFormField<String>(
                              initialValue: _district,
                              decoration: const InputDecoration(
                                labelText: 'District',
                                prefixIcon: Icon(Icons.location_on_outlined),
                              ),
                              items: [
                                for (final d in _districts)
                                  DropdownMenuItem(value: d, child: Text(d)),
                              ],
                              onChanged: _loading
                                  ? null
                                  : (v) => setState(
                                      () => _district = v ?? _district,
                                    ),
                            ),
                          ],
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _username,
                            enabled: !_loading,
                            autocorrect: false,
                            autofillHints: const [AutofillHints.username],
                            decoration: InputDecoration(
                              labelText: context.tr('Username / email'),
                              prefixIcon: const Icon(Icons.person_outline),
                            ),
                            validator: (v) {
                              final value = v?.trim() ?? '';
                              if (value.isEmpty) return 'Enter your username';
                              if (_signUp && value.length < 3) {
                                return 'At least 3 characters';
                              }
                              if (_signUp &&
                                  _role == 'officer' &&
                                  !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                                      .hasMatch(value)) {
                                return 'Officers must use an email address';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _password,
                            enabled: !_loading,
                            obscureText: _obscure,
                            autofillHints: [
                              _signUp
                                  ? AutofillHints.newPassword
                                  : AutofillHints.password,
                            ],
                            onFieldSubmitted: (_) => _submit(),
                            decoration: InputDecoration(
                              labelText: context.tr('Password'),
                              prefixIcon: const Icon(Icons.lock_outline),
                              suffixIcon: IconButton(
                                tooltip: context.tr(
                                  _obscure ? 'Show password' : 'Hide password',
                                ),
                                onPressed: () =>
                                    setState(() => _obscure = !_obscure),
                                icon: Icon(
                                  _obscure
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                            ),
                            validator: (v) {
                              if (v == null || v.isEmpty) {
                                return 'Enter your password';
                              }
                              if (_signUp && v.length < 8) {
                                return 'At least 8 characters';
                              }
                              return null;
                            },
                          ),
                          if (_signUp) ...[
                            const SizedBox(height: 14),
                            TextFormField(
                              controller: _confirmPassword,
                              enabled: !_loading,
                              obscureText: _obscure,
                              autofillHints: const [AutofillHints.newPassword],
                              decoration: InputDecoration(
                                labelText: context.tr('Confirm password'),
                                prefixIcon: const Icon(Icons.lock_outline),
                              ),
                              validator: (v) {
                                if (v == null || v.isEmpty) {
                                  return context.tr('Confirm your password');
                                }
                                if (v != _password.text) {
                                  return context.tr('Passwords do not match');
                                }
                                return null;
                              },
                            ),
                            const SizedBox(height: 12),
                            Material(
                              color: Colors.transparent,
                              child: CheckboxListTile(
                                value: _termsAccepted,
                                onChanged: _loading
                                    ? null
                                    : (v) => setState(
                                        () => _termsAccepted = v ?? false,
                                      ),
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: const Text(
                                  'I accept the GoviSense Terms of Use & Pseudonymous Privacy Policy',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                          ],
                          if (!_signUp)
                            Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: _loading
                                    ? null
                                    : _showForgotPasswordDialog,
                                child: const Text('Forgot password?'),
                              ),
                            ),
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            onPressed: _loading ? null : _submit,
                            icon: Icon(
                              _signUp
                                  ? Icons.person_add_alt_1_rounded
                                  : Icons.login_rounded,
                            ),
                            label: LocalizedText(
                              _loading
                                  ? (_signUp
                                        ? 'Creating account...'
                                        : 'Signing in...')
                                  : (_signUp ? 'Create account' : 'Sign in'),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Center(
                            child: TextButton(
                              onPressed: _loading ? null : _toggleMode,
                              child: Text(
                                _signUp
                                    ? 'Already have an account? Sign in'
                                    : "New to GoviSense? Sign up",
                              ),
                            ),
                          ),
                        ] else ...[
                          const SizedBox(height: 14),
                          const Text(
                            'Your officer account must be approved before the one-time code is sent to the email used as your username.',
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _username,
                            enabled: !_loading,
                            autocorrect: false,
                            keyboardType: TextInputType.emailAddress,
                            decoration: const InputDecoration(
                              labelText: 'Officer email',
                              prefixIcon: Icon(Icons.email_outlined),
                            ),
                            validator: (v) {
                              final value = v?.trim() ?? '';
                              if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                                  .hasMatch(value)) {
                                return 'Enter your registered officer email';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _verificationCode,
                            enabled: !_loading,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(6),
                            ],
                            maxLength: 6,
                            decoration: const InputDecoration(
                              labelText: 'Email verification code',
                              prefixIcon: Icon(Icons.verified_user_outlined),
                            ),
                            validator: (v) =>
                                v == null ||
                                    !RegExp(r'^\d{6}$').hasMatch(v.trim())
                                ? 'Enter the 6-digit code from your email'
                                : null,
                          ),
                          const SizedBox(height: 14),
                          ElevatedButton.icon(
                            onPressed: _loading ? null : _submit,
                            icon: const Icon(Icons.verified_outlined),
                            label: Text(
                              _loading ? 'Verifying...' : 'Verify and sign in',
                            ),
                          ),
                          Center(
                            child: TextButton(
                              onPressed: _loading
                                  ? null
                                  : () => setState(() {
                                      _awaitingOfficerCode = false;
                                      _signUp = false;
                                      _password.clear();
                                      _verificationCode.clear();
                                      _error = 'Registration is pending approval. Sign in after your email code is verified.';
                                    }),
                              child: const Text('Return to sign in'),
                            ),
                          ),
                        ],
                        if (!_signUp && !_awaitingOfficerCode)
                          Center(
                            child: TextButton(
                              onPressed: _loading
                                  ? null
                                  : () {
                                      setState(() {
                                        _role = 'officer';
                                        _awaitingOfficerCode = true;
                                        _verificationCode.clear();
                                        _error = null;
                                      });
                                    },
                              child: const Text(
                                'Have an approved officer account? Verify your email code',
                              ),
                            ),
                          ),
                        if (_error != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: LocalizedText(
                              _error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _TrustBadge extends StatelessWidget {
  const _TrustBadge({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: AppTheme.accent),
          const SizedBox(width: 5),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}
