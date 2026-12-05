import 'package:livekitapp/core/theme/app_theme.dart';
import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:livekitapp/common/utils/fade_page_route.dart';
import 'package:livekitapp/common/widgets/app_filter_chip.dart';
import 'package:livekitapp/common/widgets/app_search_bar.dart';
import 'package:livekitapp/common/widgets/avatar_image.dart';
import 'package:livekitapp/common/widgets/pill_message.dart';
import 'package:livekitapp/core/network/chat_socket_service.dart';
import 'package:livekitapp/core/network/local_storage.dart' as ls;
import 'package:livekitapp/core/network/home_cache.dart';
import 'package:livekitapp/core/network/presence_cache.dart';
import 'package:livekitapp/core/network/user_data_cache.dart';
import 'package:livekitapp/user/repository/user_repository.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/user/screens/calls/chat_history_screen.dart';
import 'package:livekitapp/user/screens/listener_profile_view_screen.dart';
import 'package:livekitapp/common/services/active_call_manager.dart';
import 'package:livekitapp/user/screens/auth/user_login_screen.dart';
import 'package:livekitapp/user/screens/user_settings_screen.dart';
import 'package:livekitapp/user/widgets/status_viewer_screen.dart';
import 'package:livekitapp/user/screens/upgrade_screen.dart';
import 'package:livekitapp/common/utils/data_diff.dart';
import 'package:livekitapp/common/utils/friendly_error.dart';


class _CoinBalanceChip extends StatelessWidget {
  final int coins;
  final bool showLabel;

