import 'package:flutter/widgets.dart';

/// Focus bookkeeping for the desktop lead panels, which share one slot: the
/// backlog panel and the task panel replace each other there.
///
/// A panel that replaces the other mounts first and the outgoing one is
/// disposed after it, so the outgoing panel's "give focus back" callback would
/// run after the new panel took focus and pull it to the chat. The incoming
/// panel therefore inherits the place to return to, and a panel that goes
/// while another is live gives nothing back.
class LeadPanelFocusHandoff {
  LeadPanelFocusHandoff(this.panelFocus);

  static final List<LeadPanelFocusHandoff> _live = [];

  final FocusNode panelFocus;
  FocusNode? _returnTo;
  bool _entered = false;

  /// Moves focus into the panel once built.
  void enter({required bool Function() isMounted}) {
    _entered = true;
    _returnTo = _live.isEmpty
        ? FocusManager.instance.primaryFocus
        : _live.last._returnTo;
    _live.add(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isMounted()) panelFocus.requestFocus();
    });
  }

  /// Hands focus back to where the user came from, unless another panel now
  /// holds the slot.
  void leave() {
    if (!_entered) return;
    _live.remove(this);
    final back = _returnTo;
    if (back == null || _live.isNotEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_live.isEmpty && back.context != null && back.canRequestFocus) {
        back.requestFocus();
      }
    });
  }
}
