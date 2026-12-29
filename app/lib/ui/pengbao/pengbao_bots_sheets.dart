// Sheets owned by the Bots tab: creating a desktop Bot and entering a memory
// entry. Each keeps its own TextEditingController alive through route exits.

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../common/sheet_title_bar.dart';

class CreateBotSheet extends StatefulWidget {
  const CreateBotSheet({super.key, required this.models, this.initialModel});

  final List<DsBotModel> models;
  final String? initialModel;

  @override
  State<CreateBotSheet> createState() => _CreateBotSheetState();
}

class _CreateBotSheetState extends State<CreateBotSheet> {
  final _name = TextEditingController();
  final _role = TextEditingController();
  var _color = dsBotPickerColors.first;
  late String? _model = widget.models.any((m) => m.ref == widget.initialModel)
      ? widget.initialModel
      : widget.models.firstOrNull?.ref;

  @override
  void dispose() {
    _name.dispose();
    _role.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom + 16),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetTitleBar('创建 Bot'),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: TextField(
                  key: const ValueKey('create-bot-name'),
                  controller: _name,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: '名字'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: TextField(
                  key: const ValueKey('create-bot-role'),
                  controller: _role,
                  decoration: const InputDecoration(labelText: '角色（可选）'),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final ink in dsBotPickerColors)
                      ChoiceChip(
                        key: ValueKey('create-bot-color-$ink'),
                        label: Text(ink),
                        selected: _color == ink,
                        onSelected: (_) => setState(() => _color = ink),
                      ),
                  ],
                ),
              ),
              if (widget.models.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                  child: DropdownButtonFormField<String>(
                    initialValue: _model,
                    decoration: const InputDecoration(labelText: '模型'),
                    items: [
                      for (final item in widget.models)
                        DropdownMenuItem(value: item.ref, child: Text(item.name.isEmpty ? item.ref : item.name)),
                    ],
                    onChanged: (value) => setState(() => _model = value),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                child: FilledButton(
                  key: const ValueKey('create-bot-confirm'),
                  onPressed: () {
                    final trimmed = _name.text.trim();
                    if (trimmed.isEmpty) return;
                    Navigator.pop(context, (
                      name: trimmed,
                      role: _role.text.trim(),
                      color: _color,
                      model: _model,
                    ));
                  },
                  child: const Text('创建'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class MemoryTextDialog extends StatefulWidget {
  const MemoryTextDialog({super.key, required this.title, required this.fieldKey, this.initial = '', this.hint});

  final String title;
  final Key fieldKey;
  final String initial;
  final String? hint;

  @override
  State<MemoryTextDialog> createState() => _MemoryTextDialogState();
}

class _MemoryTextDialogState extends State<MemoryTextDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        key: widget.fieldKey,
        controller: _controller,
        autofocus: true,
        maxLines: 3,
        decoration: InputDecoration(hintText: widget.hint),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, _controller.text.trim()), child: const Text('保存')),
      ],
    );
  }
}
