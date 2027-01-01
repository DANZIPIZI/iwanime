import 'package:get/get.dart';
import 'package:i_iwara/app/hanime/models/hanime_models.dart';
import 'package:i_iwara/app/hanime/services/hanime_network_service.dart';
import 'package:i_iwara/app/hanime/ui/widgets/hanime_video_card_widget.dart';
import 'package:i_iwara/app/ui/widgets/app_toast.dart';
import 'package:i_iwara/app/utils/tablet_layout_utils.dart';
import 'package:material_ui/material_ui.dart';

/// Hanime1 自带片单详情页
class HanimePlaylistDetailPage extends StatefulWidget {
  final String listCode;
  final String title;

  const HanimePlaylistDetailPage({
    super.key,
    required this.listCode,
    required this.title,
  });

  @override
  State<HanimePlaylistDetailPage> createState() =>
      _HanimePlaylistDetailPageState();
}

class _HanimePlaylistDetailPageState extends State<HanimePlaylistDetailPage> {
  final HanimeNetworkService _api = HanimeNetworkService.to;
  final List<HanimeVideoCard> _videos = [];
  String? _description;
  int _page = 1;
  int _maxPage = 1;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({int page = 1}) async {
    setState(() {
      _loading = page == 1;
      _error = null;
    });
    try {
      final res = await _api.fetchPlaylistVideos(widget.listCode, page: page);
      if (!mounted) return;
      setState(() {
        if (page == 1) _videos.clear();
        _videos.addAll(res.videos);
        _page = page;
        _maxPage = res.maxPage;
        _description = res.description ?? _description;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<void> _removeItem(HanimeVideoCard video) async {
    final itemId = video.playlistItemId;
    if (itemId == null || itemId.isEmpty) return;
    try {
      await _api.removePlaylistItem(itemId);
      if (mounted) {
        setState(() => _videos.removeWhere((v) => v.playlistItemId == itemId));
        showAppToast('已从片单移除', type: AppToastType.success);
      }
    } catch (e) {
      showAppToast('移除失败: $e', type: AppToastType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null && _videos.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_error!),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: () => _load(page: 1),
                  child: ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      if (_description?.isNotEmpty ?? false) ...[
                        Text(_description!),
                        const SizedBox(height: 12),
                      ],
                      if (_videos.isEmpty)
                        const Padding(
                          padding: EdgeInsets.only(top: 80),
                          child: Center(child: Text('该片单暂无视频')),
                        )
                      else
                        LayoutBuilder(
                          builder: (context, constraints) {
                            return Obx(() {
                              final crossAxisCount =
                                  TabletLayoutUtils.gridColumnCount(
                                    constraints.maxWidth,
                                  );
                              return GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                itemCount: _videos.length,
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: crossAxisCount,
                                      mainAxisSpacing: 10,
                                      crossAxisSpacing: 10,
                                      childAspectRatio: 0.92,
                                    ),
                                itemBuilder: (_, i) {
                                  final v = _videos[i];
                                  return HanimeVideoCardWidget(
                                    video: v,
                                    trailingAction: v.playlistItemId != null
                                        ? IconButton(
                                            icon: const Icon(
                                              Icons.delete_outline,
                                              size: 18,
                                            ),
                                            padding: EdgeInsets.zero,
                                            constraints: const BoxConstraints(),
                                            onPressed: () => _removeItem(v),
                                          )
                                        : null,
                                  );
                                },
                              );
                            });
                          },
                        ),
                      if (_page < _maxPage) ...[
                        const SizedBox(height: 16),
                        Center(
                          child: OutlinedButton(
                            onPressed: () => _load(page: _page + 1),
                            child: Text('加载下一页 ($_page/$_maxPage)'),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
    );
  }
}
