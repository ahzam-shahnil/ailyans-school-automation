/// Normalizes legacy class display names for printed PDFs without mutating
/// underlying `Class` database rows.
class ClassNameDisplay {
  static String of(String? rawName) {
    if (rawName == null) return '';
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'play' || lower == 'play group') {
      return 'Playgroup';
    }
    return trimmed;
  }
}
