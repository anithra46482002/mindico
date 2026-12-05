import 'package:livekitapp/core/theme/app_theme.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:livekitapp/common/widgets/app_filter_chip.dart';
import 'package:livekitapp/common/widgets/app_search_bar.dart';
import 'package:livekitapp/common/services/avatar_cache.dart';
import 'package:livekitapp/common/utils/fade_page_route.dart';
import 'package:livekitapp/common/widgets/avatar_image.dart';
import 'package:livekitapp/core/constants/api_constants.dart';
import 'package:livekitapp/common/utils/data_diff.dart';
import 'package:livekitapp/core/network/chat_socket_service.dart';
import 'package:livekitapp/core/network/listener_data_cache.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/listener/repository/listener_repository.dart';
import 'package:livekitapp/listener/screens/user_profile_view_screen.dart';
import 'package:permission_handler/permission_handler.dart';

class ListenerHomeScreen extends StatefulWidget {
  final Future<void> Function()? onRefresh;

  const ListenerHomeScreen({super.key, this.onRefresh});

  @override
  State<ListenerHomeScreen> createState() => ListenerHomeScreenState();
}

class ListenerHomeScreenState extends State<ListenerHomeScreen>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  final _repository = ListenerRepository();
  final _localStorage = LocalStorage();
  final _socketService = ChatSocketService();
  StreamSubscription<Map<String, dynamic>>? _socketSub;
  String? _token;
  late List<Map<String, dynamic>> _users = _seedUsers();

  late List<Map<String, dynamic>> _visibleUsers = _sortedFiltered();

  late bool _loadingUsers = _users.isEmpty;
  bool _refreshInFlight = false;
  String _search = '';
  String _tab = 'all';
  Timer? _searchDebounce;
  final _searchFocusNode = FocusNode();

  @override
  bool get wantKeepAlive => true;

  static List<Map<String, dynamic>> _seedUsers() {
    final cached = ListenerDataCache().lastUsers;
    if (cached == null) return <Map<String, dynamic>>[];
    return cached.map((u) => Map<String, dynamic>.of(u)).toList();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _precacheAvatars(_users);
    _initStatus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _socketService.ensureConnected();
    _loadUsers();
  }

  Future<void> refresh() async {
    _socketService.ensureConnected();
    await _loadUsers();
  }

  Future<void> _initStatus() async {
    _token = await _localStorage.getToken();
    if (_token != null) {
      // Connect first: the socket handshake is what publishes presence, and the
      // server already announces the listener as online when their stored
      // availability switch is on. Echoing /me back through POST /status made the
      // app overwrite that switch with whatever transient value it just read.
      _socketService.connect(_token!, 'listener');
      _socketService.ensureConnected();
      _socketSub = _socketService.stream.listen(_handleSocketEvent);
      _loadUsers();
      _loadProfile();
    }
    await Permission.microphone.request();
  }

  void _handleSocketEvent(Map<String, dynamic> data) {
    if (!mounted) return;
    final type = data['type'];
    if (type == 'socket_connected') {
      _loadUsers();
      return;
    }
    if (type == 'chat_message') {
      final senderId = data['user_id'];
      if (senderId is int) {
        final i = _users.indexWhere((u) => u['id'] == senderId);
        if (i == -1) {
          _loadUsers();
        } else if (_users[i]['has_messaged'] != true) {
          setState(() {
            _users[i]['has_messaged'] = true;
            _recomputeVisible();
          });
        }
      }
      return;
    }
    if (type != 'user_online' && type != 'user_offline') return;
    final userId = data['user_id'];
    if (userId == null) return;
    final index = _users.indexWhere((u) => u['id'] == userId);
    if (index == -1) {
      if (type == 'user_online') _loadUsers();
      return;
    }
    final online = type == 'user_online';
    if (_users[index]['is_online'] == online) return;
    setState(() {
      _users[index]['is_online'] = online;
      _recomputeVisible();
    });
  }

  Future<void> _loadProfile() async {
    if (_token == null) return;
    try {
      await _repository.getMe(_token!);
    } catch (_) {}
  }

  List<Map<String, dynamic>> _sortedFiltered() {
    final query = _search.trim().toLowerCase();
    final inTab = _users.where((u) {
      return _tab == 'followers'
          ? u['is_follower'] == true
          : u['has_messaged'] == true;
    });
    final list = query.isEmpty
        ? inTab.toList()
        : inTab
              .where((u) => '${u['name'] ?? ''}'.toLowerCase().contains(query))
              .toList();
    list.sort((a, b) {
      final aOnline = a['is_online'] == true;
      final bOnline = b['is_online'] == true;
      if (aOnline == bOnline) return 0;
      return aOnline ? -1 : 1;
    });
    return list;
  }

  void _recomputeVisible() {
    _visibleUsers = _sortedFiltered();
  }

  void _selectTab(String tab) {
    if (_tab == tab) return;
    setState(() {
      _tab = tab;
      _recomputeVisible();
    });
  }

  void _precacheAvatars(List<Map<String, dynamic>> users) {
    if (users.isEmpty) return;
    AvatarCache.instance.precacheAll(
      users.map((u) => ApiConstants.resolveMediaUrl(u['photo_url'] as String?)),
    );
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted || _search == value) return;
      setState(() {
        _search = value;
        _recomputeVisible();
      });
    });
  }

  Future<void> _loadUsers() async {
    final token = _token ??= await _localStorage.getToken();
    if (token == null || _refreshInFlight) return;
    _refreshInFlight = true;
    try {
      final users = await _repository.getUsers(token, forceRefresh: true);
      if (mounted) {
        if (dataChanged(_users, users)) {
          setState(() {
            _users = users.map((u) => Map<String, dynamic>.of(u)).toList();
            _recomputeVisible();
            _loadingUsers = false;
          });
        } else if (_loadingUsers) {
          setState(() => _loadingUsers = false);
        }
      }
      _precacheAvatars(users);
    } catch (_) {
      if (mounted && _loadingUsers) setState(() => _loadingUsers = false);
    } finally {
      _refreshInFlight = false;
    }
  }

  Future<void> _onRefresh() async {
    _socketService.ensureConnected();
    await Future.wait([
      _loadUsers(),
      _loadProfile(),
      if (widget.onRefresh != null) widget.onRefresh!(),
    ]);
  }

  void unfocusSearch() {
    _searchFocusNode.unfocus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _searchDebounce?.cancel();
    _socketSub?.cancel();
    _searchFocusNode.dispose();
    super.dispose();
  }

  static const pink = AppColors.brand;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Scaffold(
      backgroundColor: context.c.bg,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => _searchFocusNode.unfocus(),
        child: RefreshIndicator(
          color: pink,
          backgroundColor: context.c.bg,
          onRefresh: _onRefresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(
              parent: BouncingScrollPhysics(),
            ),
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildSearchBar(),
                      const SizedBox(height: 12),
                      SizedBox(
                        height: 40,
                        child: ListView(
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.zero,
                          children: [
                            AppFilterChip(
                              label: 'All',
                              selected: _tab == 'all',
                              onTap: () => _selectTab('all'),
                              activeColor: AppColors.brand,
                            ),
                            const SizedBox(width: 8),
                            AppFilterChip(
                              label: 'Followers',
                              selected: _tab == 'followers',
                              onTap: () => _selectTab('followers'),
                              activeColor: AppColors.brand,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_loadingUsers || _visibleUsers.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 32),
                    child: Center(
                      child: _loadingUsers
                          ? const CircularProgressIndicator(color: pink)
                          : Text(
                              _search.trim().isNotEmpty
                                  ? 'No users found'
                                  : (_tab == 'followers'
                                        ? 'No followers yet'
                                        : 'No messages yet'),
                              style: TextStyle(color: context.c.muted),
                            ),
                    ),
                  ),
                )
              else
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    12,
                    20,
                    20 + 78 + MediaQuery.paddingOf(context).bottom,
                  ),
                  sliver: SliverList.separated(
                    itemCount: _visibleUsers.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final user = _visibleUsers[index];
                      return RepaintBoundary(
                        key: ValueKey<Object?>(user['id']),
                        child: _buildUserTile(user),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchBar() {
    return AppSearchBar(
      hintText: 'Search users...',
      focusNode: _searchFocusNode,
      onChanged: _onSearchChanged,
    );
  }

  /// Opens the tapped user's profile. The values already on the tile are
  /// handed over so the profile paints instantly instead of flashing empty.
  void _openUserProfile(Map<String, dynamic> user) {
    final id = user['id'];
    if (id is! int) return;
    Navigator.of(context).push(
      slideRoute(
        UserProfileViewScreen(
          userId: id,
          initialName: user['name'] as String?,
          initialPhotoUrl: user['photo_url'] as String?,
          initialIsOnline: user['is_online'] == true,
        ),
      ),
    );
  }

  Widget _buildUserTile(Map<String, dynamic> user) {
    final bool isOnline = user['is_online'] == true;
    return InkWell(
      onTap: () => _openUserProfile(user),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.c.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: context.c.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                AvatarImage(
                  photoUrl: user['photo_url'],
                  radius: 28,
                  iconSize: 28,
                ),
                Positioned(
                  right: -2,
                  bottom: -2,
                  child: Container(
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: isOnline
                          ? AppColors.online
                          : AppColors.offline,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: context.c.bg,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    user['name'] ?? 'User',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: context.c.text,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isOnline ? 'Online now' : 'Offline',
                    style: TextStyle(
                      fontSize: 13,
                      color: isOnline
                          ? AppColors.online
                          : context.c.muted,
                    ),
                  ),
                  if ((user['bio'] ?? '').toString().trim().isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      user['bio'],
                      style: TextStyle(
                        fontSize: 13,
                        color: context.c.muted,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right, color: context.c.faint, size: 20),
          ],
        ),
      ),
    );
  }
}
