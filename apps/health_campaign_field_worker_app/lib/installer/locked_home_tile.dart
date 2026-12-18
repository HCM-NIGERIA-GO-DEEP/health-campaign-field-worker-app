import 'package:digit_ui_components/digit_components.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'update_decisions.dart';

/// One Home tile under the Home lock (design D8). Locked, the tile is
/// dimmed with a pause icon, takes no tap, says why on tap, and reads as
/// disabled to a screen reader. Unlocked, it is the tile as before. The
/// tile below keeps its own state either way.
class LockedHomeTile extends StatelessWidget {
  const LockedHomeTile({
    super.key,
    required this.lock,
    required this.label,
    required this.locked,
    required this.child,
  });

  /// Whether Home is locked ([AppUpdateController.homeLock]).
  final ValueListenable<bool> lock;

  /// The tile's text as shown, for a screen reader.
  final String label;

  /// Whether this tile is locked while Home is or is not ([tileLocked]).
  final bool Function(bool homeLocked) locked;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: lock,
      child: child,
      builder: (context, homeLocked, child) {
        final isLocked = locked(homeLocked);
        return Semantics(
          container: isLocked,
          button: isLocked ? true : null,
          enabled: isLocked ? false : null,
          label: isLocked ? label : null,
          hint: isLocked ? lockedTileMessage : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: isLocked
                ? () => Toast.showToast(
                      context,
                      message: lockedTileMessage,
                      type: ToastType.warning,
                      // Keep "Sync" and "Home" as written.
                      sentenceCaseEnabled: false,
                    )
                : null,
            child: Stack(
              children: [
                ExcludeSemantics(
                  excluding: isLocked,
                  child: IgnorePointer(
                    ignoring: isLocked,
                    child: Opacity(opacity: isLocked ? 0.4 : 1, child: child),
                  ),
                ),
                if (isLocked)
                  const Positioned(
                    top: spacer1,
                    right: spacer1,
                    child: Icon(Icons.pause_circle_outline),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
