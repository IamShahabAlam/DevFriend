import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../domain/platform/capability.dart';
import '../../../domain/platform/contracts/location_engine.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../domain/location_lab/geo.dart';
import '../../../domain/location_lab/route_math.dart';
import '../../../data/services/location_lab/location_session.dart';

String mockStateLabel(MockState s) => switch (s) {
      MockState.idle => 'Idle',
      MockState.starting => 'Starting',
      MockState.staticRunning => 'Running · static',
      MockState.moving => 'Running · moving',
      MockState.dwelling => 'Running · stopped at waypoint',
      MockState.paused => 'Paused · holding position',
      MockState.feedPaused => 'Mock feed paused',
      MockState.arrived => 'Arrived - holding location',
      MockState.stopping => 'Stopping',
      MockState.interrupted => 'Interrupted',
      MockState.error => 'Error',
    };

DfTone mockStateTone(MockState s) => switch (s) {
      MockState.idle => DfTone.neutral,
      MockState.interrupted || MockState.error => DfTone.error,
      MockState.paused || MockState.feedPaused || MockState.starting || MockState.stopping => DfTone.warning,
      MockState.arrived => DfTone.success,
      _ => DfTone.info,
    };

/// Capability / interruption banner driven only by the engine (never by persisted state).
class MockCapabilityBanner extends StatelessWidget {
  const MockCapabilityBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final svc = LocationSessionService.to;
    return Obx(() {
      final e = svc.event.value;
      if (svc.isInterrupted) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: DfBanner(
            mockErrorText(e.error),
            title: 'Mock location: Interrupted',
            tone: DfTone.error,
            action: 'Clean up & dismiss',
            onAction: () => svc.stop(),
          ),
        );
      }
      final cap = svc.capability.value;
      if (cap == null || cap.status == CapabilityStatus.available || cap.status == CapabilityStatus.running) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: DfCapabilityBanner(
          cap.status == CapabilityStatus.setupRequired ? Capability(cap.status, reason: cap.reason, action: 'Open setup guide') : cap,
          feature: 'Mock location',
          onAction: cap.status == CapabilityStatus.setupRequired ? () => Get.toNamed(PageNames.locSetup) : null,
        ),
      );
    });
  }
}

/// Live state of the confirmed native session (LOC-S01 state card / LOC-S04 progress).
class LiveSessionCard extends StatelessWidget {
  const LiveSessionCard({super.key, this.configuredIntervalSec, this.showRoute = true});
  final int? configuredIntervalSec;
  final bool showRoute;

  @override
  Widget build(BuildContext context) {
    final svc = LocationSessionService.to;
    return Obx(() {
      final e = svc.event.value;
      final plan = svc.activePlan;
      final isRoute = e.totalM != null;
      final pct = isRoute && (e.totalM ?? 0) > 0 ? ((e.traveledM ?? 0) / e.totalM!).clamp(0.0, 1.0) : null;
      // With the plan (route started in this process) the ETA includes remaining stops; after a process
      // restart only the native distance is known, so the fallback is distance / speed without stops.
      final speed = e.speedKmh ?? 0;
      final Duration? eta = !isRoute || speed <= 0 || e.state == MockState.arrived
          ? null
          : plan != null
              ? plan.remaining(e.traveledM ?? 0, speed, nextVertex: e.waypointIndex)
              : Duration(milliseconds: (((e.totalM ?? 0) - (e.traveledM ?? 0)).clamp(0.0, double.infinity) / (speed / 3.6) * 1000).round());
      final interval = configuredIntervalSec ?? svc.activeRoute.value?.intervalSec;
      return DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(isRoute ? 'Route playback' : 'Mock location', style: context.tt.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                LocStatusChip(mockStateLabel(e.state), tone: mockStateTone(e.state)),
              ],
            ),
            if (e.state == MockState.feedPaused) ...[
              const SizedBox(height: 8),
              const DfBanner('DevFriend paused its own mock updates. Real GNSS and other location providers are not disabled.', tone: DfTone.warning),
            ],
            if (e.position != null) ...[
              const SizedBox(height: 10),
              Text('Last published mock fix', style: context.tt.bodySmall),
              SelectableText(CoordinateParser.format(GeoPoint(e.position!.lat, e.position!.lon)), style: AppTheme.mono(context)),
              Text(
                [
                  '±${e.position!.accuracyM.toStringAsFixed(0)} m',
                  if (e.position!.bearingDeg != null) 'bearing ${e.position!.bearingDeg!.toStringAsFixed(0)}°',
                  if (e.position!.speedMps != null) '${(e.position!.speedMps! * 3.6).toStringAsFixed(1)} km/h reported',
                  if (e.position!.altitudeM != null) 'alt ${e.position!.altitudeM!.toStringAsFixed(1)} m',
                ].join(' · '),
                style: context.tt.bodySmall,
              ),
            ],
            if (isRoute && showRoute && pct != null) ...[
              const SizedBox(height: 12),
              Semantics(
                label: 'Route progress ${(pct * 100).toStringAsFixed(0)} percent',
                child: ClipRRect(borderRadius: BorderRadius.circular(DfTokens.rSmall), child: LinearProgressIndicator(value: pct, minHeight: 8)),
              ),
              const SizedBox(height: 4),
              Text('${(pct * 100).toStringAsFixed(1)}% · ${formatDistance(e.traveledM ?? 0)} of ${formatDistance(e.totalM ?? 0)}', style: context.tt.bodySmall),
            ],
            const SizedBox(height: 12),
            LayoutBuilder(builder: (context, c) {
              final w = c.maxWidth >= 360 ? (c.maxWidth - 8) / 2 : c.maxWidth;
              Widget tile(String label, String value, [String? unit, String? caption]) =>
                  SizedBox(width: w, child: DfStatTile(label: label, value: value, unit: unit, caption: caption));
              return Wrap(spacing: 8, runSpacing: 8, children: [
                tile('Updates sent', '${e.updatesSent}'),
                tile('Interval', e.observedIntervalMs == null ? '-' : (e.observedIntervalMs! / 1000).toStringAsFixed(1), 's', interval == null ? 'observed' : 'observed · configured $interval s'),
                if (e.elapsedMs != null) tile('Moving time', formatSimDuration(Duration(milliseconds: e.elapsedMs!))),
                if (isRoute && e.speedKmh != null) tile('Speed', e.speedKmh!.toStringAsFixed(0), 'km/h'),
                if (isRoute)
                  tile('Simulated time left', e.state == MockState.arrived ? 'Arrived' : (speed <= 0 || eta == null ? 'Holding' : formatSimDuration(eta)), null,
                      plan == null ? 'not a traffic ETA · stops not included' : 'not a traffic ETA'),
              ]);
            }),
          ],
        ),
      );
    });
  }
}

