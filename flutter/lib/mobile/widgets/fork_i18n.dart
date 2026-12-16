import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Strings owned by this fork, kept on the Dart side on purpose.
///
/// `translate()` reads the table compiled into `librustdesk.so` (`src/lang/*.rs`).
/// This client reuses the stock official library, so keys added only in the fork
/// are simply missing there and fall back to English. Keeping the few strings
/// here means the fork adds nothing to `src/lang/`, which also makes every
/// upstream rebase conflict-free in that directory.
///
/// Keys are the English display text, so an untranslated locale degrades to the
/// English label.
const Map<String, Map<String, String>> _forkLabels = {
  'zh-cn': {
    // landscape keyboard panel tabs
    'Input method': '输入法',
    'Shortcuts': '快捷键',
    'Computer keyboard': '电脑键盘',
    // floating orientation button
    'Follow sensor': '自动',
    'Lock landscape': '横屏',
    'Lock portrait': '竖屏',
    'Screen orientation': '屏幕方向',
    'Follow sensor hint': '跟随传感器',
  },
  'zh-tw': {
    'Input method': '輸入法',
    'Shortcuts': '快速鍵',
    'Computer keyboard': '電腦鍵盤',
    'Follow sensor': '自動',
    'Lock landscape': '橫屏',
    'Lock portrait': '豎屏',
    'Screen orientation': '螢幕方向',
    'Follow sensor hint': '跟隨感應器',
  },
};

/// Same precedence as Rust's `translate_locale()`: the in-app language wins,
/// then the system locale.
String forkLang() {
  var lang = bind.mainGetLocalOption(key: kCommConfKeyLang);
  if (lang.isEmpty) {
    lang = localeName;
  }
  lang = lang.toLowerCase();
  if (lang.startsWith('zh')) {
    if (lang.contains('tw') || lang.contains('hk') || lang.contains('mo')) {
      return 'zh-tw';
    }
    if (lang.contains('hant')) return 'zh-tw';
    return 'zh-cn';
  }
  return 'en';
}

String forkLabel(String key) => _forkLabels[forkLang()]?[key] ?? key;
