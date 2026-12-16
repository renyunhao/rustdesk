import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/mobile/widgets/fork_i18n.dart';

/// Session-wide orientation policy of the mobile client.
///
/// `SystemChrome.setPreferredOrientations` applies to the whole process, so an
/// orientation locked during a session stays in effect after the page is
/// popped. [restoreAfterSession] undoes it when the session ends.
///
/// The policy is explicit (and observable through [mode]) instead of being
/// derived from `MediaQuery.orientation`: the old button inferred the state from
/// the current geometry, so it could not tell "locked landscape" apart from
/// "following the sensor while lying flat", and the third mode had no visual
/// feedback at all.
enum OrientationMode {
  /// Follow the device sensor (portrait and both landscapes, no portraitDown).
  auto,

  /// Stay landscape, still free to flip 180° between the two landscape sides.
  landscape,

  /// Stay upright portrait.
  portrait;

  /// Tap order used by the floating button.
  OrientationMode get next => switch (this) {
        OrientationMode.auto => OrientationMode.landscape,
        OrientationMode.landscape => OrientationMode.portrait,
        OrientationMode.portrait => OrientationMode.auto,
      };

  String get labelKey => switch (this) {
        OrientationMode.auto => 'Follow sensor',
        OrientationMode.landscape => 'Lock landscape',
        OrientationMode.portrait => 'Lock portrait',
      };
}

class SessionOrientation {
  SessionOrientation._();

  static final ValueNotifier<OrientationMode> mode =
      ValueNotifier(OrientationMode.auto);

  static bool _touched = false;

  /// `portraitDown` is deliberately excluded from [OrientationMode.auto]: an
  /// upside-down remote canvas is never what the user wants, and Android treats
  /// it as sensor-following anyway without it.
  static List<DeviceOrientation> _for(OrientationMode m) => switch (m) {
        OrientationMode.auto => const [
            DeviceOrientation.portraitUp,
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ],
        OrientationMode.landscape => const [
            DeviceOrientation.landscapeLeft,
            DeviceOrientation.landscapeRight,
          ],
        OrientationMode.portrait => const [DeviceOrientation.portraitUp],
      };

  static Future<void> apply(OrientationMode m,
      {bool markTouched = true}) async {
    if (markTouched) _touched = true;
    if (mode.value == m) return;
    mode.value = m;
    await SystemChrome.setPreferredOrientations(_for(m));
  }

  /// Tap on the floating button.
  static Future<void> cycle() => apply(mode.value.next);

  /// Used when connecting to a desktop peer: a PC screen is much wider than a
  /// phone, so the session starts locked landscape.
  static Future<void> lockLandscape() => apply(OrientationMode.landscape);

  static Future<void> lockPortrait() => apply(OrientationMode.portrait);

  static Future<void> followSensor() => apply(OrientationMode.auto);

  /// Back to portrait when this session changed the orientation, and a no-op
  /// when it did not, so sessions that never rotate the screen keep the app's
  /// default behavior.
  static Future<void> restoreAfterSession() async {
    if (!_touched) return;
    _touched = false;
    await apply(OrientationMode.portrait, markTouched: false);
  }
}

/// A draggable floating pill showing the *current* orientation policy and
/// cycling through the three of them on tap.
///
/// - Tap: 跟随传感器 → 锁横屏 → 锁竖屏 → 跟随传感器 …
/// - Long press: jump straight back to following the sensor.
/// - Drag: move it out of the way. The position is kept across rebuilds and
///   rotations, and is clamped into the new screen bounds after a rotation.
///
/// It is placed outside `RawTouchGestureDetectorRegion` on purpose, so that
/// dragging the button never reaches the remote canvas gestures.
class FloatingRotateButton extends StatefulWidget {
  const FloatingRotateButton({super.key});

  @override
  State<FloatingRotateButton> createState() => _FloatingRotateButtonState();
}

class _FloatingRotateButtonState extends State<FloatingRotateButton> {
  static const double _width = 112;
  static const double _height = 40;
  static const double _margin = 6;
  static const double _labelSize = 12;