/// Small coordinate summary with copy action.
class CoordinateLine extends StatelessWidget {
  const CoordinateLine({super.key, required this.point, this.caption});
  final GeoPoint? point;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        DfIconBadge(Icons.place_outlined, module: 'LOC'),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(point == null ? 'No location selected' : CoordinateParser.format(point!), style: AppTheme.mono(context).copyWith(fontWeight: FontWeight.w700)),
              if (caption != null) Text(caption!, style: context.tt.bodySmall),
            ],
          ),
        ),
        if (point != null)
          IconButton(
            tooltip: 'Copy coordinates',
            icon: const Icon(Icons.copy_rounded),
            onPressed: () => DfFeedback.copy(CoordinateParser.format(point!), what: 'Coordinates'),
          ),
      ],
    );
  }
}

/// Text input dialog (name a place/route).
Future<String?> askText(BuildContext context, {required String title, String initial = '', String label = 'Name', String confirm = 'Save'}) async {
  final c = TextEditingController(text: initial);
  final r = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(controller: c, autofocus: true, maxLength: 80, decoration: InputDecoration(labelText: label), onSubmitted: (v) => Navigator.pop(ctx, v)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: Text(confirm)),
      ],
    ),
  );

  return r;
}

/// Signal-loss simulation: choose how long DevFriend pauses its own mock updates.
Future<int?> pickFeedPause(BuildContext context) => showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('Pause mock feed', style: ctx.tt.titleLarge),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: DfBanner('Simulates signal loss by pausing DevFriend mock updates only. It cannot switch off real GNSS or other location providers.', tone: DfTone.info),
              ),
              for (final s in const [5, 10, 30, 60, 120])
                ListTile(title: Text('$s seconds'), onTap: () => Navigator.pop(ctx, s), minTileHeight: 48),
            ],
          ),
        ),
      ),
    );

/// Status chip with the same look as `DfStatusChip`, but its label wraps so long state labels (e.g.
/// "Arrived - holding location") never overflow at 320 px / 200% text.
class LocStatusChip extends StatelessWidget {
  const LocStatusChip(this.label, {super.key, this.tone = DfTone.neutral, this.icon});
  final String label;
  final DfTone tone;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.df;
    final (fg, bg) = switch (tone) {
      DfTone.neutral => (c.textMuted, c.surfaceMuted),
      DfTone.info => (c.info, c.infoBg),
      DfTone.success => (c.success, c.successBg),
      DfTone.warning => (c.warning, c.warningBg),
      DfTone.error => (c.error, c.errorBg),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 14, color: fg), const SizedBox(width: 4)],
          Flexible(child: Text(label, style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600))),
        ],
      ),
    );
  }
}