  const _CoinBalanceChip({required this.coins, this.showLabel = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: context.c.overlay,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.monetization_on, color: Colors.amber, size: 16),
          const SizedBox(width: 6),
          Text(
            showLabel ? '$coins Coins' : '$coins',
            style: TextStyle(
              color: context.c.text,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ThreadMeta {
  final bool pinned;
  final bool archived;
  final int unread;
  const _ThreadMeta({
    required this.pinned,
    required this.archived,
    required this.unread,
  });
}

class UserHomeScreen extends StatefulWidget {
  const UserHomeScreen({super.key});

  @override
  State<UserHomeScreen> createState() => UserHomeScreenState();
}

class UserHomeScreenState extends State<UserHomeScreen>
    with WidgetsBindingObserver {
  String _profileName = '';
  String? _profilePhotoUrl;
  int _profileCoins = 0;
  final _repository = UserRepository();
  final _localStorage = LocalStorage();
  bool _loading = true;
  String? _error;
  StreamSubscription? _socketSub;
  List<Map<String, dynamic>> _listeners = const [];

  List<Map<String, dynamic>> _ordered = const [];

  int? _callingListenerId; // tracks in-flight call to prevent double-tap
  bool _videoCallEnabled = true;
  bool _videoCallDisabledByAdmin = false;

  Timer? _pollTimer;
  Timer? _searchDebounce;
  String _homeFilter = 'all';
  String _search = '';
  Map<int, _ThreadMeta> _threadMeta = const {};

  bool _visible = true;
  ValueListenable<TickerModeData>? _tickerMode;
  bool _foregrounded = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    UserDataCache().followVersion.addListener(_onFollowChanged);
    _loadFromCache();
    _load();
    _loadThreadMeta();
    _initSocket();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final notifier = TickerMode.getValuesNotifier(context);
    if (identical(notifier, _tickerMode)) return;
    _tickerMode?.removeListener(_onVisibilityChanged);
    _tickerMode = notifier;
    notifier.addListener(_onVisibilityChanged);
    _onVisibilityChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foregrounded = state == AppLifecycleState.resumed;
    if (foregrounded == _foregrounded) return;
    _foregrounded = foregrounded;
    _syncTimers();
  }

  void _onVisibilityChanged() {
    final visible = _tickerMode?.value.enabled ?? true;
    if (visible == _visible) return;
    _visible = visible;
    _syncTimers();
  }

  bool get _active => _visible && _foregrounded;

  void _syncTimers() {
    if (!_active) {
      _pollTimer?.cancel();
      _pollTimer = null;
      return;
    }
    _pollTimer ??= Timer.periodic(const Duration(minutes: 2), (_) {
      _load(silent: true);
    });
  }

  Future<void> _loadFromCache() async {
    final cachedListeners = await HomeCache().getJson('user_home_listeners');
    final cachedProfile = await HomeCache().getJson('user_home_profile');
    if (!mounted) return;
    setState(() {
      if (cachedListeners is List) {
        _setListeners(cachedListeners.cast<Map<String, dynamic>>());
      }
      if (cachedProfile is Map) {
        _profileName = cachedProfile['name'] ?? '';
        _profilePhotoUrl = cachedProfile['photo_url'];
        _profileCoins = cachedProfile['coins'] ?? 0;
        _videoCallEnabled = cachedProfile['video_call_enabled'] ?? true;
        _videoCallDisabledByAdmin =
            cachedProfile['video_call_disabled_by_admin'] ?? false;
      }
      if (_listeners.isNotEmpty) _loading = false;
    });
  }

  void _setListeners(List<Map<String, dynamic>> listeners) {
    _listeners = listeners;
    _reorder();
  }

  /// Time of the most recent call this user placed to [listener], or null when
  /// they have never called them. Mirrors `last_interacted_at` from the
  /// `/user/listeners` payload.
  static DateTime? _lastInteractedAt(Map<String, dynamic> listener) {
    final raw = listener['last_interacted_at'];
    return raw is String ? DateTime.tryParse(raw) : null;
  }

  /// Orders the catalogue the same way the backend does, so a presence change
  /// pushed over the socket re-sorts the list without waiting for a refetch:
  ///
  ///  1. listeners the user has called before, online ones first
  ///  2. everyone else, online ones first
  ///
  /// Previous contacts therefore stay above strangers even while offline. A
  /// first-time user has no contacts, so this collapses to plain online-first.
  /// The sort is stable, so listeners that tie keep the server's order
  /// (most recent call first, then by id).
  void _reorder() {
    final ordered = List<Map<String, dynamic>>.of(_listeners);
    mergeSort<Map<String, dynamic>>(
      ordered,
      compare: (a, b) {
        final aInteracted = _lastInteractedAt(a) != null;
        final bInteracted = _lastInteractedAt(b) != null;
        if (aInteracted != bInteracted) return aInteracted ? -1 : 1;
        final aOnline = a['presence_online'] == true;
        final bOnline = b['presence_online'] == true;
        if (aOnline != bOnline) return aOnline ? -1 : 1;
        return 0;
      },
    );
    _ordered = ordered;
  }

  List<Map<String, dynamic>> _shownListeners() {
    final query = _search.trim().toLowerCase();
    return _ordered.where((l) {
      final id = l['id'];
      final meta = id is int ? _threadMeta[id] : null;
      if (_homeFilter == 'all') {
        if (!_isFollowing(l)) return false;
        if (id is int && UserDataCache().isHiddenFromAll(id)) return false;
      } else if (_homeFilter == 'favorites') {
        final pinned = (id is int ? UserDataCache().pinnedOverride(id) : null) ??
            meta?.pinned ??
            false;
        if (!pinned || (meta?.archived ?? false)) return false;
      } else if (_homeFilter == 'unread') {
        if (meta == null || meta.unread == 0 || meta.archived) return false;
      }
      if (query.isEmpty) return true;
      return '${l['name'] ?? ''}'.toLowerCase().contains(query);
    }).toList();
  }

  bool _isFollowing(Map<String, dynamic> listener) {
    final id = listener['id'];
    final override = id is int ? UserDataCache().followOverride(id) : null;
    return override ?? (listener['is_following'] == true);
  }

  void _onFollowChanged() {
    if (!mounted) return;
    for (final l in _listeners) {
      final id = l['id'];
      final o = id is int ? UserDataCache().followOverride(id) : null;
      if (o != null) l['is_following'] = o;
    }
    unawaited(HomeCache().setJson('user_home_listeners', _listeners));
    setState(() {});
  }

  void _selectHomeFilter(String filter) {
    if (_homeFilter == filter) return;
    setState(() => _homeFilter = filter);
    if (filter == 'favorites' || filter == 'unread') _loadThreadMeta();
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted || _search == value) return;
      setState(() => _search = value);
    });
  }

