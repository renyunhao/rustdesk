import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Session-wide orientation policy of the mobile client.
///
/// `SystemChrome.setPreferredOrientations` applies to the whole process, so an
/// orientation locked during a session stays in effect after the page is
/// popped. [restoreAfterSession] undoes it when the session ends.
class SessionOrientation {
  static bool _touched = false;

  static Future<void> lockLandscape() async {
    _touched = true;
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  static Future<void> lockPortrait() async {
    _touched = true;
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
  }

  static Future<void> followSensor() async {
    _touched = true;
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  /// Back to portrait when this session changed the orientation, and a no-op
  /// when it did not, so sessions that never rotate the screen keep the app's
  /// default behavior.
  static Future<void> restoreAfterSession() async {
    if (!_touched) return;
    _touched = false;
    await SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
    ]);
  }
}

/// A draggable floating button that switches the session between portrait and
/// landscape without going through the system quick settings.
///
/// - Tap: toggle between portrait and landscape.
/// - Long press: release the lock and follow the device sensor again.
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
  static const double _size = 44;
  static const double _margin = 6;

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
          Offset(size.width - _size - _margin, size.height * 0.32);
    }
    // A rotation changes the usable area, so a position remembered in the
    // previous orientation has to be brought back inside the new bounds.
    _offset = _clamp(_offset, size);
    _cachedOffset = _offset;
  }

  bool get _isPortrait =>
      MediaQuery.of(context).orientation == Orientation.portrait;

  Future<void> _toggleOrientation() async {
    if (_isPortrait) {
      await SessionOrientation.lockLandscape();
    } else {
      await SessionOrientation.lockPortrait();
    }
  }

  Future<void> _followSensor() async {
    await SessionOrientation.followSensor();
  }

  Offset _clamp(Offset o, Size size) {
    final maxX = size.width - _size - _margin;
    final maxY = size.height - _size - _margin;
    return Offset(
      o.dx.clamp(_margin, maxX < _margin ? _margin : maxX),
      o.dy.clamp(_margin, maxY < _margin ? _margin : maxY),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Positioned(
      left: _offset.dx,
      top: _offset.dy,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggleOrientation,
        onLongPress: _followSensor,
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
          width: _size,
          height: _size,
          decoration: BoxDecoration(
            color: Colors.black.withOpacity(0.35),
            shape: BoxShape.circle,
          ),
          child: Icon(
            _isPortrait ? Icons.screen_rotation : Icons.screen_lock_portrait,
            size: 22,
            color: Colors.white,
          ),
        ),
      ),
    );
  }
}
