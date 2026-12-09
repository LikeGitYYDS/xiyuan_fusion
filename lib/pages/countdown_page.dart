import 'package:flutter/material.dart';

import '../services/countdown_store.dart';
import '../services/info_widget_sync.dart';

class CountdownPage extends StatelessWidget {
  const CountdownPage({super.key});

  Future<void> _edit(BuildContext context, [CountdownItem? item]) async {
    final edited = await showDialog<CountdownItem>(
        context: context, builder: (_) => _CountdownEditor(item: item));
    if (edited == null || !context.mounted) return;
    final store = CountdownStore.instance;
    final saved =
        item == null ? await store.add(edited) : await store.update(edited);
    if (saved) await InfoWidgetSync.countdown();
    if (!saved && context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法保存，请检查倒数日数量')));
    }
  }

  Future<void> _delete(BuildContext context, CountdownItem item) async {
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
              title: const Text('删除倒数日'),
              content: Text('删除「${item.title}」？'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(dialog, false),
                    child: const Text('取消')),
                TextButton(
                    onPressed: () => Navigator.pop(dialog, true),
                    child: const Text('删除')),
              ],
            ));
    if (confirmed == true) {
      await CountdownStore.instance.remove(item.id);
      await InfoWidgetSync.countdown();
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = CountdownStore.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('倒数日')),
      floatingActionButton: FloatingActionButton(
        tooltip: '添加倒数日',
        onPressed: () => _edit(context),
        child: const Icon(Icons.add),
      ),
      body: FutureBuilder<void>(
        future: store.ensureLoaded(),
        builder: (context, snapshot) => ListenableBuilder(
            listenable: store,
            builder: (context, _) {
              if (snapshot.hasError) {
                return const Center(child: Text('无法读取倒数日'));
              }
              if (!store.loaded) {
                return const Center(child: CircularProgressIndicator());
              }
              final now = DateTime.now();
              final items = store.sorted(now);
              if (items.isEmpty) return const Center(child: Text('还没有倒数日'));
              return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 84),
                  children: [
                    for (final item in items)
                      ListTile(
                        onTap: () => _edit(context, item),
                        leading: Icon(item.pinned
                            ? Icons.push_pin_outlined
                            : Icons.event_outlined),
                        title: Text(item.title),
                        subtitle: Text(
                            '${item.label(now)}${item.note.isEmpty ? '' : ' · ${item.note}'}'),
                        trailing: IconButton(
                            tooltip: '删除 ${item.title}',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _delete(context, item)),
                      ),
                  ]);
            }),
      ),
    );
  }
}

class _CountdownEditor extends StatefulWidget {
  const _CountdownEditor({this.item});
  final CountdownItem? item;

  @override
  State<_CountdownEditor> createState() => _CountdownEditorState();
}

class _CountdownEditorState extends State<_CountdownEditor> {
  late final _title = TextEditingController(text: widget.item?.title ?? '');
  late final _note = TextEditingController(text: widget.item?.note ?? '');
  late var _date = widget.item?.date ?? DateUtils.dateOnly(DateTime.now());
  late var _pinned = widget.item?.pinned ?? false;

  @override
  void dispose() {
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.item == null ? '添加倒数日' : '编辑倒数日'),
        content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: _title,
              maxLength: 40,
              decoration: const InputDecoration(labelText: '名称'),
              onChanged: (_) => setState(() {})),
          TextField(
              controller: _note,
              maxLength: 120,
              decoration: const InputDecoration(labelText: '备注')),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('日期'),
            subtitle:
                Text(MaterialLocalizations.of(context).formatMediumDate(_date)),
            onTap: () async {
              final date = await showDatePicker(
                  context: context,
                  initialDate: _date,
                  firstDate: DateTime(1900),
                  lastDate: DateTime(2200));
              if (date != null && mounted) setState(() => _date = date);
            },
          ),
          SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('在首页置顶'),
              value: _pinned,
              onChanged: (value) => setState(() => _pinned = value)),
        ])),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context), child: const Text('取消')),
          FilledButton(
              onPressed: _title.text.trim().isEmpty
                  ? null
                  : () => Navigator.pop(
                      context,
                      CountdownItem(
                        id: widget.item?.id ?? CountdownStore.newId(),
                        title: _title.text.trim(),
                        date: _date,
                        note: _note.text.trim(),
                        pinned: _pinned,
                        emoji: widget.item?.emoji ?? '',
                      )),
              child: const Text('保存')),
        ],
      );
}
