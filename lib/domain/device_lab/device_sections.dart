/// Display metadata for the snapshot sections (DEV-S01/S02). Icons live in the view layer.
class SectionMeta {
  const SectionMeta(this.id, this.title, this.subtitle, {this.live = false});
  final String id;
  final String title;
  final String subtitle;

  /// Sampled every 2 s while its detail screen is visible (spec §8.2); other sections are static.
  final bool live;

  static const all = <SectionMeta>[
    SectionMeta('system', 'Device information', 'Model, OS, build & architecture'),
    SectionMeta('storage', 'Storage', 'Total, used & available'),
    SectionMeta('memory', 'Memory', 'RAM and memory pressure', live: true),
    SectionMeta('battery', 'Battery', 'Charge, temperature & health', live: true),
    SectionMeta('cpu', 'CPU & thermal', 'Processor and thermal state', live: true),
    SectionMeta('network', 'Network', 'Transport and addresses'),
    SectionMeta('display', 'Display', 'Resolution, scale & refresh'),
    SectionMeta('identifiers', 'Identifiers', 'Restricted fields where applicable'),
    SectionMeta('updates', 'System updates', 'OS version and settings'),
    SectionMeta('developer', 'Developer settings', 'Developer options status'),
  ];

  static SectionMeta of(String id) => all.firstWhere((s) => s.id == id, orElse: () => SectionMeta(id, id, ''));

  /// Sections read for the overview / report (all of the contract's sections).
  static List<String> get ids => [for (final s in all) s.id];
}