  Future<void> _loadThreadMeta() async {
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      final threads = await _repository.getChatThreads(token);
      if (!mounted) return;
      final meta = <int, _ThreadMeta>{};
      for (final t in threads) {
        final id = t['listener_id'];
        if (id is! int) continue;
        final unread = t['unread_count'];
        meta[id] = _ThreadMeta(
          pinned: t['is_pinned'] == true,
          archived: t['is_archived'] == true,
          unread: unread is num ? unread.toInt() : 0,
        );
      }
      setState(() => _threadMeta = meta);
    } catch (_) {}
  }

  Future<void> _initSocket() async {
    final token = await _localStorage.getToken();
    if (token == null) return;
    ChatSocketService().connect(token, 'user');
    _socketSub = ChatSocketService().stream.listen(_onSocketEvent);
  }

  void _onSocketEvent(Map<String, dynamic> data) {
    if (!mounted) return;
    final type = data['type'];
    if (type == 'socket_connected') {
      _load(silent: true);
      _loadThreadMeta();
      return;
    }
    if (type == 'chat_message' || type == 'read_receipt') {
      _loadThreadMeta();
      return;
    }
    if (type == 'listener_online' || type == 'listener_offline') {
      final listenerId = data['listener_id'];
      if (listenerId == null) return;
      final online = type == 'listener_online';
      if (listenerId is int) {
        PresenceCache().setListenerOnline(listenerId, online);
      }
      final idx = _listeners.indexWhere((l) => l['id'] == listenerId);
      if (idx == -1) return;
      if (_listeners[idx]['is_online'] == online &&
          _listeners[idx]['presence_online'] == online) {
        return;
      }
      setState(() {
        _listeners[idx]['is_online'] = online;
        _listeners[idx]['presence_online'] = online;
        _reorder();
      });
    } else if (type == 'listener_presence') {
      final listenerId = data['listener_id'];
      if (listenerId == null) return;
      final presenceOnline = data['presence_online'] == true;
      if (listenerId is int) {
        PresenceCache().setListenerOnline(listenerId, presenceOnline);
      }
      final idx = _listeners.indexWhere((l) => l['id'] == listenerId);
      if (idx == -1) return;
      if (_listeners[idx]['presence_online'] == presenceOnline) return;
      setState(() {
        _listeners[idx]['presence_online'] = presenceOnline;
        _reorder();
      });
    } else if (type == 'listener_call_status') {
      // A listener just accepted or ended a call — flip their card between
      // "In call" and their normal online/offline status.
      final listenerId = data['listener_id'];
      if (listenerId == null) return;
      final inCall = data['is_in_call'] == true;
      final idx = _listeners.indexWhere((l) => l['id'] == listenerId);
      if (idx == -1) return;
      if (_listeners[idx]['is_in_call'] == inCall) return;
      setState(() {
        _listeners[idx]['is_in_call'] = inCall;
      });
    } else if (type == 'listener_rating_updated') {
      final listenerId = data['listener_id'];
      if (listenerId == null) return;
      final idx = _listeners.indexWhere((l) => l['id'] == listenerId);
      if (idx == -1) return;
      setState(() {
        _listeners[idx]['avg_rating'] = data['avg_rating'];
        _listeners[idx]['rating_count'] = data['rating_count'];
      });
    } else if (type == 'listener_video_call_changed') {
      final listenerId = data['listener_id'];
      if (listenerId == null) return;
      final idx = _listeners.indexWhere((l) => l['id'] == listenerId);
      if (idx == -1) return;
      final enabled = data['video_call_enabled'] != false;
      if (_listeners[idx]['video_call_enabled'] == enabled) return;
      setState(() {
        _listeners[idx]['video_call_enabled'] = enabled;
      });
    } else if (type == 'coins_updated') {
      final coins = data['coins'];
      if (coins is! int || coins == _profileCoins) return;
      UserDataCache().updateCoins(coins);
      setState(() => _profileCoins = coins);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    UserDataCache().followVersion.removeListener(_onFollowChanged);
    _tickerMode?.removeListener(_onVisibilityChanged);
    _socketSub?.cancel();
    _pollTimer?.cancel();
    _searchDebounce?.cancel();
    super.dispose();
  }

  /// Silently reloads listeners and the user's own profile flags (including
  /// the video-call enabled/admin-disabled state) without showing the full
  /// loading spinner. Called by the bottom nav whenever the Home tab is
  /// (re)selected, so toggling video calls in Settings reflects immediately.
  Future<void> refresh() => _load(silent: true);

  Future<void> _pullToRefresh() async {
    ChatSocketService().ensureConnected();
    if (_socketSub == null) await _initSocket();
    await _load(forceRefresh: true);
  }

  int _loadRequestId = 0;

  Future<void> _load({bool silent = false, bool forceRefresh = false}) async {
    final requestId = ++_loadRequestId;
    final isFirstLoad = _listeners.isEmpty;
    if (!silent && isFirstLoad) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      final listeners = await _repository.getListeners(
        token,
        forceRefresh: forceRefresh,
      );
      final me = await _repository.getMe(token);
      if (requestId != _loadRequestId || !mounted) return;
      final newName = me['name'] ?? '';
      final newPhoto = me['photo_url'];
      final newCoins = me['coins'] ?? 0;
      final newVideoCallEnabled = me['video_call_enabled'] ?? true;
      final newVideoCallDisabledByAdmin =
          me['video_call_disabled_by_admin'] ?? false;
      if (me['gender_preference'] == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _askGenderPreference(token);
        });
      }
      final changed =
          dataChanged(_listeners, listeners) ||
          _profileName != newName ||
          _profilePhotoUrl != newPhoto ||
          _profileCoins != newCoins ||
          _videoCallEnabled != newVideoCallEnabled ||
          _videoCallDisabledByAdmin != newVideoCallDisabledByAdmin;
      if (changed) {
        setState(() {
          _setListeners(listeners);
          _profileName = newName;
          _profilePhotoUrl = newPhoto;
          _profileCoins = newCoins;
          _videoCallEnabled = newVideoCallEnabled;
          _videoCallDisabledByAdmin = newVideoCallDisabledByAdmin;
          _loading = false;
          _error = null;
        });
        HomeCache().setJson('user_home_listeners', listeners);
        HomeCache().setJson('user_home_profile', {
          'name': newName,
          'photo_url': newPhoto,
          'coins': newCoins,
          'video_call_enabled': newVideoCallEnabled,
          'video_call_disabled_by_admin': newVideoCallDisabledByAdmin,
        });
      } else if (_loading || _error != null) {
        setState(() {
          _loading = false;
          _error = null;
        });
      }
    } catch (e) {
      if (requestId != _loadRequestId || !mounted) return;
      setState(() {
        _loading = false;
        _error = friendlyError(e);
      });
    }
  }

  bool _askingGender = false;

  Future<void> _askGenderPreference(String token) async {
    if (_askingGender) return;
    _askingGender = true;
    try {
      while (mounted) {
        final choice = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => PopScope(
            canPop: false,
            child: AlertDialog(
              backgroundColor: ctx.c.card,
              title: Text(
                'Select your preference',
                style: TextStyle(color: ctx.c.text, fontWeight: FontWeight.w700),
              ),
              content: Text(
                'Who would you like to talk to?',
                style: TextStyle(color: ctx.c.textSecondary),
              ),
              actionsAlignment: MainAxisAlignment.center,
              actionsOverflowAlignment: OverflowBarAlignment.center,
              actionsOverflowButtonSpacing: 8,
              actions: [
                SizedBox(
                  width: 110,
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(ctx).pop('male'),
                    child: const Text('Men'),
                  ),
                ),
                SizedBox(
                  width: 110,
                  child: ElevatedButton(
                    onPressed: () => Navigator.of(ctx).pop('female'),
                    child: const Text('Women'),
                  ),
                ),
              ],
            ),
          ),
        );
        if (choice == null || !mounted) return;
        try {
          await _repository.setGenderPreference(token, choice);
          HomeCache().setJson('user_home_listeners', []);
          if (mounted) {
            setState(() => _listeners = []);
            await _load(forceRefresh: true);
          }
          return;
        } catch (e) {
          if (mounted) {
            PillMessage.show(context, friendlyError(e), bottomOffset: 78);
          }
        }
      }
    } finally {
      _askingGender = false;
    }
  }

  Future<void> _callListener(int listenerId, {bool video = false}) async {
    if (_callingListenerId != null) return;
    if (ActiveCallManager.instance.hasActiveCall) {
      PillMessage.show(context, 'You are already on a call', bottomOffset: 78);
      return;
    }
    setState(() => _callingListenerId = listenerId);
    try {
      final token = await _localStorage.getToken();
      final result = await _repository.initiateCall(
        token!,
        listenerId,
        callType: video ? 'video' : 'audio',
      );
      if (!mounted) return;
      final listener = _listeners.firstWhere(
        (l) => l['id'] == listenerId,
        orElse: () => {'name': 'Listener'},
      );
      ActiveCallManager.instance.start(
        ActiveCallInfo(
          role: ActiveCallRole.user,
          callId: result['call_id'],
          otherPartyName: listener['name'] ?? 'Listener',
          otherPartyPhotoUrl: listener['photo_url'],
          isVideo: video,
          listenerId: listenerId,
        ),
      );
    } on InsufficientCoinsException {
      if (mounted) {
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const UpgradeScreen()));
      }
    } catch (e) {
      if (mounted) {
        PillMessage.showError(
          context,
          friendlyError(e),
          bottomOffset: 78,
        );
      }
    } finally {
      if (mounted) setState(() => _callingListenerId = null);
    }
  }

  void _showVideoDisabledByAdmin() {
    PillMessage.show(
      context,
      'Admin has disabled video calls for your account',
      bottomOffset: 78,
    );
  }

  void _showListenerVideoDisabled() {
    PillMessage.show(
      context,
      'This listener has their video call disabled',
      bottomOffset: 78,
    );
  }

  void _openChat(Map<String, dynamic> listener) {
    Navigator.of(context).push(
      slideRoute(
        ChatHistoryScreen(
          listenerId: listener['id'],
          listenerName: listener['name'],
          listenerPhotoUrl: listener['photo_url'],
        ),
      ),
    );
  }

  void _openListenerProfile(Map<String, dynamic> listener) {
    Navigator.of(
      context,
    ).push(slideRoute(ListenerProfileViewScreen(listenerId: listener['id'])));
  }

  bool _openingStatus = false;

  Future<void> _openListenerStatus(Map<String, dynamic> listener) async {
    final id = listener['id'];
    if (id is! int || _openingStatus) return;
    _openingStatus = true;
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      final all = await _repository.getListenerStatuses(token, id);
      final unseen = all.where((s) => s['viewed'] != true).toList();
      if (!mounted) return;
      if (unseen.isEmpty) {
        listener['has_unseen_status'] = false;
        setState(() {});
        _openListenerProfile(listener);
        return;
      }
      final completed = await Navigator.of(context).push<bool>(
        fadeRoute(
          StatusViewerScreen(
            listenerName: '${listener['name'] ?? 'Listener'}',
            listenerPhotoUrl: listener['photo_url'] as String?,
            items: unseen,
            onViewed: (statusId) {
              unawaited(
                _repository
                    .markStatusViewed(token, statusId)
                    .catchError((_) {}),
              );
            },
          ),
        ),
      );
      if (!mounted) return;
      if (completed == true) {
        listener['has_unseen_status'] = false;
        setState(() {});
        unawaited(HomeCache().setJson('user_home_listeners', _listeners));
      } else {
        unawaited(_load(silent: true, forceRefresh: true));
      }
    } catch (_) {
      if (mounted) _openListenerProfile(listener);
    } finally {
      _openingStatus = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = 32 + MediaQuery.paddingOf(context).bottom + 90;
    return Scaffold(
      backgroundColor: context.c.bg,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
        child: RefreshIndicator(
          onRefresh: _pullToRefresh,
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(5, 8, 5, 0),
                sliver: SliverToBoxAdapter(child: _buildFeaturedHeader()),
              ),
              ..._buildFeaturedBody(bottomPadding),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildFeaturedBody(double bottomPadding) {
    final shown = _shownListeners();
    if (_loading ||
        (_error != null && _listeners.isEmpty) ||
        shown.isEmpty) {
      if (!_loading &&
          _error == null &&
          _homeFilter == 'all' &&
          _search.trim().isEmpty) {
        return [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 48),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.people_outline_rounded,
                      size: 56,
                      color: context.c.faint,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'No listeners followed',
                      style: TextStyle(
                        color: context.c.text,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Follow a listener from the Available section and they will show up here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.c.muted, fontSize: 13),
                    ),
                    const SizedBox(height: 20),
                    ElevatedButton(
                      onPressed: () => _selectHomeFilter('available'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.brand,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                      child: const Text('Add listeners'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ];
      }
      final String? message = _loading
          ? null
          : (_error != null && _listeners.isEmpty
                ? _error
                : 'No listeners available');
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 48),
            child: Center(
              child: message == null
                  ? const CircularProgressIndicator()
                  : Text(
                      message,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: context.c.muted),
                    ),
            ),
          ),
        ),
      ];
    }
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(5, 8, 5, bottomPadding),
        sliver: SliverList.separated(
          itemCount: shown.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, index) {
            final listener = shown[index];
            final card = _ListenerCard(
              key: ValueKey<Object?>(listener['id']),
              listener: listener,
              isCalling: _callingListenerId == listener['id'],
                  canAct: _callingListenerId == null &&
                  listener['is_online'] == true,
              videoCallEnabled: _videoCallEnabled,
              videoCallDisabledByAdmin: _videoCallDisabledByAdmin,
              onOpenChat: () => _openChat(listener),
              onOpenProfile: () => _openListenerProfile(listener),
              onOpenStatus: () => _openListenerStatus(listener),
              onAudioCall: () => _callListener(listener['id']),
              onVideoCall: () => _callListener(listener['id'], video: true),
              onVideoBlocked: _showVideoDisabledByAdmin,
              onListenerVideoBlocked: _showListenerVideoDisabled,
            );
            final id = listener['id'];
            if (_homeFilter != 'all' || id is! int) return card;
            return Dismissible(
              key: ValueKey<String>('hide_$id'),
              direction: DismissDirection.endToStart,
              background: const SizedBox.shrink(),
              secondaryBackground: Container(
                alignment: Alignment.centerRight,
                padding: const EdgeInsets.only(right: 20),
                decoration: BoxDecoration(
                  color: Colors.red,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(Icons.visibility_off_outlined, color: Colors.white),
              ),
              onDismissed: (_) => UserDataCache().hideFromAll(id),
              child: card,
            );
          },
        ),
      ),
    ];
  }

  Widget _buildProfileDrawer() {
    return Drawer(
      backgroundColor: Colors.transparent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [context.c.brandTint, context.c.bg],
          ),
        ),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    IconButton(
                      icon: Icon(Icons.close, color: context.c.text),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Container(
                width: 96,
                height: 96,
                alignment: Alignment.center,
                margin: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.brand, width: 2),
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.brand.withValues(alpha: 0.5),
                      blurRadius: 16,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                child: AvatarImage(
                  photoUrl: _profilePhotoUrl,
                  radius: 44,
                  iconSize: 44,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                _profileName.isEmpty ? 'User' : _profileName,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: context.c.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              Center(
                child: _CoinBalanceChip(coins: _profileCoins, showLabel: true),
              ),
              const SizedBox(height: 28),
              ListTile(
                leading: Icon(
                  Icons.person_outline,
                  color: context.c.textSecondary,
                ),
                title: Text(
                  'Profile',
                  style: TextStyle(color: context.c.text),
                ),
                onTap: () {
                  Navigator.of(context).pop();
                  Navigator.of(
                    context,
                  ).push(fadeRoute(const UserProfileScreen()));
                },
              ),
              ListTile(
                leading: Icon(
                  Icons.settings_outlined,
                  color: context.c.textSecondary,
                ),
                title: Text(
                  'Settings',
                  style: TextStyle(color: context.c.text),
                ),
                onTap: () => Navigator.of(context).pop(),
              ),
              ListTile(
                leading: Icon(Icons.logout, color: context.c.textSecondary),
                title: Text(
                  'Logout',
                  style: TextStyle(color: context.c.text),
                ),
                onTap: () async {
                  Navigator.of(context).pop();
                  ChatSocketService().disconnect();
                  await ls.LocalStorage().clear();
                  if (!mounted) return;
                  Navigator.of(context).pushReplacement(
                    MaterialPageRoute(builder: (_) => const UserLoginScreen()),
                  );
                },
              ),
              const Spacer(),
            ],
          ),
        ),
      ),
    );
  }
  Widget _buildFeaturedHeader() {
    var unreadTotal = 0;
    for (final meta in _threadMeta.values) {
      if (meta.archived) continue;
      unreadTotal += meta.unread;
    }
    final filters = <({String key, String label, IconData? icon, Color? iconColor, int? badge})>[
      (key: 'all', label: 'All', icon: null, iconColor: null, badge: null),
      (key: 'available', label: 'Available', icon: null, iconColor: null, badge: null),
      (key: 'favorites', label: 'Favourite', icon: Icons.star_border_rounded, iconColor: null, badge: null),
      (key: 'unread', label: 'Unread', icon: Icons.mail_outline_rounded, iconColor: null, badge: unreadTotal > 0 ? unreadTotal : null),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 15),
      child: Column(
        children: [
          AppSearchBar(
            hintText: 'Search chats, people or messages',
            pill: true,
            onChanged: _onSearchChanged,
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.zero,
              children: [
                for (final f in filters) ...[
                  AppFilterChip(
                    label: f.label,
                    selected: _homeFilter == f.key,
                    onTap: () => _selectHomeFilter(f.key),
                    activeColor: AppColors.brand,
                    icon: f.icon,
                    iconColor: f.iconColor,
                    badge: f.badge,
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ListenerCard extends StatelessWidget {
  final Map<String, dynamic> listener;
  final bool isCalling;
  final bool canAct;
  final bool videoCallEnabled;
  final bool videoCallDisabledByAdmin;
  final VoidCallback onOpenChat;
  final VoidCallback onOpenProfile;
  final VoidCallback onOpenStatus;
  final VoidCallback onAudioCall;
  final VoidCallback onVideoCall;
  final VoidCallback onVideoBlocked;
  final VoidCallback onListenerVideoBlocked;

  const _ListenerCard({
    super.key,
    required this.listener,
    required this.isCalling,
    required this.canAct,
    required this.videoCallEnabled,
    required this.videoCallDisabledByAdmin,
    required this.onOpenChat,
    required this.onOpenProfile,
    required this.onOpenStatus,
    required this.onAudioCall,
    required this.onVideoCall,
    required this.onVideoBlocked,
    required this.onListenerVideoBlocked,
  });

  @override
  Widget build(BuildContext context) {
    final bool isOnline = listener['presence_online'] == true;
    final bool isInCall = isOnline && listener['is_in_call'] == true;
    final tags = (listener['tags'] as List?) ?? const [];
    final bool hasStatus =
        listener['is_following'] == true &&
        listener['has_unseen_status'] == true;

    return RepaintBoundary(
      child: GestureDetector(
        onTap: onOpenChat,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: context.c.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: context.c.border),
          ),
          child: Row(
            children: [
              GestureDetector(
                onTap: hasStatus ? onOpenStatus : onOpenProfile,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    AvatarImage(
                      photoUrl: listener['photo_url'],
                      radius: 28,
                      iconSize: 24,
                    ),
                    if (hasStatus)
                      Positioned(
                        left: -4,
                        top: -4,
                        right: -4,
                        bottom: -4,
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _StatusRingPainter(
                              total: (listener['status_count'] as int?) ?? 1,
                              unseen:
                                  (listener['unseen_status_count'] as int?) ??
                                  1,
                              seenColor: context.c.faint,
                            ),
                          ),
                        ),
                      ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 13,
                        height: 13,
                        decoration: BoxDecoration(
                          color: isInCall
                              ? Colors.orange
                              : (isOnline
                                    ? AppColors.online
                                    : AppColors.offline),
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
              ),
              const SizedBox(width: 12),
              Expanded(child: _details(context, isOnline, isInCall, tags)),

            ],
          ),
        ),
      ),
    );
  }

  Widget _details(BuildContext context, bool isOnline, bool isInCall, List<dynamic> tags) {
    final occupation = listener['occupation'] as String?;
    final rating = listener['avg_rating'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          listener['name'] ?? 'Listener',
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: context.c.text,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        if (occupation != null && occupation.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            occupation,
            style: TextStyle(fontSize: 12, color: context.c.muted),
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: 4),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(
              isInCall ? 'In call' : (isOnline ? 'Online now' : 'Offline'),
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: isInCall
                    ? Colors.orange
                    : (isOnline ? AppColors.online : context.c.muted),
              ),
            ),
            if (rating != null)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.star, color: Colors.amber, size: 14),
                  const SizedBox(width: 2),
                  Text(
                    '$rating',
                    style: const TextStyle(fontSize: 13, color: Colors.amber),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _videoButton(BuildContext context) {
    if (isCalling) return const SizedBox(width: 40, height: 40);
    final bool listenerVideoEnabled = listener['video_call_enabled'] != false;
    final bool blocked = videoCallDisabledByAdmin || !listenerVideoEnabled;
    return InkWell(
      onTap: !canAct
          ? null
          : (videoCallDisabledByAdmin
                ? onVideoBlocked
                : (!listenerVideoEnabled
                      ? onListenerVideoBlocked
                      : onVideoCall)),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: (blocked || !canAct)
              ? const Color(0xFF7CC796)
              : AppColors.brand.withValues(alpha: 0.85),
          shape: BoxShape.circle,
        ),
        child: Icon(
          Icons.videocam,
          color: Colors.white,
          size: 18,
        ),
      ),
    );
  }

  Widget _audioButton(BuildContext context) {
    if (isCalling) {
      return const SizedBox(
        width: 40,
        height: 40,
        child: Padding(
          padding: EdgeInsets.all(8),
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: AppColors.brand,
          ),
        ),
      );
    }
    return InkWell(
      onTap: canAct ? onAudioCall : null,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: canAct
              ? AppColors.brand
              : const Color(0xFF7CC796),
          shape: BoxShape.circle,
        ),
        child: Icon(Icons.call, color: Colors.white, size: 18),
      ),
    );
  }
}

