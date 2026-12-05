import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekitapp/common/widgets/avatar_image.dart';
import 'package:livekitapp/core/constants/api_constants.dart';

class StatusViewerScreen extends StatefulWidget {
  final String listenerName;
  final String? listenerPhotoUrl;
  final List<Map<String, dynamic>> items;
  final void Function(int statusId) onViewed;

  const StatusViewerScreen({
    super.key,
    required this.listenerName,
    required this.listenerPhotoUrl,
    required this.items,
    required this.onViewed,
  });

  @override
  State<StatusViewerScreen> createState() => _StatusViewerScreenState();
}

class _StatusViewerScreenState extends State<StatusViewerScreen>
    with SingleTickerProviderStateMixin {
  static const _itemDuration = Duration(seconds: 5);

  late final AnimationController _progress = AnimationController(
    vsync: this,
    duration: _itemDuration,
  )..addStatusListener(_onProgressStatus);

  int _index = 0;
  bool _imageReady = false;
  bool _paused = false;
  double _dragOffset = 0;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _reportViewed();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _progress.dispose();
    super.dispose();
  }

  void _reportViewed() {
    final id = widget.items[_index]['id'];
    if (id is int) widget.onViewed(id);
  }

  void _onProgressStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _next();
  }

  void _startProgress() {
    if (_paused || !_imageReady) return;
    _progress.forward();
  }

  void _goTo(int index) {
    _progress.stop();
    _progress.value = 0;
    setState(() {
      _index = index;
      _imageReady = false;
    });
    _reportViewed();
  }

  void _next() {
    if (_index >= widget.items.length - 1) {
      _close(true);
      return;
    }
    _goTo(_index + 1);
  }

  void _previous() {
    if (_index == 0) {
      _progress.value = 0;
      _startProgress();
      return;
    }
    _goTo(_index - 1);
  }

  void _close(bool completed) {
    if (!mounted) return;
    Navigator.of(context).pop(completed);
  }

  void _setPaused(bool paused) {
    if (_paused == paused) return;
    _paused = paused;
    if (paused) {
      _progress.stop();
    } else {
      _startProgress();
    }
  }

  void _onImageFrame() {
    if (_imageReady) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _imageReady) return;
      _imageReady = true;
      _startProgress();
    });
  }

  String _ageLabel(Map<String, dynamic> item) {
    final raw = item['created_at'];
    final created = raw is String ? DateTime.tryParse(raw) : null;
    if (created == null) return '';
    final diff = DateTime.now().difference(created);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    return '${diff.inHours}h ago';
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_index];
    final url = ApiConstants.resolveMediaUrl(item['image_url'] as String?);
    final size = MediaQuery.sizeOf(context);
    final opacity = (1 - (_dragOffset.abs() / 400)).clamp(0.4, 1.0);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close(false);
      },
      child: Scaffold(
        backgroundColor: Colors.black.withValues(alpha: opacity),
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            if (details.localPosition.dx < size.width / 3) {
              _previous();
            } else {
              _next();
            }
          },
          onLongPressStart: (_) => _setPaused(true),
          onLongPressEnd: (_) => _setPaused(false),
          onVerticalDragUpdate: (details) {
            setState(() => _dragOffset += details.delta.dy);
          },
          onVerticalDragEnd: (details) {
            if (_dragOffset.abs() > 120 ||
                (details.primaryVelocity ?? 0).abs() > 900) {
              _close(false);
            } else {
              setState(() => _dragOffset = 0);
            }
          },
          child: Transform.translate(
            offset: Offset(0, _dragOffset),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.network(
                  url,
                  key: ValueKey<Object?>(item['id']),
                  fit: BoxFit.contain,
                  gaplessPlayback: false,
                  frameBuilder: (context, child, frame, sync) {
                    if (frame != null) _onImageFrame();
                    return child;
                  },
                  loadingBuilder: (context, child, loading) {
                    if (loading == null) return child;
                    return const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    );
                  },
                  errorBuilder: (context, error, stack) => const Center(
                    child: Icon(
                      Icons.broken_image_outlined,
                      color: Colors.white54,
                      size: 48,
                    ),
                  ),
                ),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: Container(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      MediaQuery.paddingOf(context).top + 8,
                      12,
                      16,
                    ),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black54, Colors.transparent],
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            for (var i = 0; i < widget.items.length; i++) ...[
                              Expanded(child: _buildSegment(i)),
                              if (i != widget.items.length - 1)
                                const SizedBox(width: 4),
                            ],
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            AvatarImage(
                              photoUrl: widget.listenerPhotoUrl,
                              radius: 18,
                              iconSize: 18,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    widget.listenerName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  Text(
                                    _ageLabel(item),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              onPressed: () => _close(false),
                              icon: const Icon(Icons.close, color: Colors.white),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSegment(int i) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: SizedBox(
        height: 3,
        child: i < _index
            ? const ColoredBox(color: Colors.white)
            : i > _index
            ? const ColoredBox(color: Colors.white30)
            : AnimatedBuilder(
                animation: _progress,
                builder: (context, _) => LinearProgressIndicator(
                  value: _progress.value,
                  minHeight: 3,
                  backgroundColor: Colors.white30,
                  valueColor: const AlwaysStoppedAnimation<Color>(Colors.white),
                ),
              ),
      ),
    );
  }
}
