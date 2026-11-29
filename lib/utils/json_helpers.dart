/// Defensive JSON coercion helpers for parsing LLM-generated and persisted payloads
/// without throwing strict runtime cast exceptions when models emit booleans,
/// numbers, or alternative list/string representations.
class JsonHelpers {
  JsonHelpers._();

  /// Coerces scalars ([String], [num], [bool]) to [String], returning null only for null.
  static String? asString(dynamic value) {
    if (value == null) return null;
    if (value is String) return value;
    return value.toString();
  }

  /// Coerces optional metadata/hint strings while treating null, empty strings,
  /// and boolean sentinels (e.g. LLM returning `false` instead of `null`) as null.
  static String? asOptionalText(dynamic value) {
    if (value == null || value is bool) return null;
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  /// Joins lists or coerces scalars into a single readable text block.
  static String? asTextBlock(dynamic value) {
    if (value == null || value is bool) return null;
    if (value is List) {
      final parts = value
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .toList();
      return parts.isEmpty ? null : parts.join('\n');
    }
    final text = value.toString().trim();
    return text.isEmpty ? null : text;
  }

  static bool asBool(dynamic value, {required bool fallback}) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      if (lower == 'true' || lower == '1' || lower == 'yes') return true;
      if (lower == 'false' || lower == '0' || lower == 'no') return false;
    }
    return fallback;
  }

  static int asInt(dynamic value, {required int fallback}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) {
      return int.tryParse(value.trim()) ??
          double.tryParse(value.trim())?.toInt() ??
          fallback;
    }
    return fallback;
  }

  static double? asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.trim());
    return null;
  }

  static List<String> asStringList(dynamic value) {
    if (value is List) {
      return value
          .where((e) => e != null)
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    if (value is String && value.trim().isNotEmpty) {
      return value
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return const [];
  }
}
