part of 'main.dart';

/// Reports only the browser's eviction policy. It does not check for a backup
/// or claim that the underlying inspection database opened successfully.
class BrowserStorageStatus extends StatefulWidget {
  const BrowserStorageStatus({super.key, this.check = browserPersistence});
  final Future<bool?> Function(bool request) check;

  @override
  State<BrowserStorageStatus> createState() => _BrowserStorageStatusState();
}

class _BrowserStorageStatusState extends State<BrowserStorageStatus> {
  bool _loading = true;
  bool? _protected;
  bool _requested = false;

  @override
  void initState() {
    super.initState();
    _read(false);
  }

  Future<void> _read(bool request) async {
    if (request) {
      setState(() {
        _loading = true;
        _requested = true;
      });
    }
    final value = await widget.check(request);
    if (!mounted) return;
    setState(() {
      _protected = value;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final text = _loading
        ? 'Checking browser storage protection…'
        : switch (_protected) {
            true => 'Browser storage protection is on. This is not a backup.',
            false when _requested => 'Protection was not granted. The browser can remove drafts if space runs low.',
            false => 'The browser can remove drafts if space runs low.',
            null => 'This browser cannot report storage protection.',
          };
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: true, child: Text(text)),
          if (!_loading && _protected == false && !_requested)
            TextButton(
              onPressed: () => _read(true),
              child: const Text('Request storage protection'),
            ),
        ],
      ),
    );
  }
}
