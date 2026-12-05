import 'package:livekitapp/core/theme/app_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekitapp/common/services/active_call_manager.dart';
import 'package:livekitapp/common/services/chat_notification_service.dart';
import 'package:livekitapp/common/widgets/avatar_image.dart';
import 'package:livekitapp/common/widgets/chat_composer.dart';
import 'package:livekitapp/common/widgets/chat_message_list.dart';
import 'package:livekitapp/common/widgets/pill_message.dart';
import 'package:livekitapp/common/widgets/typing_indicator.dart';
import 'package:livekitapp/common/utils/chat_message_merge.dart';
import 'package:livekitapp/core/network/chat_message_cache.dart';
import 'package:livekitapp/core/network/chat_socket_service.dart';
import 'package:livekitapp/core/network/chat_storage.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/core/network/presence_cache.dart';
import 'package:livekitapp/core/network/typing_cache.dart';
import 'package:livekitapp/core/network/user_data_cache.dart';
import 'package:livekitapp/common/services/voice_message_player.dart';
import 'package:livekitapp/core/network/voice_note_cache.dart';
import 'package:livekitapp/user/repository/user_repository.dart';
import 'package:livekitapp/user/screens/listener_profile_view_screen.dart';
import 'package:livekitapp/user/screens/upgrade_screen.dart';
import 'package:uuid/uuid.dart';
import 'package:livekitapp/common/utils/friendly_error.dart';

class ChatHistoryScreen extends StatefulWidget {
  final int listenerId;
  final String listenerName;
  final String? listenerPhotoUrl;
  final bool? initialListenerVideoCallEnabled;

  const ChatHistoryScreen({
    super.key,
    required this.listenerId,
    required this.listenerName,
    this.listenerPhotoUrl,
    this.initialListenerVideoCallEnabled,
  });

  @override
  State<ChatHistoryScreen> createState() => _ChatHistoryScreenState();
}

