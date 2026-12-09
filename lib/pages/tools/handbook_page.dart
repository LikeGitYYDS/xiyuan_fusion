import 'package:flutter/material.dart';

import '../../services/handbook_repository.dart';

class HandbookPage extends StatefulWidget {
  const HandbookPage({super.key});

  @override
  State<HandbookPage> createState() => _HandbookPageState();
}

class _HandbookPageState extends State<HandbookPage> {
  final _handbook = HandbookRepository.instance.load();
  String _query = '';

  void _open(String title, List<HandbookBlock> blocks, {int? match}) {
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) =>
          _HandbookSectionPage(title: title, blocks: blocks, match: match),
    ));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('学生手册')),
        body: FutureBuilder<HandbookData>(
            future: _handbook,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('无法读取内置学生手册'));
              }
              final handbook = snapshot.data;
              if (handbook == null) {
                return const Center(child: CircularProgressIndicator());
              }
              if (handbook.chapters.isEmpty && handbook.frontMatter.isEmpty) {
                return const Center(child: Text('暂无本地学生手册'));
              }
              final hits = _query.isEmpty
                  ? const <HandbookHit>[]
                  : handbook.search(_query);
              return ListView(padding: const EdgeInsets.all(20), children: [
                Text('${handbook.meta['title']} · ${handbook.meta['edition']}'),
                const SizedBox(height: 12),
                TextField(
                  decoration: const InputDecoration(
                      labelText: '搜索手册', prefixIcon: Icon(Icons.search)),
                  onChanged: (value) => setState(() => _query = value.trim()),
                ),
                if (_query.isEmpty) ...[
                  if (handbook.frontMatter.isNotEmpty)
                    ListTile(
                        title: const Text('卷首与使用说明'),
                        onTap: () => _open('卷首与使用说明', handbook.frontMatter)),
                  for (final chapter in handbook.visibleChapters)
                    ExpansionTile(title: Text(chapter.title), children: [
                      for (final section in chapter.sections)
                        ListTile(
                            title: Text(section.title),
                            onTap: () => _open(section.title, section.blocks)),
                    ]),
                ] else ...[
                  if (hits.isEmpty)
                    const Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: Text('没有匹配的条目')),
                  for (final hit in hits)
                    ListTile(
                      title: Text(hit.sectionTitle),
                      subtitle: Text(hit.text,
                          maxLines: 3, overflow: TextOverflow.ellipsis),
                      onTap: () {
                        final chapter = handbook.chapters.firstWhere(
                            (chapter) => chapter.index == hit.chapterIndex);
                        final section = chapter.sections.firstWhere(
                            (section) => section.index == hit.sectionIndex);
                        _open(section.title, section.blocks,
                            match: hit.blockIndex);
                      },
                    ),
                ],
              ]);
            }),
      );
}

class _HandbookSectionPage extends StatefulWidget {
  const _HandbookSectionPage(
      {required this.title, required this.blocks, this.match});

  final String title;
  final List<HandbookBlock> blocks;
  final int? match;

  @override
  State<_HandbookSectionPage> createState() => _HandbookSectionPageState();
}

class _HandbookSectionPageState extends State<_HandbookSectionPage> {
  final _matchKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final match = _matchKey.currentContext;
      if (match != null) Scrollable.ensureVisible(match, alignment: 0.15);
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final block in widget.blocks)
                  Padding(
                    key: block.index == widget.match ? _matchKey : null,
                    padding: const EdgeInsets.only(bottom: 14),
                    child: block.rows.isEmpty
                        ? SelectableText(block.text)
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final row in block.rows)
                                  SelectableText(row.join('  |  '))
                              ],
                            )),
                  )
              ],
            )),
      );
}
