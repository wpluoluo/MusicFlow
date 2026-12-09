import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/engine_client.dart';
import '../../core/models.dart';

class LocalMusicScreen extends StatefulWidget {
  const LocalMusicScreen({super.key, this.embedded = false});
  final bool embedded;
  @override
  State<LocalMusicScreen> createState() => _LocalMusicScreenState();
}

class _LocalMusicScreenState extends State<LocalMusicScreen> {
  List<LocalTrack> _tracks = [];
  bool _loading = true;
  String _dir = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final engine = context.read<EngineClient>();
      final info = await engine.engineSettings();
      final tracks = await engine.localTracks();
      if (!mounted) return;
      setState(() {
        _dir = (info['downloadDir'] ?? '').toString();
        _tracks = tracks;
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _tracks.fold<int>(0, (a, t) => a + t.size);
    final body = Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('${_tracks.length} 个文件 · ${(total / 1048576).toStringAsFixed(1)} MB',
                          style: const TextStyle(fontSize: 12.5)),
                      const SizedBox(height: 3),
                      Text(_dir,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11, color: Colors.white.withValues(alpha: 0.35))),
                    ],
                  ),
                ),
                IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded, size: 20)),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _tracks.isEmpty
                    ? const Center(
                        child: Text('还没有下载任何歌曲', style: TextStyle(color: Colors.white38)))
                    : ListView.builder(
                        padding: EdgeInsets.only(
                            bottom: MediaQuery.paddingOf(context).bottom),
                        itemCount: _tracks.length,
                        itemBuilder: (context, i) {
                          final t = _tracks[i];
                          return ListTile(
                            leading: Container(
                              width: 42,
                              height: 42,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.06),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(Icons.audiotrack_rounded, size: 20),
                            ),
                            title: Text(t.filename,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13.5)),
                            subtitle: Text(t.sizeText, style: const TextStyle(fontSize: 11)),
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline_rounded, size: 19),
                              onPressed: () async {
                                final ok = await showDialog<bool>(
                                  context: context,
                                  builder: (d) => AlertDialog(
                                    title: const Text('删除文件'),
                                    content: Text('确定删除「${t.filename}」？'),
                                    actions: [
                                      TextButton(
                                          onPressed: () => Navigator.of(d).pop(false),
                                          child: const Text('取消')),
                                      FilledButton(
                                          onPressed: () => Navigator.of(d).pop(true),
                                          child: const Text('删除')),
                                    ],
                                  ),
                                );
                                if (ok == true && context.mounted) {
                                  await context.read<EngineClient>().deleteLocal(t.path);
                                  if (context.mounted) _load();
                                }
                              },
                            ),
                          );
                        },
                      ),
          ),
        ],
      );

    if (widget.embedded) return body;
    return Scaffold(appBar: AppBar(title: const Text('本地下载')), body: body);
  }
}
