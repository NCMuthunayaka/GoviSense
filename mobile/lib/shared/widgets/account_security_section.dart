import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/config/app_config.dart';
import '../../core/config/app_status_service.dart';
import '../../core/monitoring/monitoring_service.dart';
import '../../core/notifications/notification_service.dart';
import '../../core/security/device_security.dart';
import '../../core/storage/offline_queue_store.dart';
import '../../core/theme/app_theme.dart';
import '../../features/auth/data/auth_repository.dart';

class AccountSecuritySection extends StatefulWidget {
  const AccountSecuritySection({super.key});

  @override
  State<AccountSecuritySection> createState() => _AccountSecuritySectionState();
}

class _AccountSecuritySectionState extends State<AccountSecuritySection> {
  DeviceIntegrityReport? _integrity;
  bool _secureScreen = DeviceSecurity.secureScreenActive;

  @override
  void initState() {
    super.initState();
    AuthRepository.instance.addListener(_refresh);
    NotificationService.instance.addListener(_refresh);
    _loadIntegrity();
  }

  @override
  void dispose() {
    AuthRepository.instance.removeListener(_refresh);
    NotificationService.instance.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _loadIntegrity() async {
    final report = await DeviceSecurity.checkIntegrity();
    if (mounted) {
      setState(() {
        _integrity = report;
        _secureScreen = report.secureScreenActive;
      });
    }
  }

  Future<void> _showChangePasswordDialog() async {
    final currentCtrl = TextEditingController();
    final nextCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    final form = GlobalKey<FormState>();
    String? error;
    bool saving = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Change Password'),
          content: Form(
            key: form,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    controller: currentCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Current password',
                    ),
                    validator: (v) =>
                        v == null || v.isEmpty ? 'Enter current password' : null,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: nextCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'New password (min 8 chars)',
                    ),
                    validator: (v) =>
                        v == null || v.length < 8 ? 'At least 8 characters' : null,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: confirmCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Confirm new password',
                    ),
                    validator: (v) =>
                        v != nextCtrl.text ? 'Passwords do not match' : null,
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      error!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: saving
                  ? null
                  : () async {
                      if (!form.currentState!.validate()) return;
                      setDialogState(() {
                        saving = true;
                        error = null;
                      });
                      try {
                        await AuthRepository.instance.changePassword(
                          currentPassword: currentCtrl.text,
                          newPassword: nextCtrl.text,
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Password changed successfully.'),
                            ),
                          );
                        }
                      } catch (e) {
                        setDialogState(() {
                          saving = false;
                          error = e.toString();
                        });
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Update'),
            ),
          ],
        ),
      ),
    );
    currentCtrl.dispose();
    nextCtrl.dispose();
    confirmCtrl.dispose();
  }

  Future<void> _showVerificationDialog() async {
    final codeCtrl = TextEditingController();
    String channel = 'email';
    String? info;
    String? error;
    bool busy = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Verify Account Contact'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'email', label: Text('Email')),
                    ButtonSegment(value: 'phone', label: Text('Phone')),
                  ],
                  selected: {channel},
                  onSelectionChanged: busy
                      ? null
                      : (s) => setDialogState(() => channel = s.first),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: busy
                      ? null
                      : () async {
                          setDialogState(() {
                            busy = true;
                            error = null;
                          });
                          try {
                            final res = await AuthRepository.instance
                                .requestVerification(channel: channel);
                            final devCode = res['verification_code']?.toString();
                            setDialogState(() {
                              busy = false;
                              info = devCode != null
                                  ? 'Verification code sent (dev code: $devCode)'
                                  : 'Verification code sent. Valid for 15 minutes.';
                            });
                          } catch (e) {
                            setDialogState(() {
                              busy = false;
                              error = e.toString();
                            });
                          }
                        },
                  icon: const Icon(Icons.mark_email_read_outlined, size: 16),
                  label: const Text('Send Verification Code'),
                ),
                if (info != null) ...[
                  const SizedBox(height: 8),
                  Text(info!, style: const TextStyle(fontSize: 12)),
                ],
                const SizedBox(height: 10),
                TextField(
                  controller: codeCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '6-digit verification code',
                  ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      if (codeCtrl.text.trim().length < 4) return;
                      setDialogState(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await AuthRepository.instance.confirmVerification(
                          code: codeCtrl.text,
                          channel: channel,
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                      } catch (e) {
                        setDialogState(() {
                          busy = false;
                          error = e.toString();
                        });
                      }
                    },
              child: const Text('Verify'),
            ),
          ],
        ),
      ),
    );
    codeCtrl.dispose();
  }

  Future<void> _showDeactivateDialog() async {
    final passCtrl = TextEditingController();
    String? error;
    bool busy = false;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Deactivate Account'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Deactivating your account disables sign-in, withdraws telemetry consent, and revokes active tokens.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: passCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Confirm with your password',
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB91C1C)),
              onPressed: busy
                  ? null
                  : () async {
                      setDialogState(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await AuthRepository.instance.deactivateAccount(
                          password: passCtrl.text,
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                      } catch (e) {
                        setDialogState(() {
                          busy = false;
                          error = e.toString();
                        });
                      }
                    },
              child: Text(busy ? 'Processing...' : 'Deactivate'),
            ),
          ],
        ),
      ),
    );
    passCtrl.dispose();
  }

  void _showSupportDialog() {
    final st = AppStatusService.instance.status;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Customer Support & Helpdesk'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Email: ${st.supportEmail}'),
            const SizedBox(height: 6),
            Text('Phone: ${st.supportPhone}'),
            const SizedBox(height: 6),
            Text('Hours: ${st.supportHours}'),
            const SizedBox(height: 10),
            const Text(
              'Contact your local Agrarian Services Centre or the DOA Helpdesk for field advisory support.',
              style: TextStyle(fontSize: 12, color: AppTheme.neutral600),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: st.supportEmail));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Support email copied.')),
              );
            },
            child: const Text('Copy Email'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _showSurveyDialog() async {
    int rating = 5;
    String category = 'usability';
    final commentCtrl = TextEditingController();
    bool sending = false;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('Pilot Feedback & Survey'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Rate your experience (1-5):'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 4,
                  children: [1, 2, 3, 4, 5]
                      .map(
                        (v) => ChoiceChip(
                          label: Text('$v'),
                          selected: rating == v,
                          onSelected: sending ? null : (_) => setDialog(() => rating = v),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: category,
                  decoration: const InputDecoration(labelText: 'Topic'),
                  items: const [
                    DropdownMenuItem(value: 'usability', child: Text('App Usability')),
                    DropdownMenuItem(value: 'forecasts', child: Text('Crop & Price Forecasts')),
                    DropdownMenuItem(value: 'alerts', child: Text('Alerts & Receipts')),
                    DropdownMenuItem(value: 'bug', child: Text('Report a Bug')),
                  ],
                  onChanged: sending ? null : (v) => setDialog(() => category = v ?? 'usability'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: commentCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Comments (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: sending ? null : () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: sending
                  ? null
                  : () async {
                      setDialog(() => sending = true);
                      final ok = await AppStatusService.instance.submitSurvey(
                        rating: rating,
                        category: category,
                        comment: commentCtrl.text,
                        username: AuthRepository.instance.username,
                        role: AuthRepository.instance.role,
                      );
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              ok
                                  ? 'Thank you! Feedback submitted.'
                                  : 'Unable to submit feedback right now.',
                            ),
                          ),
                        );
                      }
                    },
              child: Text(sending ? 'Sending...' : 'Submit'),
            ),
          ],
        ),
      ),
    );
    commentCtrl.dispose();
  }

  Future<void> _showDiagnosticsDialog() async {
    final auth = AuthRepository.instance;
    final pendingReports = await OfflineQueueStore.instance.loadPlantingReports();
    final pendingHarvests = await OfflineQueueStore.instance.loadHarvestReports();
    if (!mounted) return;
    final summary =
        'Version: ${AppLifecycleStatus.currentAppVersion}+${AppLifecycleStatus.currentBuildNumber}\n'
        'Environment: ${AppConfig.isLocalEnv ? "local" : "deployed"}\n'
        'API Base: ${AppConfig.apiBaseUrl}\n'
        'Role: ${auth.role ?? "guest"}\n'
        'Username: ${auth.username ?? "none"}\n'
        'Queued Plantings: ${pendingReports.where((r) => !r.hasVerifiedReceipt).length}\n'
        'Queued Harvests: ${pendingHarvests.where((h) => !h.isVerified).length}\n'
        'Root/Emulator Check: ${_integrity?.isRooted == true ? "Notice flagged" : "Passed"}';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('App Version & Diagnostics'),
        content: SelectableText(
          summary,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: summary));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Diagnostics copied.')),
              );
            },
            child: const Text('Copy'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _showPrivacyAndTerms() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Privacy Notice & Terms of Use'),
        content: const SingleChildScrollView(
          child: Text(
            'GoviSense Privacy & Agrarian Data Charter:\n\n'
            '1. Farmer crop declarations use pseudonymous identifiers and aggregate district acreage strictly for national supply balance modeling.\n'
            '2. Personal PII (NIC, full residential address, or direct phone contacts) are never placed inside QR cultivation receipts.\n'
            '3. Agronomic and price forecasts are statistical decision-support outputs with published error bounds; farmers retain full planting autonomy.\n'
            '4. You may withdraw consent, disable analytics telemetry, or deactivate your account at any time from your Profile.',
            style: TextStyle(fontSize: 12, height: 1.45),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = AuthRepository.instance;
    final notif = NotificationService.instance;
    final prefs = notif.preferences;

    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: const BorderSide(color: AppTheme.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'SECURITY, NOTIFICATIONS & PRIVACY',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: AppTheme.ink,
            ),
          ),
          const SizedBox(height: 10),
          if (_integrity?.isRooted == true)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF3C7),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: Color(0xFFB45309), size: 18),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Device integrity notice: rooted or test-key environment detected. Use caution with receipts and credentials.',
                      style: TextStyle(fontSize: 11, color: Color(0xFF92400E)),
                    ),
                  ),
                ],
              ),
            ),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              Chip(
                avatar: Icon(
                  auth.emailVerified ? Icons.verified_user : Icons.pending_outlined,
                  size: 15,
                  color: auth.emailVerified ? AppTheme.balanced : AppTheme.neutral600,
                ),
                label: Text(
                  auth.emailVerified ? 'Contact Verified' : 'Contact Unverified',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
              Chip(
                label: Text(
                  auth.termsAccepted ? 'Terms Accepted' : 'Consent Recorded',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _showChangePasswordDialog,
                icon: const Icon(Icons.lock_reset_rounded, size: 16),
                label: const Text('Change Password'),
              ),
              OutlinedButton.icon(
                onPressed: _showVerificationDialog,
                icon: const Icon(Icons.verified_outlined, size: 16),
                label: const Text('Verify Contact'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _showPrivacyAndTerms,
                icon: const Icon(Icons.policy_outlined, size: 16),
                label: const Text('Privacy & Terms'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _showSupportDialog,
                icon: const Icon(Icons.support_agent_rounded, size: 16),
                label: const Text('Support'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _showSurveyDialog,
                icon: const Icon(Icons.rate_review_outlined, size: 16),
                label: const Text('App Feedback'),
              ),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)),
                onPressed: _showDiagnosticsDialog,
                icon: const Icon(Icons.info_outline_rounded, size: 16),
                label: const Text('Diagnostics'),
              ),
            ],
          ),
          const Divider(height: 22),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Push & Alert Notifications', style: TextStyle(fontSize: 13)),
            subtitle: const Text('Receive market gluts, weather & officer advisories', style: TextStyle(fontSize: 11)),
            value: prefs.alertsEnabled,
            onChanged: (val) => notif.updatePreferences(prefs.copyWith(alertsEnabled: val)),
          ),
          if (prefs.alertsEnabled) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Market & Supply Alerts', style: TextStyle(fontSize: 12)),
              value: prefs.marketAlerts,
              onChanged: (val) => notif.updatePreferences(prefs.copyWith(marketAlerts: val)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: const Text('Weather Advisories', style: TextStyle(fontSize: 12)),
              value: prefs.weatherAlerts,
              onChanged: (val) => notif.updatePreferences(prefs.copyWith(weatherAlerts: val)),
            ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Screen Capture Protection (Receipts)', style: TextStyle(fontSize: 12)),
            subtitle: const Text('Prevents screenshots on Android for sensitive credentials', style: TextStyle(fontSize: 11)),
            value: _secureScreen,
            onChanged: (val) async {
              await DeviceSecurity.setSecureScreen(val);
              if (mounted) setState(() => _secureScreen = val);
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('App Diagnostics & Crash Reporting', style: TextStyle(fontSize: 12)),
            subtitle: const Text('Share anonymous sync errors and API latency', style: TextStyle(fontSize: 11)),
            value: MonitoringService.instance.consentEnabled,
            onChanged: (val) async {
              await MonitoringService.instance.setConsent(val);
              if (mounted) setState(() {});
            },
          ),
          const Divider(height: 18),
          Text(
            'App v1.0.0+1 · API: ${AppConfig.apiBaseUrl}',
            style: const TextStyle(fontSize: 11, color: AppTheme.neutral600),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!auth.consentWithdrawn)
                TextButton.icon(
                  onPressed: () async {
                    try {
                      await auth.withdrawConsent();
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Data-sharing consent withdrawn.')),
                        );
                      }
                    } catch (_) {}
                  },
                  icon: const Icon(Icons.privacy_tip_outlined, size: 16),
                  label: const Text('Withdraw Consent'),
                ),
              TextButton.icon(
                style: TextButton.styleFrom(foregroundColor: const Color(0xFFB91C1C)),
                onPressed: _showDeactivateDialog,
                icon: const Icon(Icons.person_off_outlined, size: 16),
                label: const Text('Deactivate Account'),
              ),
            ],
          ),
        ],
        ),
      ),
    );
  }
}