class _ChatHistoryScreenState extends State<ChatHistoryScreen>
    with WidgetsBindingObserver, RouteAware {
  static const _pink = AppColors.brand;
  static const _green = AppColors.online;

  static const _statusRank = <String, int>{
    'failed': 0,
    'sending': 0,
    'queued': 0,
    'sent': 1,
    'delivered': 2,
    'read': 3,
  };

  final _pendingReadIds = <int>{};
  final _pendingReadClientIds = <String>{};

  final _repository = UserRepository();
  final _localStorage = LocalStorage();
  final _chatStorage = ChatStorage();
  final _scrollController = ScrollController();

  late final ValueNotifier<List<Map<String, dynamic>>> _messages;
  late final ValueNotifier<bool> _favorite;
  late final ValueNotifier<bool> _videoCallAvailable;
  late final ValueNotifier<bool> _listenerVideoCallEnabled;
  final _listenerCallable = ValueNotifier<bool>(true);
  late final ValueNotifier<UnreadSnapshot> _unread;
  final _atBottom = ValueNotifier<bool>(true);

  String? _token;
  StreamSubscription? _socketSub;
  Timer? _typingSendTimer;
  DateTime? _lastTypingSentAt;
  bool _hasMoreOlder = true;
  bool _loadingOlder = false;
  bool _callingListener = false;
  bool _flushingPending = false;
  int _chatMessageCoinCost =
      UserDataCache().lastMe?['chat_message_coin_cost'] ?? 0;

  /// Identifies this conversation for the shared voice-note player.
  String get _chatKey => 'user:${widget.listenerId}';

  // Route callbacks decide whether the minimized voice-note bar is needed: it
  // is redundant while this chat is the visible route, and wanted as soon as
  // the user navigates away (back button included).
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) voiceChatRouteObserver.subscribe(this, route);
  }

  @override
  void didPush() => VoiceMessagePlayer.instance.setVisibleChat(_chatKey);

  @override
  void didPopNext() => VoiceMessagePlayer.instance.setVisibleChat(_chatKey);

  @override
  void didPushNext() {
    VoiceMessagePlayer.instance.clearVisibleChat(_chatKey);
    _stopTyping();
  }

  @override
  void didPop() {
    VoiceMessagePlayer.instance.clearVisibleChat(_chatKey);
    _stopTyping();
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _messages = ValueNotifier<List<Map<String, dynamic>>>(
      ChatMessageCache().messages(widget.listenerId),
    );
    _unread = ValueNotifier<UnreadSnapshot>(_computeUnread(_messages.value));
    final thread = UserDataCache().thread(widget.listenerId);
    _favorite = ValueNotifier<bool>(
      UserDataCache().pinnedOverride(widget.listenerId) ??
          thread['is_pinned'] == true,
    );
    final me = UserDataCache().lastMe;
    _videoCallAvailable = ValueNotifier<bool>(
      (me?['video_call_enabled'] ?? true) == true &&
          (me?['video_call_disabled_by_admin'] ?? false) != true,
    );
    _listenerVideoCallEnabled = ValueNotifier<bool>(
      widget.initialListenerVideoCallEnabled ?? true,
    );
    _scrollController.addListener(_onScroll);
    // Drops any stacked notification for this chat and keeps new messages from
    // notifying while the conversation is on screen.
    ChatNotificationService.instance.setVisibleConversation(widget.listenerId);
    _init();
  }

  @override
  void dispose() {
    _stopTyping();
    ChatNotificationService.instance.clearVisibleConversation(
      widget.listenerId,
    );
    voiceChatRouteObserver.unsubscribe(this);
    VoiceMessagePlayer.instance.clearVisibleChat(_chatKey);
    WidgetsBinding.instance.removeObserver(this);
    _socketSub?.cancel();
    _typingSendTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _messages.dispose();
    _favorite.dispose();
    _videoCallAvailable.dispose();
    _listenerVideoCallEnabled.dispose();
    _listenerCallable.dispose();
    _unread.dispose();
    _atBottom.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _stopTyping();
      _setPeerTyping(false);
      return;
    }
    _refreshMessages();
    _refreshProfile();
    _refreshThread();
  }

  Future<void> _init() async {
    _token = await _localStorage.getToken();
    final token = _token;
    if (token == null) return;
    if (_messages.value.isEmpty) {
      final cached = await _chatStorage.getMessages(widget.listenerId);
      if (!mounted) return;
      if (cached.isNotEmpty) _merge(cached.map((m) => m.toJson()).toList());
    }
    ChatSocketService().connect(token, 'user');
    _socketSub = ChatSocketService().stream.listen(_onSocketMessage);
    _markRead();
    await _refreshMessages();
    _refreshProfile();
    _refreshThread();
    _refreshPresence(force: true);
    _flushPending();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final atBottom = position.pixels <= 80;
    if (_atBottom.value != atBottom) _atBottom.value = atBottom;
    if (position.pixels >= position.maxScrollExtent - 200) _loadOlder();
  }

  void _setMessages(List<Map<String, dynamic>> next) {
    ChatMessageCache().save(widget.listenerId, next);
    _messages.value = next;
  }

  void _merge(List<Map<String, dynamic>> incoming) {
    if (incoming.isEmpty) return;
    _setMessages(mergeChatMessages(_messages.value, incoming));
    _applyReadMarkers();
  }

  void _patch(
    bool Function(Map<String, dynamic> message) test,
    void Function(Map<String, dynamic> message) apply,
  ) {
    final list = _messages.value;
    var changed = false;
    for (final message in list) {
      if (!test(message)) continue;
      apply(message);
      changed = true;
    }
    if (!changed) return;
    _setMessages(List<Map<String, dynamic>>.from(list));
  }

  void _patchStatus(
    bool Function(Map<String, dynamic> message) test,
    Object? status,
  ) {
    if (status is! String) return;
    final rank = _statusRank[status] ?? 0;
    _patch((m) => test(m) && rank > (_statusRank['${m['status']}'] ?? 0), (m) {
      m['status'] = status;
      if (status == 'read') m['is_read'] = true;
    });
  }

  void _rememberRead(List<int> ids, List<String> clientIds) {
    _pendingReadIds.addAll(ids);
    _pendingReadClientIds.addAll(clientIds.where((id) => id.isNotEmpty));
    while (_pendingReadIds.length > 300) {
      _pendingReadIds.remove(_pendingReadIds.first);
    }
    while (_pendingReadClientIds.length > 300) {
      _pendingReadClientIds.remove(_pendingReadClientIds.first);
    }
  }

  void _applyReadMarkers() {
    if (_pendingReadIds.isEmpty && _pendingReadClientIds.isEmpty) return;
    _patchStatus(
      (m) =>
          _pendingReadIds.contains(m['id']) ||
          _pendingReadClientIds.contains(m['client_id']),
      'read',
    );
  }

  void _removeMessage(String clientId) {
    final list = List<Map<String, dynamic>>.from(_messages.value)
      ..removeWhere((m) => m['client_id'] == clientId);
    _setMessages(list);
  }

  void _jumpToLatest() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels == 0) return;
    _scrollController.jumpTo(0);
  }

  Future<void> _refreshMessages() async {
    final token = _token;
    if (token == null) return;
    try {
      final fetched = await _repository.getChatMessages(
        token,
        widget.listenerId,
      );
      if (!mounted) return;
      _merge(fetched);
      await _chatStorage.saveMessages(
        widget.listenerId,
        fetched
            .map((m) => LocalChatMessage.fromJson(m, widget.listenerId))
            .toList(),
      );
      await _ackDelivered(fetched);
    } catch (_) {}
  }

  Future<void> _refreshProfile() async {
    final token = _token;
    if (token == null) return;
    try {
      final me = await _repository.getMe(token);
      if (!mounted) return;
      _chatMessageCoinCost = me['chat_message_coin_cost'] ?? 0;
      _videoCallAvailable.value =
          (me['video_call_enabled'] ?? true) == true &&
          (me['video_call_disabled_by_admin'] ?? false) != true;
    } catch (_) {}
  }

  Future<void> _refreshThread() async {
    final token = _token;
    if (token == null) return;
    try {
      final threads = await _repository.getChatThreads(token);
      if (!mounted) return;
      final thread = threads.firstWhere(
        (t) => t['listener_id'] == widget.listenerId,
        orElse: () => const {},
      );
      if (thread.isEmpty) return;
      final pinned = thread['is_pinned'] == true;
      UserDataCache().setThreadPinned(widget.listenerId, pinned);
      _favorite.value = pinned;
    } catch (_) {}
  }

  static final _presenceFetchedAt = <int, DateTime>{};
  static const _presenceTtl = Duration(seconds: 20);

  Future<void> _refreshPresence({bool force = false}) async {
    final token = _token;
    if (token == null) return;
    final lastFetch = _presenceFetchedAt[widget.listenerId];
    if (!force &&
        lastFetch != null &&
        DateTime.now().difference(lastFetch) < _presenceTtl) {
      return;
    }
    try {
      final profile = await _repository.getListenerProfile(
        token,
        widget.listenerId,
      );
      _presenceFetchedAt[widget.listenerId] = DateTime.now();
      PresenceCache().setListenerOnline(
        widget.listenerId,
        profile['presence_online'] == true,
      );
      _listenerCallable.value = profile['is_online'] == true;
      _listenerVideoCallEnabled.value = profile['video_call_enabled'] != false;
    } catch (_) {}
  }

  UnreadSnapshot _computeUnread(List<Map<String, dynamic>> messages) {
    var count = 0;
    String? boundaryKey;
    for (final message in messages.reversed) {
      if (message['sender_type'] == 'user') break;
      if (message['is_read'] == true) break;
      count++;
      boundaryKey = chatMessageKey(message);
    }
    return count == 0
        ? UnreadSnapshot.none
        : UnreadSnapshot(count: count, boundaryKey: boundaryKey);
  }

  Future<void> _markRead({int attempt = 0}) async {
    final token = _token;
    if (token == null) return;
    try {
      await _repository.markMessagesRead(token, widget.listenerId);
      _patch(
        (m) => m['sender_type'] != 'user' && m['is_read'] != true,
        (m) => m['is_read'] = true,
      );
    } catch (_) {
      if (!mounted || attempt >= 3) return;
      Future.delayed(Duration(seconds: 2 * (attempt + 1)), () {
        if (mounted) _markRead(attempt: attempt + 1);
      });
    }
  }

  Future<void> _ackDelivered(List<Map<String, dynamic>> messages) async {
    final token = _token;
    if (token == null) return;
    final ids = messages
        .where(
          (m) =>
              m['sender_type'] == 'listener' &&
              m['status'] == 'sent' &&
              m['id'] != null,
        )
        .map<int>((m) => m['id'] as int)
        .toList();
    if (ids.isEmpty) return;
    try {
      await _repository.markMessagesDelivered(token, ids);
      await _chatStorage.updateStatusByServerIds(ids, 'delivered');
    } catch (_) {}
  }

  Future<void> _loadOlder() async {
    final token = _token;
    if (_loadingOlder || !_hasMoreOlder || token == null) return;
    final oldestId = _messages.value
        .map((m) => m['id'])
        .whereType<int>()
        .fold<int?>(null, (min, id) => min == null || id < min ? id : min);
    if (oldestId == null) return;
    _loadingOlder = true;
    try {
      final cached = await _chatStorage.getBeforePage(
        widget.listenerId,
        oldestId,
      );
      if (cached.isNotEmpty) {
        if (!mounted) return;
        _merge(cached.map((m) => m.toJson()).toList());
        return;
      }
      final older = await _repository.getChatMessages(
        token,
        widget.listenerId,
        beforeId: oldestId,
      );
      if (older.isEmpty) {
        _hasMoreOlder = false;
        return;
      }
      await _chatStorage.saveMessages(
        widget.listenerId,
        older
            .map((m) => LocalChatMessage.fromJson(m, widget.listenerId))
            .toList(),
      );
      if (!mounted) return;
      _merge(older);
    } catch (_) {
    } finally {
      _loadingOlder = false;
    }
  }

  Future<void> _flushPending() async {
    if (_flushingPending) return;
    _flushingPending = true;
    try {
      while (mounted) {
        final pending = await _chatStorage.getPending();
        final next = pending.firstWhere(
          (p) => p.otherId == widget.listenerId,
          orElse: () => PendingMessage(clientId: '', otherId: -1, message: ''),
        );
        if (next.clientId.isEmpty) return;
        final ok = await _sendPending(next);
        if (!ok) return;
      }
    } finally {
      _flushingPending = false;
    }
  }

  void _onSocketMessage(Map<String, dynamic> data) {
    final type = data['type'];
    switch (type) {
      case 'chat_message':
        if (data['listener_id'] != widget.listenerId) return;
        if (data['sender_type'] == 'listener') _setPeerTyping(false);
        _merge([data]);
        _chatStorage.upsertMessage(
          widget.listenerId,
          LocalChatMessage.fromJson(data, widget.listenerId),
        );
        final token = _token;
        if (data['sender_type'] == 'listener' && token != null) {
          _markRead();
          final id = data['id'];
          if (id is int) {
            _repository.markMessagesDelivered(token, [id]).catchError((_) {});
          }
        }
        return;
      case 'typing':
        if (data['listener_id'] != widget.listenerId) return;
        _setPeerTyping(data['is_typing'] == true);
        return;
      case 'listener_online':
      case 'listener_offline':
        if (data['listener_id'] != widget.listenerId) return;
        final online = type == 'listener_online';
        if (!online) _setPeerTyping(false);
        _listenerCallable.value = online;
        return;
      case 'listener_presence':
        if (data['listener_id'] != widget.listenerId) return;
        PresenceCache().setListenerOnline(
          widget.listenerId,
          data['presence_online'] == true,
        );
        return;
      case 'message_status':
        final clientId = data['client_id'];
        if (clientId == null) return;
        _patchStatus((m) => m['client_id'] == clientId, data['status']);
        _chatStorage.updateStatus(clientId, data['status']);
        return;
      case 'message_status_bulk':
        final ids = List<int>.from(data['ids'] ?? const []);
        final clientIds = List<String>.from(
          (data['client_ids'] as List? ?? const []).whereType<String>(),
        );
        if (ids.isEmpty && clientIds.isEmpty) return;
        _patchStatus(
          (m) => ids.contains(m['id']) || clientIds.contains(m['client_id']),
          data['status'],
        );
        _chatStorage.updateStatusByServerIds(ids, data['status']);
        return;
      case 'read_receipt':
        if (data['listener_id'] != widget.listenerId) return;
        final ids = List<int>.from(data['message_ids'] ?? const []);
        final clientIds = List<String>.from(
          (data['client_ids'] as List? ?? const []).whereType<String>(),
        );
        if (ids.isEmpty && clientIds.isEmpty) return;
        _rememberRead(ids, clientIds);
        _applyReadMarkers();
        _chatStorage.markReadUpTo(widget.listenerId, ids);
        _chatStorage.markReadByClientIds(widget.listenerId, clientIds);
        return;
      case 'socket_connected':
        _setPeerTyping(false);
        _refreshMessages();
        _flushPending();
        return;
      case 'socket_disconnected':
        _resetTypingState();
        return;
      case 'message_edited':
        _merge([data]);
        return;
      case 'message_deleted':
        _patch((m) => m['id'] == data['id'], (m) {
          m['is_deleted'] = true;
          m['message'] = '';
        });
        return;
      case 'coins_updated':
        final coins = data['coins'];
        if (coins is int) UserDataCache().updateCoins(coins);
        return;
    }
  }

  void _setPeerTyping(bool typing) =>
      TypingCache().setListenerTyping(widget.listenerId, typing);

  void _emitTyping(String text) {
    if (text.trim().isEmpty) {
      _stopTyping();
      return;
    }
    final now = DateTime.now();
    final last = _lastTypingSentAt;
    if (last == null || now.difference(last) >= const Duration(seconds: 1)) {
      _lastTypingSentAt = now;
      ChatSocketService().sendTyping(
        listenerId: widget.listenerId,
        isTyping: true,
      );
    }
    _typingSendTimer?.cancel();
    _typingSendTimer = Timer(const Duration(seconds: 2), _stopTyping);
  }

  void _stopTyping() {
    _typingSendTimer?.cancel();
    _typingSendTimer = null;
    if (_lastTypingSentAt == null) return;
    _lastTypingSentAt = null;
    ChatSocketService().sendTyping(
      listenerId: widget.listenerId,
      isTyping: false,
    );
  }

  void _resetTypingState() {
    _typingSendTimer?.cancel();
    _typingSendTimer = null;
    _lastTypingSentAt = null;
    TypingCache().clear();
  }

  bool _canAfford() {
    final coins = userCoinsNotifier.value;
    if (coins == null) return true;
    if (coins >= _chatMessageCoinCost) return true;
    _showInsufficientCoins();
    return false;
  }

  Future<void> _sendText(String text) async {
    final token = _token;
    if (token == null || !_canAfford()) return;
    _unread.value = UnreadSnapshot.none;
    _stopTyping();
    final clientId = const Uuid().v4();
    _merge([
      {
        'client_id': clientId,
        'listener_id': widget.listenerId,
        'sender_type': 'user',
        'message': text,
        'message_type': 'text',
        'status': 'sending',
        'is_deleted': false,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
    ]);
    _jumpToLatest();
    await _chatStorage.upsertMessage(
      widget.listenerId,
      LocalChatMessage(
        clientId: clientId,
        otherId: widget.listenerId,
        senderType: 'user',
        message: text,
        status: 'sending',
        createdAt: DateTime.now().toUtc().toIso8601String(),
      ),
    );
    await _chatStorage.addPending(
      PendingMessage(
        clientId: clientId,
        otherId: widget.listenerId,
        message: text,
      ),
    );
    _flushPending();
  }

  Future<void> _sendVoice(String filePath, int duration) async {
    final token = _token;
    if (token == null || !_canAfford()) return;
    _unread.value = UnreadSnapshot.none;
    final clientId = const Uuid().v4();
    _merge([
      {
        'client_id': clientId,
        'listener_id': widget.listenerId,
        'sender_type': 'user',
        'message': '',
        'message_type': 'audio',
        'audio_url': filePath,
        'audio_duration': duration,
        'status': 'sending',
        'is_deleted': false,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
    ]);
    _jumpToLatest();
    await _chatStorage.upsertMessage(
      widget.listenerId,
      LocalChatMessage(
        clientId: clientId,
        otherId: widget.listenerId,
        senderType: 'user',
        message: '',
        messageType: 'audio',
        audioUrl: filePath,
        audioDuration: duration,
        status: 'sending',
        createdAt: DateTime.now().toUtc().toIso8601String(),
      ),
    );
    await _chatStorage.addPending(
      PendingMessage(
        clientId: clientId,
        otherId: widget.listenerId,
        message: '',
        messageType: 'audio',
        audioUrl: filePath,
        audioDuration: duration,
      ),
    );
    _flushPending();
  }

  /// Sends one queued message and reports whether the drain loop should keep
  /// going. Returns false on anything that means "stop for now" (still
  /// offline, or the caller navigated away) so the loop in [_flushPending]
  /// does not spin retrying the same failure.
  Future<bool> _sendPending(PendingMessage pending) async {
    final token = _token;
    if (token == null) return false;
    try {
      final Map<String, dynamic> sent;
      if (pending.messageType == 'audio') {
        final audioUrl = pending.audioUrl;
        if (audioUrl == null) {
          await _chatStorage.removePending(pending.clientId);
          if (!mounted) return false;
          _removeMessage(pending.clientId);
          return true;
        }
        sent = await _repository.sendVoiceMessage(
          token,
          widget.listenerId,
          audioUrl,
          pending.audioDuration ?? 0,
          clientId: pending.clientId,
        );
        await VoiceNoteCache.instance.store('${sent['audio_url'] ?? ''}', audioUrl);
      } else {
        sent = await _repository.sendChatMessage(
          token,
          widget.listenerId,
          pending.message,
          clientId: pending.clientId,
        );
      }
      await _chatStorage.removePending(pending.clientId);
      await _chatStorage.upsertMessage(
        widget.listenerId,
        LocalChatMessage.fromJson(sent, widget.listenerId),
      );
      if (!mounted) return false;
      _merge([sent]);
      _refreshProfile();
      return true;
    } on InsufficientCoinsException {
      await _chatStorage.removePending(pending.clientId);
      if (!mounted) return false;
      _removeMessage(pending.clientId);
      _showInsufficientCoins();
      _refreshProfile();
      return true;
    } catch (_) {
      await _chatStorage.upsertMessage(
        widget.listenerId,
        LocalChatMessage(
          clientId: pending.clientId,
          otherId: widget.listenerId,
          senderType: 'user',
          message: pending.message,
          messageType: pending.messageType,
          audioUrl: pending.audioUrl,
          audioDuration: pending.audioDuration,
          status: 'failed',
          createdAt: DateTime.now().toUtc().toIso8601String(),
        ),
      );
      if (!mounted) return false;
      _patch(
        (m) => m['client_id'] == pending.clientId,
        (m) => m['status'] = 'failed',
      );
      Future.delayed(const Duration(seconds: 5), () {
        if (mounted) _flushPending();
      });
      return false;
    }
  }

  void _showInsufficientCoins() {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const UpgradeScreen()),
    );
  }

  Future<void> _toggleFavorite() async {
    final token = _token;
    if (token == null) return;
    final next = !_favorite.value;
    _favorite.value = next;
    UserDataCache().setThreadPinned(widget.listenerId, next);
    try {
      await _repository.updateChatSettings(
        token,
        widget.listenerId,
        isPinned: next,
      );
    } catch (_) {
      if (mounted) _favorite.value = !next;
      UserDataCache().setThreadPinned(widget.listenerId, !next);
    }
  }

  void _openProfile() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ListenerProfileViewScreen(
          listenerId: widget.listenerId,
          initialName: widget.listenerName,
          initialPhotoUrl: widget.listenerPhotoUrl,
        ),
      ),
    );
  }

  Future<void> _callListener({bool video = false}) async {
    final token = _token;
    if (_callingListener || token == null) return;
    if (ActiveCallManager.instance.hasActiveCall) {
      PillMessage.show(context, 'You are already on a call');
      return;
    }
    _callingListener = true;
    try {
      final result = await _repository.initiateCall(
        token,
        widget.listenerId,
        callType: video ? 'video' : 'audio',
      );
      if (!mounted) return;
      ActiveCallManager.instance.start(
        ActiveCallInfo(
          role: ActiveCallRole.user,
          callId: result['call_id'],
          otherPartyName: widget.listenerName,
          otherPartyPhotoUrl: widget.listenerPhotoUrl,
          isVideo: video,
          listenerId: widget.listenerId,
        ),
      );
    } on InsufficientCoinsException {
      if (mounted) _showInsufficientCoins();
    } catch (e) {
      if (mounted) {
        PillMessage.showError(context, friendlyError(e));
      }
    } finally {
      _callingListener = false;
    }
  }

  Widget _subtitle() {
    return SizedBox(
      height: 16,
      child: ValueListenableBuilder<bool>(
        valueListenable: TypingCache().listener(widget.listenerId),
        builder: (context, typing, _) {
          return ValueListenableBuilder<bool?>(
            valueListenable: PresenceCache().listener(widget.listenerId),
            builder: (context, online, _) {
              if (typing) {
                return const Align(
                  alignment: Alignment.centerLeft,
                  child: TypingIndicator(color: _pink),
                );
              }
              if (online == null) return const SizedBox.shrink();
              return Text(
                online == true ? 'Online' : 'Offline',
                style: TextStyle(
                  color: online == true ? _green : context.c.muted,
                  fontSize: 12,
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              );
            },
          );
        },
      ),
    );
  }

  Widget _coinsPill({required bool isNarrow}) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: isNarrow ? 8 : 14, vertical: 6),
      margin: EdgeInsets.only(right: isNarrow ? 6 : 12, left: 4),
      decoration: BoxDecoration(
        color: context.c.overlay,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.monetization_on, color: Colors.amber, size: 16),
          const SizedBox(width: 6),
          ValueListenableBuilder<int?>(
            valueListenable: userCoinsNotifier,
            builder: (context, coins, _) => SizedBox(
              width: 34,
              child: Text(
                coins == null ? '' : '$coins',
                style: TextStyle(
                  color: context.c.text,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isNarrow = screenWidth < 380;
    final isVeryNarrow = screenWidth < 340;
    final iconButtonStyle = IconButton.styleFrom(
      padding: EdgeInsets.symmetric(horizontal: isNarrow ? 4 : 8),
      minimumSize: const Size(36, 36),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Scaffold(
      backgroundColor: context.c.bg,
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        foregroundColor: context.c.text,
        backgroundColor: context.c.bg,
        elevation: 0,
        titleSpacing: 0,
        leadingWidth: 40,

        title: GestureDetector(
          onTap: _openProfile,
          behavior: HitTestBehavior.opaque,
          child: Row(
            children: [
              AvatarImage(
                photoUrl: widget.listenerPhotoUrl,
                radius: isNarrow ? 15 : 18,
                iconSize: isNarrow ? 15 : 18,
                backgroundColor: context.c.card2,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.listenerName,
                      style: TextStyle(
                        color: context.c.text,
                        fontSize: isNarrow ? 14 : 16,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                    _subtitle(),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          ValueListenableBuilder<bool>(
            valueListenable: _listenerCallable,
            builder: (context, listenerOnline, _) {
              return IconButton(
                style: iconButtonStyle,
                icon: Icon(
                  Icons.call,
                  color: listenerOnline ? context.c.text : context.c.faint,
                  size: isNarrow ? 20 : 24,
                ),
                onPressed: !listenerOnline
                    ? () => PillMessage.show(
                        context,
                        'This listener is currently offline',
                        bottomOffset: 78,
                      )
                    : () => _callListener(),
              );
            },
          ),
          if (!isVeryNarrow)
            ValueListenableBuilder<bool>(
              valueListenable: _videoCallAvailable,
              builder: (context, available, _) => !available
                  ? const SizedBox.shrink()
                  : ValueListenableBuilder<bool>(
                      valueListenable: _listenerVideoCallEnabled,
                      builder: (context, listenerEnabled, _) =>
                          ValueListenableBuilder<bool>(
                        valueListenable: _listenerCallable,
                        builder: (context, listenerOnline, _) {
                          final bool enabled =
                              listenerOnline && listenerEnabled;
                          return IconButton(
                            style: iconButtonStyle,
                            icon: Icon(
                              Icons.videocam,
                              color: enabled ? context.c.text : context.c.faint,
                              size: isNarrow ? 20 : 24,
                            ),
                            onPressed: !listenerOnline
                                ? () => PillMessage.show(
                                    context,
                                    'This listener is currently offline',
                                    bottomOffset: 78,
                                  )
                                : (!listenerEnabled
                                    ? () => PillMessage.show(
                                        context,
                                        'This listener has their video call disabled',
                                        bottomOffset: 78,
                                      )
                                    : () => _callListener(video: true)),
                          );
                        },
                      ),
                    ),
            ),
          ValueListenableBuilder<bool>(
            valueListenable: _favorite,
            builder: (context, favorite, _) => IconButton(
              style: iconButtonStyle,
              icon: Icon(
                favorite ? Icons.favorite : Icons.favorite_border,
                color: favorite ? _pink : context.c.text,
                size: isNarrow ? 20 : 24,
              ),
              onPressed: () {
                HapticFeedback.selectionClick();
                _toggleFavorite();
              },
            ),
          ),
          _coinsPill(isNarrow: isNarrow),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Stack(
              children: [
                ChatMessageList(
                  messages: _messages,
                  controller: _scrollController,
                  isMine: (message) => message['sender_type'] == 'user',
                  unread: _unread,
                  otherPartyName: widget.listenerName,
                  chatKey: _chatKey,
                ),
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _atBottom,
                    builder: (context, atBottom, _) => atBottom
                        ? const SizedBox.shrink()
                        : FloatingActionButton(
                            mini: true,
                            backgroundColor: context.c.card,
                            onPressed: () => _scrollController.jumpTo(0),
                            child: Icon(
                              Icons.keyboard_arrow_down,
                              color: context.c.text,
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
          ChatComposer(
            onSendText: _sendText,
            onSendVoice: _sendVoice,
            onTextChanged: _emitTyping,
            draftKey: _chatKey,
            maxLength: 100,
            tooLongMessage: 'Message too long, only 100 characters allowed',
            accentColor: _pink,
            backgroundColor: context.c.bg,
          ),
        ],
      ),
    );
  }
}
