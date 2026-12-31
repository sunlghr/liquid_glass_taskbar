import 'package:lpinyin/lpinyin.dart';

/// Cached Pinyin projections for one display name or alias.
class PinyinKeys {
  const PinyinKeys({required this.full, required this.initials});

  /// Toneless concatenated Pinyin, e.g. `weixin` for `微信` (ASCII characters
  /// are kept in place, e.g. `QQ音乐` -> `qqyinyue`).
  final String full;

  /// First-letter initials, e.g. `wx` for `微信` (ASCII kept as-is).
  final String initials;
}

/// Offline Pinyin matching helper for the Start Menu search box.
///
/// Names are converted lazily via `lpinyin` (including phrase-level polyphone
/// resolution) and cached, so typing in the search field stays O(1) per name.
class PinyinSearch {
  PinyinSearch._();

  static final Map<String, PinyinKeys?> _cache = <String, PinyinKeys?>{};

  static bool _isHan(int rune) =>
      (rune >= 0x4E00 && rune <= 0x9FFF) || (rune >= 0x3400 && rune <= 0x4DBF);

  static bool containsHan(String text) {
    for (final rune in text.runes) {
      if (_isHan(rune)) return true;
    }
    return false;
  }

  /// Returns the Pinyin projections for [text], or `null` when the text has
  /// no CJK characters (plain ASCII names already match via substring search).
  static PinyinKeys? keysFor(String text) {
    if (text.isEmpty) return null;
    final cached = _cache[text];
    if (cached != null || _cache.containsKey(text)) return cached;
    if (!containsHan(text)) {
      _cache[text] = null;
      return null;
    }
    String full;
    String initials;
    try {
      full = PinyinHelper.getPinyinE(
        text,
        separator: '',
        format: PinyinFormat.WITHOUT_TONE,
      ).toLowerCase();
      initials = PinyinHelper.getShortPinyin(text).toLowerCase();
    } catch (_) {
      _cache[text] = null;
      return null;
    }
    final keys = PinyinKeys(full: full, initials: initials);
    _cache[text] = keys;
    return keys;
  }

  /// Relevance tier of a Pinyin match between [text] and lowercase [query]
  /// (lower is better), or `null` when neither full Pinyin nor initials match.
  static int? score(String text, String query) {
    if (query.isEmpty) return null;
    final keys = keysFor(text);
    if (keys == null) return null;
    if (keys.full == query || keys.initials == query) return 2;
    if (keys.full.startsWith(query) || keys.initials.startsWith(query)) {
      return 3;
    }
    if (keys.full.contains(query)) return 4;
    if (keys.initials.contains(query)) return 5;
    return null;
  }
}
