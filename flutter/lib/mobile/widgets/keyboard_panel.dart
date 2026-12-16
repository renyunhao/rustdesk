import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Panel labels, kept on the Dart side on purpose.
///
/// `translate()` reads the table compiled into `librustdesk.so` (`src/lang/*.rs`).
/// This client reuses the stock official library, so keys added only in the fork
/// are simply missing there and the tabs would fall back to English. Keeping the
/// few strings here means the fork adds nothing to `src/lang/`, which also makes
/// every upstream rebase conflict-free in that directory.
const Map<String, Map<String, String>> _panelLabels = {
  'zh-cn': {
    'Input method': '输入法',
    'Shortcuts': '快捷键',
    'Computer keyboard': '电脑键盘',
  },
  'zh-tw': {
    'Input method': '輸入法',
    'Shortcuts': '快速鍵',
    'Computer keyboard': '電腦鍵盤',
  },
};

/// Same precedence as Rust's `translate_locale()`: the in-app language wins,
/// then the system locale.
String _panelLang() {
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

String panelLabel(String key) => _panelLabels[_panelLang()]?[key] ?? key;

enum MobileKeyboardTab { ime, shortcuts, computerKeyboard }

/// Bottom keyboard panel used in landscape.
///
/// Portrait keeps the top key bar. In landscape the top bar and the soft
/// keyboard together covered most of the remote image, so the keys are grouped
/// into tabs of a panel docked above the keyboard instead.
class MobileKeyboardPanel extends StatefulWidget {
  final MobileKeyboardTab tab;
  final ValueChanged<MobileKeyboardTab> onTabChanged;
  final VoidCallback onClose;

  const MobileKeyboardPanel({
    super.key,
    required this.tab,
    required this.onTabChanged,
    required this.onClose,
  });

  @override
  State<MobileKeyboardPanel> createState() => _MobileKeyboardPanelState();
}

class _MobileKeyboardPanelState extends State<MobileKeyboardPanel> {
  static const _keyHeight = 34.0;
  static const _keyColor = Color(0xFF3A3A3A);

  InputModel get inputModel => gFFI.inputModel;
  bool get _isMac => gFFI.ffiModel.pi.platform == kPeerPlatformMacOS;

  @override
  Widget build(BuildContext context) {
    return Padding(
      // Sit right above the soft keyboard when it is open.
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Material(
        color: const Color(0xF0202020),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _tabBar(),
            if (widget.tab == MobileKeyboardTab.shortcuts) _shortcuts(),
            if (widget.tab == MobileKeyboardTab.computerKeyboard)
              _computerKeyboard(),
            if (widget.tab == MobileKeyboardTab.ime) const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }

  Widget _tabBar() {
    Widget tab(MobileKeyboardTab value, String label) {
      final active = widget.tab == value;
      return Expanded(
        child: InkWell(
          onTap: () => widget.onTabChanged(value),
          child: Container(
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                    color: active ? MyTheme.accent : Colors.transparent,
                    width: 2),
              ),
            ),
            child: Text(
              panelLabel(label),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 14,
                  color: active ? MyTheme.accent : Colors.white70),
            ),
          ),
        ),
      );
    }

    return Row(children: [
      tab(MobileKeyboardTab.ime, 'Input method'),
      tab(MobileKeyboardTab.shortcuts, 'Shortcuts'),
      tab(MobileKeyboardTab.computerKeyboard, 'Computer keyboard'),
      IconButton(
        icon: const Icon(Icons.close, size: 20, color: Colors.white70),
        onPressed: widget.onClose,
        visualDensity: VisualDensity.compact,
      ),
    ]);
  }

  Widget _keyButton(String label, VoidCallback onTap,
      {bool active = false, IconData? icon, int flex = 1}) {
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 1.5),
        child: SizedBox(
          height: _keyHeight,
          child: TextButton(
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              backgroundColor: active ? MyTheme.accent80 : _keyColor,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(5)),
            ),
            onPressed: onTap,
            child: icon != null
                ? Icon(icon, size: 16, color: Colors.white)
                : Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12)),
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, VoidCallback onTap) {
    return TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 0),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: _keyColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
      onPressed: onTap,
      child: Text(label,
          style: const TextStyle(color: Colors.white, fontSize: 12)),
    );
  }

  void _pressKey(String name) => inputModel.inputKey(name);

  /// Sends a key while [ctrl]/[alt]/[shift]/[command] are held for this single
  /// keystroke, keeping any modifier the user toggled on.
  void _pressWithModifiers(String name,
      {bool ctrl = false,
      bool alt = false,
      bool shift = false,
      bool command = false}) {
    final oldCtrl = inputModel.ctrl;
    final oldAlt = inputModel.alt;
    final oldShift = inputModel.shift;
    final oldCommand = inputModel.command;
    inputModel.ctrl = oldCtrl || ctrl;
    inputModel.alt = oldAlt || alt;
    inputModel.shift = oldShift || shift;
    inputModel.command = oldCommand || command;
    inputModel.inputKey(name);
    inputModel.ctrl = oldCtrl;
    inputModel.alt = oldAlt;
    inputModel.shift = oldShift;
    inputModel.command = oldCommand;
  }

  /// Sticky modifier keys shared by the shortcut and computer keyboard tabs, so
  /// a modifier left on is always visible and never silently sticks.
  Widget _modifierRow() {
    Widget modifier(String label, bool active, VoidCallback onTap) =>
        _keyButton(label, () {
          setState(onTap);
        }, active: active);
    return Row(children: [
      modifier(
          'Ctrl', inputModel.ctrl, () => inputModel.ctrl = !inputModel.ctrl),
      modifier('Shift', inputModel.shift,
          () => inputModel.shift = !inputModel.shift),
      modifier('Alt', inputModel.alt, () => inputModel.alt = !inputModel.alt),
      modifier(_isMac ? 'Cmd' : 'Win', inputModel.command,
          () => inputModel.command = !inputModel.command),
    ]);
  }

  Widget _shortcuts() {
    final ctrlName = _isMac ? 'Cmd' : 'Ctrl';
    final winName = _isMac ? 'Cmd' : 'Win';
    final edit = <Widget>[
      for (final key in const ['C', 'V', 'X', 'A', 'Z', 'S'])
        _chip(
            '$ctrlName+$key',
            () =>
                _pressWithModifiers('VK_$key', ctrl: !_isMac, command: _isMac)),
    ];
    final system = <Widget>[
      _chip('Caps Lock', () => _pressKey('VK_CAPITAL')),
      _chip(winName, () => _pressKey('Meta')),
      _chip('$winName+D', () => _pressWithModifiers('VK_D', command: true)),
      _chip('$winName+Tab', () => _pressWithModifiers('VK_TAB', command: true)),
    ];
    final keys = <Widget>[
      _chip('Esc', () => _pressKey('VK_ESCAPE')),
      _chip('Tab', () => _pressKey('VK_TAB')),
      _chip('Enter', () => _pressKey('VK_ENTER')),
      _chip('Backspace', () => _pressKey('VK_BACK')),
      _chip('Del', () => _pressKey('VK_DELETE')),
      _chip('Home', () => _pressKey('VK_HOME')),
      _chip('End', () => _pressKey('VK_END')),
      _chip('PgUp', () => _pressKey('VK_PRIOR')),
      _chip('PgDn', () => _pressKey('VK_NEXT')),
      _chip('←', () => _pressKey('VK_LEFT')),
      _chip('↑', () => _pressKey('VK_UP')),
      _chip('↓', () => _pressKey('VK_DOWN')),
      _chip('→', () => _pressKey('VK_RIGHT')),
      for (var i = 1; i <= 12; ++i) _chip('F$i', () => _pressKey('VK_F$i')),
    ];
    Widget group(List<Widget> children) => Wrap(
          spacing: 6,
          runSpacing: 6,
          children: children,
        );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _modifierRow(),
        ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.42),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                group(edit),
                const SizedBox(height: 8),
                group(system),
                const SizedBox(height: 8),
                group(keys),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _computerKeyboard() {
    Widget row(List<String> labels, {Map<String, int> flex = const {}}) => Row(
          children: [
            for (final label in labels)
              _keyButton(_keyLabel(label), () => _pressKey(_keyName(label)),
                  flex: flex[label] ?? 1),
          ],
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _modifierRow(),
          row(const ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0']),
          row(const ['Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P']),
          row(const ['A', 'S', 'D', 'F', 'G', 'H', 'J', 'K', 'L', 'backspace']),
          row(const ['Z', 'X', 'C', 'V', 'B', 'N', 'M', 'space', 'enter'],
              flex: const {'space': 3, 'enter': 2}),
        ],
      ),
    );
  }

  String _keyLabel(String label) {
    switch (label) {
      case 'backspace':
        return '⌫';
      case 'space':
        return 'Space';
      case 'enter':
        return 'Enter';
    }
    return label;
  }

  String _keyName(String label) {
    switch (label) {
      case 'backspace':
        return 'VK_BACK';
      case 'space':
        return 'VK_SPACE';
      case 'enter':
        return 'VK_ENTER';
    }
    return 'VK_$label';
  }
}
