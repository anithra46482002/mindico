import 'dart:io';

import 'package:flutter/material.dart';
import 'package:camera/camera.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:livekitapp/common/utils/friendly_error.dart';
import 'package:livekitapp/common/widgets/pill_message.dart';
import 'package:livekitapp/core/constants/api_constants.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/core/theme/app_theme.dart';
import 'package:livekitapp/listener/repository/listener_repository.dart';

class ListenerStatusScreen extends StatefulWidget {
  final bool embedded;

  const ListenerStatusScreen({super.key, this.embedded = false});

  @override
  State<ListenerStatusScreen> createState() => ListenerStatusScreenState();
}

class ListenerStatusScreenState extends State<ListenerStatusScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  Future<void> refresh() => _load();

  final _repository = ListenerRepository();
  final _localStorage = LocalStorage();
  List<Map<String, dynamic>> _statuses = const [];
  bool _loading = true;
  String? _error;
  int _uploadingTotal = 0;
  int _uploadingDone = 0;

  bool get _uploading => _uploadingTotal > 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      final statuses = await _repository.getMyStatuses(token);
      if (!mounted) return;
      setState(() {
        _statuses = statuses;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = friendlyError(e);
      });
    }
  }

  Future<void> _addStatus() async {
    if (_uploading) return;
    final approved = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => const _StatusCameraScreen(),
      ),
    );
    if (approved == null || approved.isEmpty || !mounted) return;
    await _uploadAll(approved);
  }
  Future<void> _uploadAll(List<String> paths) async {
    final token = await _localStorage.getToken();
    if (token == null) return;
    setState(() {
      _uploadingTotal = paths.length;
      _uploadingDone = 0;
    });
    String? failure;
    for (final path in paths) {
      try {
        await _repository.uploadStatus(token, path);
      } catch (e) {
        failure = friendlyError(e);
      }
      if (!mounted) return;
      setState(() => _uploadingDone++);
    }
    await _load();
    if (!mounted) return;
    setState(() {
      _uploadingTotal = 0;
      _uploadingDone = 0;
    });
    if (failure != null) {
      PillMessage.showError(context, failure);
    } else {
      PillMessage.showSuccess(context, 'Status added');
    }
  }

  Future<void> _deleteStatus(Map<String, dynamic> status) async {
    final id = status['id'];
    if (id is! int) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.c.card,
        title: Text('Delete status?', style: TextStyle(color: ctx.c.text)),
        content: Text(
          'This status will be removed for all your followers.',
          style: TextStyle(color: ctx.c.muted),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: ctx.c.muted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              'Delete',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      await _repository.deleteStatus(token, id);
      if (!mounted) return;
      setState(() => _statuses = _statuses.where((s) => s['id'] != id).toList());
    } catch (e) {
      if (mounted) PillMessage.showError(context, friendlyError(e));
    }
  }

  String _timeLeft(Map<String, dynamic> status) {
    final raw = status['expires_at'];
    final expires = raw is String ? DateTime.tryParse(raw) : null;
    if (expires == null) return '';
    final left = expires.difference(DateTime.now());
    if (left.isNegative) return 'Expired';
    if (left.inHours >= 1) return '${left.inHours}h left';
    return '${left.inMinutes.clamp(1, 59)}m left';
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: context.c.bg,
      appBar: widget.embedded
          ? null
          : AppBar(
        backgroundColor: context.c.bg,
        elevation: 0,
        scrolledUnderElevation: 0,
        iconTheme: IconThemeData(color: context.c.text),
        title: Text(
          'My Status',
          style: TextStyle(
            color: context.c.text,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      body: RefreshIndicator(
        color: AppColors.brand,
        backgroundColor: context.c.bg,
        onRefresh: _load,
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.brand),
      );
    }
    final bottom =
        MediaQuery.paddingOf(context).bottom + (widget.embedded ? 24 + 78 : 24);
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverToBoxAdapter(child: _buildHero()),
        SliverToBoxAdapter(child: _buildSectionHeader()),
        if (_error != null && _statuses.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(_error!, style: TextStyle(color: context.c.muted)),
            ),
          )
        else ...[
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
            sliver: SliverGrid(
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 3,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 9 / 16,
              ),
              delegate: SliverChildBuilderDelegate((context, index) {
                if (index == 0) return _buildAddTile();
                return _buildStatusTile(_statuses[index - 1]);
              }, childCount: _statuses.length + 1),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(24, 20, 24, bottom),
              child: _statuses.isEmpty
                  ? Text(
                      'No statuses yet. Tap the first card to share your first photo.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: context.c.muted,
                        fontSize: 13,
                        height: 1.4,
                      ),
                    )
                  : null,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildHero() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 22),
      padding: const EdgeInsets.fromLTRB(20, 20, 16, 20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.brand, AppColors.brandDark],
        ),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: AppColors.brand.withValues(alpha: 0.32),
            blurRadius: 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Share a moment',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Photos you add stay visible to your followers for 24 hours.',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.85),
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 16),
                Material(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(30),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(30),
                    onTap: _addStatus,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_uploading)
                            const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: AppColors.brandDark,
                              ),
                            )
                          else
                            const Icon(
                              Icons.add_photo_alternate_rounded,
                              size: 18,
                              color: AppColors.brandDark,
                            ),
                          const SizedBox(width: 8),
                          Text(
                            _uploading
                                ? 'Uploading $_uploadingDone/$_uploadingTotal'
                                : 'Add status',
                            style: const TextStyle(
                              color: AppColors.brandDark,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.18),
              shape: BoxShape.circle,
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.35),
                width: 1.5,
              ),
            ),
            child: const Icon(
              Icons.photo_camera_rounded,
              color: Colors.white,
              size: 30,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: Row(
        children: [
          Text(
            'Your statuses',
            style: TextStyle(
              color: context.c.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          if (_statuses.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: context.c.brandTint,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                '${_statuses.length} active',
                style: const TextStyle(
                  color: AppColors.brand,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildAddTile() {
    final progress =
        _uploadingTotal == 0 ? null : _uploadingDone / _uploadingTotal;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: _addStatus,
        child: Ink(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [context.c.brandTint, context.c.card],
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: AppColors.brand.withValues(alpha: 0.4),
              width: 1.5,
            ),
          ),
          child: Center(
            child: _uploading
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 34,
                        height: 34,
                        child: CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 3,
                          backgroundColor:
                              AppColors.brand.withValues(alpha: 0.15),
                          color: AppColors.brand,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        '$_uploadingDone/$_uploadingTotal',
                        style: TextStyle(
                          color: context.c.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [AppColors.brand, AppColors.brandDark],
                          ),
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: AppColors.brand.withValues(alpha: 0.35),
                              blurRadius: 12,
                              offset: const Offset(0, 5),
                            ),
                          ],
                        ),
                        child: const Icon(
                          Icons.add_rounded,
                          color: Colors.white,
                          size: 28,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Add status',
                        style: TextStyle(
                          color: context.c.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusTile(Map<String, dynamic> status) {
    final url = ApiConstants.resolveMediaUrl(status['image_url'] as String?);
    final views = status['view_count'] ?? 0;
    final timeLeft = _timeLeft(status);
    return GestureDetector(
      onTap: () => _openViewer(status),
      child: Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              url,
              fit: BoxFit.cover,
              loadingBuilder: (context, child, progress) {
                if (progress == null) return child;
                return Container(
                  color: context.c.card,
                  child: const Center(
                    child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: AppColors.brand,
                      ),
                    ),
                  ),
                );
              },
              errorBuilder: (_, _, _) => Container(
                color: context.c.card,
                child: Icon(
                  Icons.broken_image_outlined,
                  color: context.c.faint,
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 56,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.45),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(8, 26, 8, 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.visibility_rounded,
                            size: 12,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$views',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Spacer(),
                    if (timeLeft.isNotEmpty)
                      Text(
                        timeLeft,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: GestureDetector(
                onTap: () => _deleteStatus(status),
                child: Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.45),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.3),
                    ),
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
    );
  }

  void _openViewer(Map<String, dynamic> status) {
    final urls = _statuses
        .map((s) => ApiConstants.resolveMediaUrl(s['image_url'] as String?))
        .toList();
    final index = _statuses.indexOf(status);
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _StatusImageViewer(
          urls: urls,
          initialIndex: index < 0 ? 0 : index,
        ),
      ),
    );
  }
}


class _StatusPreviewScreen extends StatefulWidget {
  final List<String> initialPaths;

  const _StatusPreviewScreen({required this.initialPaths});

  @override
  State<_StatusPreviewScreen> createState() => _StatusPreviewScreenState();
}

class _StatusPreviewScreenState extends State<_StatusPreviewScreen> {
  late final List<String> _paths = List.of(widget.initialPaths);
  final _pageController = PageController();
  int _index = 0;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _addMore() async {
    final picked = await ImagePicker().pickMultiImage(
      imageQuality: 85,
      maxWidth: 1440,
    );
    if (picked.isEmpty || !mounted) return;
    setState(() => _paths.addAll(picked.map((f) => f.path)));
  }

  Future<void> _addFromCamera() async {
    final shot = await ImagePicker().pickImage(
      source: ImageSource.camera,
      imageQuality: 85,
      maxWidth: 1440,
    );
    if (shot == null || !mounted) return;
    setState(() => _paths.add(shot.path));
  }

  void _removeCurrent() {
    if (_paths.isEmpty) return;
    setState(() {
      _paths.removeAt(_index);
      if (_index >= _paths.length) _index = _paths.length - 1;
    });
    if (_paths.isEmpty) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            PageView.builder(
              controller: _pageController,
              itemCount: _paths.length,
              onPageChanged: (i) => setState(() => _index = i),
              itemBuilder: (_, i) => InteractiveViewer(
                child: Center(
                  child: Image.file(File(_paths[i]), fit: BoxFit.contain),
                ),
              ),
            ),
            Positioned(
              top: 4,
              left: 4,
              right: 4,
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const Spacer(),
                  if (_paths.length > 1)
                    Text(
                      '${_index + 1}/${_paths.length}',
                      style: const TextStyle(color: Colors.white),
                    ),
                  IconButton(
                    icon: const Icon(
                      Icons.delete_outline_rounded,
                      color: Colors.white,
                    ),
                    onPressed: _removeCurrent,
                  ),
                ],
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                color: Colors.black.withValues(alpha: 0.6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 56,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: _paths.length,
                        separatorBuilder: (_, _) => const SizedBox(width: 8),
                        itemBuilder: (_, i) => GestureDetector(
                          onTap: () => _pageController.animateToPage(
                            i,
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                          ),
                          child: Container(
                            width: 56,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(
                                color: i == _index
                                    ? AppColors.brand
                                    : Colors.transparent,
                                width: 2,
                              ),
                              image: DecorationImage(
                                image: FileImage(File(_paths[i])),
                                fit: BoxFit.cover,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(
                            Icons.photo_camera_rounded,
                            color: Colors.white,
                          ),
                          onPressed: _addFromCamera,
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.add_photo_alternate_rounded,
                            color: Colors.white,
                          ),
                          onPressed: _addMore,
                        ),
                        const Spacer(),
                        FloatingActionButton(
                          backgroundColor: AppColors.brand,
                          onPressed: () =>
                              Navigator.of(context).pop(List.of(_paths)),
                          child: const Icon(
                            Icons.send_rounded,
                            color: Colors.white,
                          ),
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
    );
  }
}


class _StatusCameraScreen extends StatefulWidget {
  const _StatusCameraScreen();

  @override
  State<_StatusCameraScreen> createState() => _StatusCameraScreenState();
}

class _StatusCameraScreenState extends State<_StatusCameraScreen>
    with WidgetsBindingObserver {
  List<CameraDescription> _cameras = const [];
  CameraController? _controller;
  int _cameraIndex = 0;
  FlashMode _flash = FlashMode.off;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      controller.dispose();
      _controller = null;
    } else if (state == AppLifecycleState.resumed) {
      _startCamera(_cameraIndex);
    }
  }

  Future<void> _initCamera() async {
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        if (mounted) setState(() => _error = 'No camera found on this device');
        return;
      }
      final back = _cameras.indexWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
      );
      await _startCamera(back >= 0 ? back : 0);
    } catch (e) {
      if (mounted) setState(() => _error = 'Camera permission is needed');
    }
  }

  Future<void> _startCamera(int index) async {
    final old = _controller;
    final controller = CameraController(
      _cameras[index],
      ResolutionPreset.high,
      enableAudio: false,
    );
    _controller = controller;
    try {
      await controller.initialize();
      await controller.setFlashMode(_flash);
      await old?.dispose();
      if (!mounted) return;
      setState(() {
        _cameraIndex = index;
        _error = null;
      });
    } on CameraException {
      if (mounted) setState(() => _error = 'Camera permission is needed');
    }
  }

  Future<void> _flip() async {
    if (_cameras.length < 2 || _busy) return;
    await _startCamera((_cameraIndex + 1) % _cameras.length);
  }

  Future<void> _toggleFlash() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = _flash == FlashMode.off ? FlashMode.torch : FlashMode.off;
    try {
      await controller.setFlashMode(next);
      if (mounted) setState(() => _flash = next);
    } catch (_) {}
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _busy) return;
    setState(() => _busy = true);
    try {
      final shot = await controller.takePicture();
      if (!mounted) return;
      await _openPreview([shot.path]);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openGallery() async {
    if (_busy) return;
    final picked = await ImagePicker().pickMultiImage(
      imageQuality: 85,
      maxWidth: 1440,
    );
    if (picked.isEmpty || !mounted) return;
    await _openPreview(picked.map((f) => f.path).toList());
  }

  Future<void> _openPreview(List<String> paths) async {
    final approved = await Navigator.of(context).push<List<String>>(
      MaterialPageRoute(
        builder: (_) => _StatusPreviewScreen(initialPaths: paths),
      ),
    );
    if (approved != null && approved.isNotEmpty && mounted) {
      Navigator.of(context).pop(approved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final ready = controller != null && controller.value.isInitialized;
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (ready)
            Center(child: CameraPreview(controller))
          else if (_error != null)
            Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white),
                    ),
                    const SizedBox(height: 12),
                    TextButton(
                      onPressed: openAppSettings,
                      child: const Text('Open settings'),
                    ),
                  ],
                ),
              ),
            )
          else
            const Center(
              child: CircularProgressIndicator(color: AppColors.brand),
            ),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Align(
                alignment: Alignment.topCenter,
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.close_rounded, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: Icon(
                        _flash == FlashMode.off
                            ? Icons.flash_off_rounded
                            : Icons.flash_on_rounded,
                        color: Colors.white,
                      ),
                      onPressed: _toggleFlash,
                    ),
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    SizedBox(
                      width: 56,
                      child: IconButton(
                        iconSize: 30,
                        icon: const Icon(
                          Icons.flip_camera_android_rounded,
                          color: Colors.white,
                        ),
                        onPressed: _flip,
                      ),
                    ),
                    GestureDetector(
                      onTap: _capture,
                      child: Container(
                        width: 78,
                        height: 78,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 5),
                        ),
                        child: Container(
                          margin: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(
                              alpha: _busy ? 0.4 : 0.9,
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 56,
                      child: IconButton(
                        iconSize: 30,
                        icon: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.2),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.photo_library_rounded,
                            color: Colors.white,
                            size: 24,
                          ),
                        ),
                        onPressed: _openGallery,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
class _StatusImageViewer extends StatefulWidget {
  final List<String> urls;
  final int initialIndex;

  const _StatusImageViewer({required this.urls, required this.initialIndex});

  @override
  State<_StatusImageViewer> createState() => _StatusImageViewerState();
}

class _StatusImageViewerState extends State<_StatusImageViewer> {
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: widget.urls.length > 1
            ? Text(
                '${_index + 1} / ${widget.urls.length}',
                style: const TextStyle(fontSize: 14),
              )
            : null,
      ),
      body: PageView.builder(
        controller: _controller,
        itemCount: widget.urls.length,
        onPageChanged: (i) => setState(() => _index = i),
        itemBuilder: (context, i) {
          return InteractiveViewer(
            minScale: 1,
            maxScale: 4,
            child: Center(
              child: Image.network(
                widget.urls[i],
                fit: BoxFit.contain,
                loadingBuilder: (context, child, progress) {
                  if (progress == null) return child;
                  return const Center(
                    child: CircularProgressIndicator(color: AppColors.brand),
                  );
                },
                errorBuilder: (_, _, _) => const Icon(
                  Icons.broken_image_outlined,
                  color: Colors.white54,
                  size: 48,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
