import 'package:flutter/material.dart';

import '../../core/config/app_status_service.dart';

class GlobalStatusBanner extends StatefulWidget {
  const GlobalStatusBanner({
    super.key,
    this.isOffline = false,
    this.pendingCount = 0,
    this.onRetrySync,
    this.autoRefresh = true,
  });

  final bool isOffline;
  final int pendingCount;
  final VoidCallback? onRetrySync;
  final bool autoRefresh;

  @override
  State<GlobalStatusBanner> createState() => _GlobalStatusBannerState();
}

class _GlobalStatusBannerState extends State<GlobalStatusBanner> {
  @override
  void initState() {
    super.initState();
    AppStatusService.instance.addListener(_onUpdate);
    if (widget.autoRefresh) {
      AppStatusService.instance.refresh();
    }
  }

  @override
  void dispose() {
    AppStatusService.instance.removeListener(_onUpdate);
    super.dispose();
  }

  void _onUpdate() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final st = AppStatusService.instance.status;
    final items = <Widget>[];

    if (st.needsUpdate) {
      items.add(
        _BannerStrip(
          color: const Color(0xFFFEE2E2),
          textColor: const Color(0xFF991B1B),
          icon: Icons.system_update_rounded,
          message:
              'Update required (min v${st.minSupportedVersion}, latest v${st.latestVersion}).',
        ),
      );
    }
    if (st.maintenanceMode ||
        (st.maintenanceBanner != null && st.maintenanceBanner!.isNotEmpty)) {
      items.add(
        _BannerStrip(
          color: const Color(0xFFFEF3C7),
          textColor: const Color(0xFF92400E),
          icon: Icons.engineering_rounded,
          message:
              st.maintenanceBanner ??
              'Scheduled backend maintenance is in progress.',
        ),
      );
    }
    if (st.incidentBanner != null && st.incidentBanner!.isNotEmpty) {
      items.add(
        _BannerStrip(
          color: const Color(0xFFE0F2FE),
          textColor: const Color(0xFF075985),
          icon: Icons.campaign_rounded,
          message: st.incidentBanner!,
        ),
      );
    }
    if (widget.isOffline || widget.pendingCount > 0) {
      items.add(
        _BannerStrip(
          color: widget.isOffline
              ? const Color(0xFFFEF3C7)
              : const Color(0xFFECFDF5),
          textColor: widget.isOffline
              ? const Color(0xFF92400E)
              : const Color(0xFF065F46),
          icon: widget.isOffline ? Icons.cloud_off_rounded : Icons.sync_rounded,
          message: widget.isOffline
              ? 'Offline mode · ${widget.pendingCount} queued item(s) saved locally'
              : '${widget.pendingCount} queued item(s) ready to sync',
          action: widget.pendingCount > 0 && widget.onRetrySync != null
              ? TextButton(
                  onPressed: widget.onRetrySync,
                  child: const Text('Sync Now'),
                )
              : null,
        ),
      );
    }

    if (items.isEmpty) return const SizedBox.shrink();
    return Column(mainAxisSize: MainAxisSize.min, children: items);
  }
}

class _BannerStrip extends StatelessWidget {
  const _BannerStrip({
    required this.color,
    required this.textColor,
    required this.icon,
    required this.message,
    this.action,
  });

  final Color color;
  final Color textColor;
  final IconData icon;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: message,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        color: color,
        child: Row(
          children: [
            Icon(icon, size: 16, color: textColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

