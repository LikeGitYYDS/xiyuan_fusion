import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/mobile_ui_prefs.dart';

class MobileLayoutSettingsPage extends StatelessWidget {
  const MobileLayoutSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = MobileUiPrefs.instance;
    return Scaffold(
      appBar: AppBar(title: const Text('手机版布局')),
      body: ListenableBuilder(
          listenable: prefs,
          builder: (context, _) => ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  SwitchListTile(
                      title: const Text('极简模式'),
                      subtitle: const Text('收起消息标签和首页附加板块'),
                      value: prefs.minimal,
                      onChanged: (value) async {
                        prefs.minimal = value;
                        await prefs.save();
                      }),
                  SwitchListTile(
                      title: const Text('导航触感反馈'),
                      value: prefs.haptics,
                      onChanged: (value) async {
                        prefs.haptics = value;
                        await prefs.save();
                      }),
                  const ListTile(title: Text('底部导航顺序')),
                  _ordering(prefs.navigation, MobileUiPrefs.navigationLabels,
                      prefs.save),
                  const ListTile(title: Text('首页板块顺序与显示')),
                  _ordering(
                      prefs.homeSections, MobileUiPrefs.homeLabels, prefs.save,
                      hidden: prefs.hiddenHome),
                  const Divider(),
                  ListTile(
                      title: const Text('隐私说明'),
                      onTap: () => showMobileLegal(
                          context, '隐私说明', 'privacy_policy.md')),
                  ListTile(
                      title: const Text('使用说明'),
                      onTap: () => showMobileLegal(
                          context, '使用说明', 'user_agreement.md')),
                ],
              )),
    );
  }

  Widget _ordering(
      List<int> items, List<String> labels, Future<void> Function() save,
      {Set<int>? hidden}) {
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: items.length,
      onReorder: (from, to) {
        items.insert(to > from ? to - 1 : to, items.removeAt(from));
        save();
      },
      itemBuilder: (_, index) {
        final id = items[index];
        return ListTile(
          key: ValueKey(id),
          leading: ReorderableDragStartListener(
              index: index,
              child: const Padding(
                  padding: EdgeInsets.all(8), child: Icon(Icons.drag_handle))),
          title: Text(labels[id]),
          trailing: hidden == null
              ? null
              : Switch(
                  value: !hidden.contains(id),
                  onChanged: (show) async {
                    if (show) {
                      hidden.remove(id);
                    } else {
                      hidden.add(id);
                    }
                    await save();
                  }),
        );
      },
    );
  }
}

Future<void> showMobileLegal(
    BuildContext context, String title, String asset) async {
  final text = await rootBundle.loadString('assets/legal/$asset');
  if (!context.mounted) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (context) => Scaffold(
            appBar: AppBar(title: Text(title)),
            body: ListView(padding: const EdgeInsets.all(20), children: [
              for (final paragraph
                  in text.replaceAll('\r\n', '\n').split('\n\n').skip(1))
                Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: SelectableText(paragraph.trim())),
            ]),
          )));
}