class _CyclingTagsRow extends StatefulWidget {
  final List<dynamic> tags;

  const _CyclingTagsRow({required this.tags});

  @override
  State<_CyclingTagsRow> createState() => _CyclingTagsRowState();
}

class _CyclingTagsRowState extends State<_CyclingTagsRow> {
  static const _pageSize = 2;
  Timer? _timer;
  int _page = 0;

  int get _pageCount => (widget.tags.length / _pageSize).ceil();

  @override
  void initState() {
    super.initState();
    _maybeStartTimer();
  }

  @override
  void didUpdateWidget(covariant _CyclingTagsRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tags != widget.tags) {
      _page = 0;
      _timer?.cancel();
      _maybeStartTimer();
    }
  }

  void _maybeStartTimer() {
    if (_pageCount <= 1) return;
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      if (!mounted) return;
      setState(() => _page = (_page + 1) % _pageCount);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final start = _page * _pageSize;
    final visible = widget.tags.skip(start).take(_pageSize);
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final tag in visible)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: AppColors.brand.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '$tag',
              style: TextStyle(color: context.c.textSecondary, fontSize: 11),
            ),
          ),
      ],
    );
  }
}

class _StatusRingPainter extends CustomPainter {
  final int total;
  final int unseen;
  final Color seenColor;

  const _StatusRingPainter({
    required this.total,
    required this.unseen,
    required this.seenColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 2.5;
    final count = total < 1 ? 1 : total;
    final unseenCount = unseen.clamp(0, count);
    final rect = Rect.fromLTWH(
      strokeWidth / 2,
      strokeWidth / 2,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt;
    if (count == 1) {
      paint.color = AppColors.online;
      canvas.drawArc(rect, 0, 2 * pi, false, paint);
      return;
    }
    const fullCircle = 2 * pi;
    final gap = count > 12 ? 0.05 : 0.09;
    final sweep = (fullCircle - count * gap) / count;
    final seenCount = count - unseenCount;
    for (var i = 0; i < count; i++) {
      paint.color = i < seenCount ? seenColor : AppColors.online;
      final start = -pi / 2 + gap / 2 + i * (sweep + gap);
      canvas.drawArc(rect, start, sweep, false, paint);
    }
  }

  @override
  bool shouldRepaint(_StatusRingPainter old) =>
      old.total != total || old.unseen != unseen || old.seenColor != seenColor;
}
