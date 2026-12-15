import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../app/backup/backup_service.dart';
import '../../app/routes/app_pages.dart';
import '../../app/stores/settings_store.dart';
import '../../app/stores/tool_usage_store.dart';
import '../../core/sessions/session_manager.dart';
import '../../core/storage/hive_service.dart';
import '../../core/theme/tokens.dart';
import '../../core/widgets/df_components.dart';
import '../shell/shell_view.dart';
import '../tools/tool_widgets.dart';

/// APP-01 Home: search, workspace card, quick actions, active sessions, module cards, recent tools.
class HomeView extends StatelessWidget {
  const HomeView({super.key});

  @override
  Widget build(BuildContext context) {
    final usage = ToolUsageStore.to;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                const _Header(),
                const SizedBox(height: 16),
                const SearchEntryField(),
                const _StorageIssues(),
                const _ActiveSessionsBanner(),
                const SizedBox(height: 16),
                const _WorkspaceCard(),
                DfSectionHeader('Quick actions', action: 'Customize', onAction: () => Get.toNamed(PageNames.customizeQuick)),
                Obx(() {
                  final tools = usage.resolve(usage.quickActions.value);
                  return Row(
                    children: [
                      for (var i = 0; i < tools.length; i++) ...[if (i > 0) const SizedBox(width: 8), Expanded(child: QuickActionTile(tool: tools[i]))],
                    ],
                  );
                }),
                DfSectionHeader('Your tool labs', action: 'View all', onAction: () => ShellController.to.go(1)),
                const ModuleGrid(),
                Obx(() {
                  final recent = usage.resolve(usage.recent.value).take(5).toList();
                  if (recent.isEmpty) return const SizedBox.shrink();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DfSectionHeader('Recent tools', action: 'Clear', onAction: usage.clearRecent),
                      DfListGroup(children: [for (final t in recent) ToolTile(tool: t)]),
                    ],
                  );
                }),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header();

  @override
  Widget build(BuildContext context) {
    final settings = SettingsStore.to;
    return Row(
      children: [
        const AppLogo(size: 44),
        const SizedBox(width: 12),
        Expanded(child: Text('DevFriend', style: context.tt.headlineSmall)),
        Obx(() {
          final dark = settings.themeMode.value == 'dark' || (settings.themeMode.value == 'system' && MediaQuery.platformBrightnessOf(context) == Brightness.dark);
          return IconButton(
            tooltip: dark ? 'Switch to light theme' : 'Switch to dark theme',
            icon: Icon(dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined),
            onPressed: () => settings.setTheme(dark ? 'light' : 'dark'),
          );
        }),
        IconButton(tooltip: 'Settings', icon: const Icon(Icons.settings_outlined), onPressed: () => ShellController.to.go(3)),
      ],
    );
  }
}

class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 40});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(colors: [Color(0xFF3B6EF0), Color(0xFF2350D8)], begin: Alignment.topLeft, end: Alignment.bottomRight),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(Icons.code_rounded, color: Colors.white, size: size * 0.55, semanticLabel: 'DevFriend logo'),
    );
  }
}

class _WorkspaceCard extends StatelessWidget {
  const _WorkspaceCard();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(DfTokens.rXLarge),
        gradient: const LinearGradient(colors: [Color(0xFF2E63EA), Color(0xFF1E46C4)], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Wrap(
            spacing: 12,
            runSpacing: 4,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('YOUR WORKSPACE', style: TextStyle(color: Color(0xFFDCE6FF), fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w600)),
              Text.rich(
                TextSpan(children: [
                  WidgetSpan(alignment: PlaceholderAlignment.middle, child: Icon(Icons.shield_outlined, color: Colors.white, size: 16)),
                  TextSpan(text: ' Local-first'),
                ]),
                style: TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text('Make testing effortless.', style: TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text('Six labs. One friendly workspace for your everyday development.', style: TextStyle(color: Color(0xFFE4EBFF), height: 1.35)),
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFF1E46C4)),
                onPressed: () => ShellController.to.go(1),
                icon: const Icon(Icons.grid_view_rounded, size: 18),
                label: const Text('Explore tools'),
              ),
              const Text('No account required', style: TextStyle(color: Color(0xFFE4EBFF))),
            ],
          ),
        ],
      ),
    );
  }
}

/// Shown only when a native session is active (spec §3.2).
class _ActiveSessionsBanner extends StatelessWidget {
  const _ActiveSessionsBanner();

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final active = SessionManager.to.active;
      if (active.isEmpty) return const SizedBox.shrink();
      final interrupted = active.any((s) => s.state == SessionState.interrupted);
      return Padding(
        padding: const EdgeInsets.only(top: 12),
        child: DfBanner(
          active.map((s) => '${s.title}: ${s.summary}').join('\n'),
          title: interrupted ? 'Session interrupted' : '${active.length} active session${active.length == 1 ? '' : 's'}',
          tone: interrupted ? DfTone.error : DfTone.info,
          icon: Icons.bolt_rounded,
          action: 'Manage sessions',
          onAction: () => Get.toNamed(PageNames.sessions),
        ),
      );
    });
  }
}

class _StorageIssues extends StatelessWidget {
  const _StorageIssues();

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final issues = HiveService.to.issues;
      final notice = BackupService.to.recoveryNotice.value;
      return Column(
        children: [
          if (notice != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: DfBanner(notice, title: 'Restore rolled back', tone: DfTone.warning, action: 'Dismiss', onAction: () => BackupService.to.recoveryNotice.value = null),
            ),
          if (issues.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: DfBanner(
                'Some saved data could not be opened (${issues.map((i) => i.box).join(', ')}). Nothing was deleted.',
                title: 'Storage needs attention',
                tone: DfTone.error,
                action: 'Review',
                onAction: () => Get.toNamed(PageNames.storage),
              ),
            ),
        ],
      );
    });
  }
}
