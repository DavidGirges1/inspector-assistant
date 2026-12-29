import 'dart:async';
import 'dart:js_interop';

import 'package:uuid/uuid.dart';
import 'package:web/web.dart' as web;

/// Coordinates multiple browser tabs via BroadcastChannel to prevent silent
/// overwrites and to block premature service-worker reloads during active edits.
class TabGuard {
  TabGuard() {
    try {
      final ch = web.BroadcastChannel('inspector-assistant-tabs');
      _channel = ch;
      ch.addEventListener(
        'message',
        ((web.MessageEvent event) {
          _handleMessage(event.data);
        }).toJS,
      );
      _heartbeat = Timer.periodic(
        const Duration(seconds: 4),
        (_) => _broadcast('hello'),
      );
      _pruneTimer = Timer.periodic(const Duration(seconds: 5), (_) => _prune());
      _broadcast('hello');
    } catch (_) {
      // BroadcastChannel unavailable; degrade safely.
    }
  }

  final String tabId = const Uuid().v4();
  web.BroadcastChannel? _channel;
  Timer? _heartbeat;
  Timer? _pruneTimer;

  String? _activeDrawing;
  bool _busy = false;

  final Map<String, ({String? drawing, bool busy, int seenAt})> _peers = {};
  final StreamController<String> _changes =
      StreamController<String>.broadcast();
  final StreamController<Set<String>> _conflicts =
      StreamController<Set<String>>.broadcast();

  Stream<String> get dataChanges => _changes.stream;
  Stream<Set<String>> get openDrawingsElsewhere => _conflicts.stream;

  void _broadcast(String type, {String? drawing}) {
    final ch = _channel;
    if (ch == null) return;
    final msg = <String, Object?>{
      'type': type,
      'tabId': tabId,
      'drawing': drawing ?? _activeDrawing,
      'busy': _busy,
      'ts': DateTime.now().millisecondsSinceEpoch,
    }.jsify();
    try {
      ch.postMessage(msg);
    } catch (_) {}
  }

  void _handleMessage(JSAny? raw) {
    final dartVal = raw?.dartify();
    if (dartVal is! Map) return;
    final peerId = dartVal['tabId'];
    final type = dartVal['type'];
    if (peerId is! String || peerId == tabId || type is! String) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (type == 'bye') {
      _peers.remove(peerId);
      _emitConflicts();
      return;
    }
    final drawing = dartVal['drawing'];
    final busy = dartVal['busy'] == true;
    _peers[peerId] = (
      drawing: drawing is String && drawing.isNotEmpty ? drawing : null,
      busy: busy,
      seenAt: now,
    );
    if (type == 'hello') {
      _broadcast('ack');
    } else if (type == 'data-changed' && drawing is String) {
      _changes.add(drawing);
    }
    _emitConflicts();
  }

  void _prune() {
    final cutoff = DateTime.now().millisecondsSinceEpoch - 12000;
    final before = _peers.length;
    _peers.removeWhere((_, p) => p.seenAt < cutoff);
    if (_peers.length != before) _emitConflicts();
  }

  void _emitConflicts() {
    final active = <String>{
      for (final p in _peers.values)
        if (p.drawing != null) p.drawing!,
    };
    if (!_conflicts.isClosed) _conflicts.add(active);
  }

  void setActiveDrawing(String? drawingId) {
    if (_activeDrawing == drawingId) return;
    _activeDrawing = drawingId;
    _broadcast('state');
  }

  void setBusy(bool busy) {
    if (_busy == busy) return;
    _busy = busy;
    _broadcast('state');
  }

  void notifyDataChanged(String drawingId) {
    _broadcast('data-changed', drawing: drawingId);
  }

  bool isDrawingOpenElsewhere(String drawingId) =>
      _peers.values.any((p) => p.drawing == drawingId);

  bool get anyOtherTabBusy => _peers.values.any((p) => p.busy);

  void dispose() {
    _heartbeat?.cancel();
    _pruneTimer?.cancel();
    _broadcast('bye');
    try {
      _channel?.close();
    } catch (_) {}
    _changes.close();
    _conflicts.close();
  }
}
