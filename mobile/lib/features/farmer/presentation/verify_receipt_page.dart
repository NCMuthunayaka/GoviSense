import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../services/farmer_api_service.dart';

/// Parses and verifies QR receipt URLs or report ID + SHA-256 hash against the server
/// without exposing farmer personal identifiers.
class VerifyReceiptPage extends StatefulWidget {
  const VerifyReceiptPage({
    super.key,
    this.initialQrUrl,
    this.initialReportId,
    this.initialHash,
    this.apiService,
  });

  final String? initialQrUrl;
  final String? initialReportId;
  final String? initialHash;
  final FarmerApiService? apiService;

  @override
  State<VerifyReceiptPage> createState() => _VerifyReceiptPageState();
}

class _VerifyReceiptPageState extends State<VerifyReceiptPage> {
  final _urlCtrl = TextEditingController();
  final _reportIdCtrl = TextEditingController();
  final _hashCtrl = TextEditingController();
  late final FarmerApiService _api = widget.apiService ?? FarmerApiService();

  bool _checking = false;
  ({bool verified, String reportId, String message})? _result;

  @override
  void initState() {
    super.initState();
    if (widget.initialQrUrl != null && widget.initialQrUrl!.isNotEmpty) {
      _urlCtrl.text = widget.initialQrUrl!;
      _parseQrUrl(widget.initialQrUrl!, triggerCheck: true);
    } else if (widget.initialReportId != null &&
        widget.initialReportId!.isNotEmpty) {
      _reportIdCtrl.text = widget.initialReportId!;
      _hashCtrl.text = widget.initialHash ?? '';
      if (_hashCtrl.text.length == 64) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _verify());
      }
    }
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _reportIdCtrl.dispose();
    _hashCtrl.dispose();
    super.dispose();
  }

  void _parseQrUrl(String raw, {bool triggerCheck = false}) {
    final parsed = FarmerApiService.parseReceiptQrUrl(raw);
    if (parsed != null) {
      _reportIdCtrl.text = parsed.reportId;
      _hashCtrl.text = parsed.receiptHash;
      if (triggerCheck) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _verify());
      }
    }
  }

  Future<void> _verify() async {
    if (_urlCtrl.text.trim().isNotEmpty &&
        (_reportIdCtrl.text.trim().isEmpty || _hashCtrl.text.trim().isEmpty)) {
      _parseQrUrl(_urlCtrl.text.trim());
    }
    final reportId = _reportIdCtrl.text.trim();
    final hash = _hashCtrl.text.trim().toLowerCase();
    if (reportId.isEmpty || !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) {
      setState(() {
        _result = (
          verified: false,
          reportId: reportId,
          message: 'Enter a valid Report ID and 64-character SHA-256 hash or server QR URL.',
        );
      });
      return;
    }

    setState(() {
      _checking = true;
      _result = null;
    });

    final verified = await _api.verifyReceipt(reportId, hash);
    if (!mounted) return;
    setState(() {
      _checking = false;
      if (verified == null) {
        _result = (
          verified: false,
          reportId: reportId,
          message: 'Receipt not found or server unreachable. Internet connection is required to verify.',
        );
      } else if (verified) {
        _result = (
          verified: true,
          reportId: reportId,
          message: 'Receipt signature verified against Agrarian Ledger. Farmer identity remains protected.',
        );
      } else {
        _result = (
          verified: false,
          reportId: reportId,
          message: 'Checksum mismatch: receipt contents do not match ledger record.',
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Verify Cultivation Receipt')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Paste a scanned server receipt URL or enter the Report ID and SHA-256 checksum to verify authenticity without exposing personal farmer information.',
            style: TextStyle(fontSize: 12.5, color: AppTheme.neutral600),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _urlCtrl,
            decoration: const InputDecoration(
              labelText: 'Scanned QR URL (optional)',
              hintText: 'https://api.govisense.lk/api/feedback/planting-reports/.../receipt?receipt_hash=...',
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => _parseQrUrl(v),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _reportIdCtrl,
            decoration: const InputDecoration(
              labelText: 'Report ID',
              hintText: 'REP-XXXXXXXX',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _hashCtrl,
            decoration: const InputDecoration(
              labelText: 'SHA-256 Checksum (64 hex chars)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: _checking ? null : _verify,
              icon: _checking
                  ? const SizedBox(
                      height: 16,
                      width: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.qr_code_scanner_rounded),
              label: Text(_checking ? 'Verifying...' : 'Verify Against Server'),
            ),
          ),
          if (_result != null) ...[
            const SizedBox(height: 18),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: _result!.verified
                    ? const Color(0xFFECFDF5)
                    : const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: _result!.verified
                      ? const Color(0xFF10B981)
                      : const Color(0xFFEF4444),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _result!.verified ? Icons.verified_rounded : Icons.error_outline_rounded,
                    color: _result!.verified
                        ? const Color(0xFF047857)
                        : const Color(0xFFB91C1C),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _result!.verified ? 'VERIFIED RECEIPT' : 'UNVERIFIED / INVALID',
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            color: _result!.verified
                                ? const Color(0xFF047857)
                                : const Color(0xFFB91C1C),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _result!.message,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

