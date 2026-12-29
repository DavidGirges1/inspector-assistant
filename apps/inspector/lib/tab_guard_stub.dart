import 'dart:async';

/// No-op tab coordinator on native platforms (single app window).
class TabGuard {
  TabGuard();

  final String tabId = 'native';
  final StreamController<String> _changes =
      StreamController<String>.broadcast();
  final StreamController<Set<String>> _conflicts =
      StreamController<Set<String>>.broadcast();

  Stream<String> get dataChanges => _changes.stream;
  Stream<Set<String>> get openDrawingsElsewhere => _conflicts.stream;

  void setActiveDrawing(String? drawingId) {}
  void setBusy(bool busy) {}
  void notifyDataChanged(String drawingId) {}
  bool isDrawingOpenElsewhere(String drawingId) => false;
  bool get anyOtherTabBusy => false;

  void dispose() {
    _changes.close();
    _conflicts.close();
  }
}
