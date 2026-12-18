import 'package:flutter/material.dart';

import '../../../app/config/app_info.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_logo.dart';
import '../../../app/utils/custom_widgets/df_page.dart';

/// About, privacy and quick help.
class AboutView extends StatelessWidget {
  const AboutView({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget para(String title, String body) => Padding(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(title, style: t.titleSmall), const SizedBox(height: 4), Text(body, style: t.bodyMedium?.copyWith(height: 1.45))]),
        );
    return DfPage(
      title: 'About & privacy',
      subtitle: 'v${AppInfo.version} (${AppInfo.build})',
      body: DfCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Center(child: DfLogoLockup(maxWidth: 200)),
            const SizedBox(height: 8),
            Center(child: Text(AppInfo.tagline, style: t.titleMedium, textAlign: TextAlign.center)),
            const SizedBox(height: 20),
            para('No account, no backend',
                'DevFriend has no login, cloud sync, analytics or telemetry. All collections, profiles, routes, colors, snippets and settings are stored only on this device.'),
            para('Network access',
                'DevFriend contacts the internet only when you ask it to: sending an API request, running a speed test, DNS/TLS/ping checks, a public-IP lookup or loading map tiles from a provider you configured. Each endpoint is shown before use.'),
            para('Secrets',
                'Sensitive data (API collections, environments, drafts, history, snippets) is stored in encrypted local databases. The encryption key and secret values live in the Android Keystore / iOS Keychain.'),
            para('Exports',
                'Backups and exports exclude secret values, cookies and sensitive history by default. You choose what to include and preview it before sharing.'),
            para('Device-wide simulations',
                'Network simulation (local VPN), mock location and the floating inspector only run after you press Start and grant the required system permission. They never start on launch, boot or when a profile is selected. Use Stop All to end every session.'),
            para('Platform limits',
                'Some capabilities are Android-only (local VPN shaping, system-wide mock location, floating overlays). On iOS the equivalent tools work in preview/screenshot mode and are labelled as such.'),
          ],
        ),
      ),
    );
  }
}
