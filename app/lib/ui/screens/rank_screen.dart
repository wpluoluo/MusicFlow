import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/models.dart';
import '../nav_actions.dart';
import '../responsive.dart';
import '../widgets/cover_tile.dart';

class RankScreen extends StatefulWidget {
  const RankScreen({super.key, this.standalone = false});

  /// Pushed as a page rather than shown as a tab.
  final bool standalone;
  @override
  State<RankScreen> createState() => _RankScreenState();
}

class _RankScreenState extends State<RankScreen> {
  List<TopList> _lists = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final lists = await context.read<EngineClient>().topLists();
      if (mounted) setState(() => _lists = lists);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Group charts by platform so the page reads like a directory.
    final grouped = <String, List<TopList>>{};
    for (final t in _lists) {
      grouped.putIfAbsent(t.source, () => []).add(t);
    }
    final sources = grouped.keys.toList();

    final body = RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        slivers: [
          // Desktop keeps the oversized page title every other tab uses; on a
          // pushed page the AppBar carries it instead.
          if (!widget.standalone)
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(20, 18, 20, 8),
                child: Text('排行榜',
                    style: TextStyle(
                        fontSize: 27,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.2)),
              ),
            ),
          if (_loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            SliverFillRemaining(hasScrollBody: false, child: Center(child: Text(_error!)))
          else
            for (final src in sources)
              SliverToBoxAdapter(child: _section(src, grouped[src]!)),
          SliverToBoxAdapter(
            child: SizedBox(
                height: 24 + MediaQuery.paddingOf(context).bottom),
          ),
        ],
      ),
    );
    if (!widget.standalone) {
      // Desktop tab: the shell already owns the Scaffold, so this page only has to
      // supply a Material surface. Wrapping it here is the safety net — text with
      // no Material ancestor is drawn with a red flag, which is what a bare body
      // produced when this page was pushed as a route by mistake.
      return Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: body,
      );
    }
    // Pushed as its own page (phone): give it a real AppBar with a way back and
    // keep the title clear of the status bar.
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back_rounded, size: 22),
        ),
        title: const Text('排行榜',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
      ),
      body: SafeArea(top: false, child: body),
    );
  }

  Widget _section(String source, List<TopList> items) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pagePadding(context), 18, pagePadding(context), 10),
          child: Text(_label(source),
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        ),
        // A sideways rail on a phone leaves the third card half off-screen, which
        // reads as broken rather than as "scroll for more". A wrapping grid shows
        // every chart at a glance and adapts to the width.
        LayoutBuilder(
          builder: (context, c) {
            final pad = pagePadding(context);
            final avail = c.maxWidth - pad * 2;
            const gap = 10.0;
            final cols = avail < 360
                ? 2
                : avail < 560
                    ? 3
                    : avail < 820
                        ? 4
                        : 6;
            final itemW = (avail - gap * (cols - 1)) / cols;
            return Padding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              child: Wrap(
                spacing: gap,
                runSpacing: 16,
                children: [
                  for (final t in items)
                    SizedBox(
                      width: itemW,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          CoverTile(
                            url: t.cover,
                            seed: t.name,
                            size: itemW,
                            onTap: () => openPlaylist(context,
                                source: t.source,
                                id: t.id,
                                name: t.name,
                                cover: t.cover,
                                isChart: true),
                          ),
                          const SizedBox(height: 7),
                          Text(t.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                  fontSize: 12.5, height: 1.3)),
                          if (t.updateFreq.isNotEmpty)
                            Text(t.updateFreq,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 10.5,
                                    height: 1.2,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withValues(alpha: 0.6))),
                        ],
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  String _label(String s) => switch (s) {
        'netease' => '网易云音乐',
        'qq' => 'QQ 音乐',
        'kugou' => '酷狗音乐',
        'kuwo' => '酷我音乐',
        'migu' => '咪咕音乐',
        _ => s,
      };
}
