/// Validation for a user-configured map tile provider (spec §7.4). DevFriend ships no default tile
/// server: the URL template and attribution are always entered by the user.
class TileConfig {
  TileConfig._();

  static final _placeholder = RegExp(r'\{([^}]*)\}');
  static const _allowed = {'z', 'x', 'y', 's', 'r'};

  /// Returns an error message, or null when [template] is acceptable.
  static String? validateTemplate(String template) {
    final t = template.trim();
    if (t.isEmpty) return 'Enter a tile URL template';
    if (t.length > 500) return 'URL template is too long';
    final uri = Uri.tryParse(t.replaceAll(_placeholder, '0'));
    if (uri == null || !uri.hasAuthority || uri.host.isEmpty) return 'Not a valid URL';
    if (uri.scheme != 'https' && uri.scheme != 'http') return 'Use an https:// URL';
    for (final req in ['{z}', '{x}', '{y}']) {
      if (!t.contains(req)) return 'Template must contain {z}, {x} and {y}';
    }
    for (final m in _placeholder.allMatches(t)) {
      if (!_allowed.contains(m.group(1))) return 'Unsupported placeholder {${m.group(1)}}';
    }
    return null;
  }

  static String? validateAttribution(String text) {
    final t = text.trim();
    if (t.isEmpty) return 'Attribution text is required by most providers';
    if (t.length > 200) return 'Keep attribution under 200 characters';
    return null;
  }

  /// Plain http sends tile requests (and so the viewed area) unencrypted.
  static bool isInsecure(String template) => template.trim().toLowerCase().startsWith('http://');
}
