import 'package:material_ui/material_ui.dart';

import 'store.dart';

class ObservationIndex extends StatefulWidget {
  const ObservationIndex({super.key, required this.pins});
  final List<Pin> pins;
  @override
  State<ObservationIndex> createState() => _ObservationIndexState();
}

class _ObservationIndexState extends State<ObservationIndex> {
  String query = '';

  bool matches(Pin pin) {
    if (query.isEmpty) return true;
    return pin.note.toLowerCase().contains(query) ||
        query == '${pin.number}' ||
        query == '#${pin.number}' ||
        query == 'page ${pin.page}' ||
        (pin.note.isEmpty && 'photos only'.contains(query));
  }

  @override
  Widget build(BuildContext context) {
    final filtered = widget.pins.where(matches).toList();
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: FractionallySizedBox(
        heightFactor: .78,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Observations',
                      style: Theme.of(context).textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close list',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                onChanged: (value) =>
                    setState(() => query = value.trim().toLowerCase()),
                decoration: const InputDecoration(
                  labelText: 'Find a note, #pin or page',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: filtered.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.all(20),
                      child: Text(
                        'No matching observations. Try a note, “#2” or “page 2”.',
                      ),
                    )
                  : ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final p = filtered[i];
                        return ListTile(
                          leading: CircleAvatar(child: Text('${p.number}')),
                          title: Text(
                            p.note.isEmpty ? 'Photos only' : p.note,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text('Page ${p.page}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).pop(p),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