  /// The three glyphs are drawn from the same 24x24 em box but their ink is
  /// not: `screen_rotation` fills 100% x 100%, while `screen_lock_portrait` /
  /// `screen_lock_landscape` only fill 59% x 92% (measured from
  /// MaterialIcons-Regular). At the same `size` the rotation icon therefore
  /// looks ~1.8x heavier. Scaling it by sqrt(0.543 / 1.0) equalizes the ink
  /// area, so switching states no longer makes the icon jump in size.
  static const double _rotationInkScale = 0.74;
  static const double _iconSize = 22;

  /// Shared between instances so the position survives a page rebuild.
  static Offset? _cachedOffset;

  Offset _offset = Offset.zero;
  bool _placed = false;
  Offset _dragStartOffset = Offset.zero;
  Offset _dragStartGlobal = Offset.zero;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    if (!_placed) {
      _placed = true;
      _offset = _cachedOffset ??
          Offset(size.width - _width - _margin, size.height * 0.32);
    }
    // A rotation changes the usable area, so a position remembered in the
    // previous orientation has to be brought back inside the new bounds.
    _offset = _clamp(_offset, size);
    _cachedOffset = _offset;
  }

  Future<void> _onTap(OrientationMode current) async {
    await SessionOrientation.cycle();
    _announce(current.next);
  }

  Future<void> _onLongPress() async {
    if (SessionOrientation.mode.value == OrientationMode.auto) return;
    await SessionOrientation.followSensor();
    _announce(OrientationMode.auto);
  }

  /// Text feedback, because the canvas keeps rendering while the pill is
  /// tucked under a thumb and a small glyph change is easy to miss.
  void _announce(OrientationMode m) {
    if (m == OrientationMode.auto) {
      showToast(
          '${forkLabel('Screen orientation')}: ${forkLabel('Follow sensor')}'
          '（${forkLabel('Follow sensor hint')}）');
    } else {
      showToast('${forkLabel('Screen orientation')}: ${forkLabel(m.labelKey)}');
    }
  }

  Offset _clamp(Offset o, Size size) {
    final maxX = size.width - _width - _margin;
    final maxY = size.height - _height - _margin;
    return Offset(
      o.dx.clamp(_margin, maxX < _margin ? _margin : maxX),
      o.dy.clamp(_margin, maxY < _margin ? _margin : maxY),
    );
  }

  Widget _glyph(OrientationMode m) {
    final icon = switch (m) {
      OrientationMode.auto => Icons.screen_rotation,
      OrientationMode.landscape => Icons.screen_lock_landscape,
      OrientationMode.portrait => Icons.screen_lock_portrait,
    };
    final size =
        m == OrientationMode.auto ? _iconSize * _rotationInkScale : _iconSize;
    // Fixed box: the label must not shift when the glyph changes.
    return SizedBox(
      width: _iconSize,
      height: _iconSize,
      child: Center(
        child: Icon(icon, size: size, color: Colors.white),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Positioned(
      left: _offset.dx,
      top: _offset.dy,
      child: ValueListenableBuilder<OrientationMode>(
        valueListenable: SessionOrientation.mode,
        builder: (context, mode, _) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _onTap(mode),
          onLongPress: _onLongPress,
          // Position from the pointer's own global position instead of summing
          // per-event deltas: several move events can arrive between two frames,
          // and summing them against a value captured at build time drops the
          // ones that did not trigger a rebuild yet, which makes the button lag
          // behind the finger.
          onPanStart: (details) {
            _dragStartGlobal = details.globalPosition;
            _dragStartOffset = _offset;
          },
          onPanUpdate: (details) {
            final next =
                _dragStartOffset + (details.globalPosition - _dragStartGlobal);
            setState(() {
              _offset = _clamp(next, size);
              _cachedOffset = _offset;
            });
          },
          child: Container(
            width: _width,
            height: _height,
            decoration: BoxDecoration(
              color: Colors.black.withOpacity(0.45),
              borderRadius: BorderRadius.circular(_height / 2),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                _glyph(mode),
                const SizedBox(width: 6),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      forkLabel(mode.labelKey),
                      maxLines: 1,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: _labelSize,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
