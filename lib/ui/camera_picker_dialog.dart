import 'package:material_ui/material_ui.dart';

class CameraPickerDialog extends StatefulWidget {
  const CameraPickerDialog({
    super.key,
    required this.allChannels,
    required this.selectedChannels,
  });

  final List<int> allChannels;
  final List<int> selectedChannels;

  @override
  State<CameraPickerDialog> createState() => _CameraPickerDialogState();
}

class _CameraPickerDialogState extends State<CameraPickerDialog> {
  late final Set<int> _chosen;

  @override
  void initState() {
    super.initState();
    _chosen = Set<int>.from(widget.selectedChannels);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Grid Cameras'),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final ch in widget.allChannels)
                CheckboxListTile(
                  dense: true,
                  value: _chosen.contains(ch),
                  title: Text('Camera $ch'),
                  onChanged: (checked) {
                    setState(() {
                      if (checked == true) {
                        _chosen.add(ch);
                      } else {
                        _chosen.remove(ch);
                      }
                    });
                  },
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _chosen.isEmpty
              ? null
              : () {
                  final ordered = widget.allChannels
                      .where((ch) => _chosen.contains(ch))
                      .toList();
                  Navigator.of(context).pop(ordered);
                },
          child: const Text('Apply'),
        ),
      ],
    );
  }
}
