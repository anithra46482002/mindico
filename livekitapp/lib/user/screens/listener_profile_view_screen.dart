import 'package:livekitapp/core/theme/app_theme.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:livekitapp/common/services/active_call_manager.dart';
import 'package:livekitapp/common/widgets/avatar_image.dart';
import 'package:livekitapp/common/widgets/pill_message.dart';
import 'package:livekitapp/core/network/home_cache.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/user/repository/user_repository.dart';
import 'package:livekitapp/core/network/user_data_cache.dart';
import 'package:livekitapp/common/utils/fade_page_route.dart';
import 'package:livekitapp/user/screens/calls/chat_history_screen.dart';
import 'package:livekitapp/common/utils/data_diff.dart';
import 'package:livekitapp/common/utils/friendly_error.dart';


class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
      child: Text(
        text,
        style: TextStyle(
          color: context.c.muted,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 1,
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  final String text;
  const _Chip(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: context.c.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: context.c.border),
      ),
      child: Text(
        text,
        style: TextStyle(color: context.c.text, fontSize: 12),
      ),
    );
  }
}

String _memberSinceYear(String? createdAt) {
  if (createdAt == null) return '';
  try {
    return DateTime.parse(createdAt).year.toString();
  } catch (_) {
    return '';
  }
}

class ListenerProfileViewScreen extends StatefulWidget {
  final int listenerId;
  final String? initialName;
  final String? initialPhotoUrl;
  final bool? initialIsOnline;

  const ListenerProfileViewScreen({
    super.key,
    required this.listenerId,
    this.initialName,
    this.initialPhotoUrl,
    this.initialIsOnline,
  });

  @override
  State<ListenerProfileViewScreen> createState() =>
      _ListenerProfileViewScreenState();
}

class _ListenerProfileViewScreenState extends State<ListenerProfileViewScreen> {
  final _repository = UserRepository();
  final _localStorage = LocalStorage();
  bool _callingListener = false;
  bool _loading = true;
  String? _error;
  late String _name = widget.initialName ?? '';
  late bool _isOnline = widget.initialIsOnline ?? false;
  bool _canCall = false;
  bool _listenerVideoCallEnabled = true;
  String _about = '';
  List<String> _tags = [];
  List<String> _languages = [];
  int? _age;
  String _occupation = '';
  double? _avgRating;
  int _ratingCount = 0;
  String? _createdAt;
  late String? _photoUrl = widget.initialPhotoUrl;
  bool _freshProfileLoaded = false;
  Completer<void>? _freshLoadCompleter;
  bool _isFollowing = false;
  bool _followBusy = false;
  int _followersCount = 0;
  int _totalCalls = 0;
  List<Map<String, dynamic>> _reviews = [];
  String? _badgeName;
  String? _badgeColorHex;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    await _hydrateFromCache();
    _load();
  }

  String get _cacheKey => 'listener_profile_${widget.listenerId}';

  Future<void> _hydrateFromCache() async {
    final cached = await HomeCache().getJson(_cacheKey);
    if (cached == null || !mounted) return;
    final map = Map<String, dynamic>.from(cached as Map);
    setState(() {
      _name = map['name'] ?? '';
      _isOnline = map['presence_online'] == true;
      _canCall = map['is_online'] == true;
      _listenerVideoCallEnabled = map['video_call_enabled'] != false;
      _about = map['about'] ?? '';
      _tags = List<String>.from(map['tags'] ?? []);
      _languages = List<String>.from(map['languages'] ?? []);
      _age = map['age'];
      _occupation = map['occupation'] ?? '';
      _avgRating = (map['avg_rating'] as num?)?.toDouble();
      _ratingCount = map['rating_count'] ?? 0;
      _createdAt = map['created_at'];
      _photoUrl = map['photo_url'];
      _isFollowing =
          UserDataCache().followOverride(widget.listenerId) ??
          (map['is_following'] == true);
      _followersCount = map['followers_count'] ?? 0;
      _totalCalls = map['total_calls'] ?? 0;
      _reviews = List<Map<String, dynamic>>.from(
        (map['reviews'] as List? ?? const []).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      _badgeName = map['badge_name'];
      _badgeColorHex = map['badge_color'];
      _loading = false;
    });
  }

    Future<void> _load() async {
    final isFirstLoad = _createdAt == null && _name.isEmpty;
    if (isFirstLoad) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final token = await _localStorage.getToken();
      final data = await _repository.getListenerProfile(
        token!,
        widget.listenerId,
      );
      final newSnapshot = {
        'name': data['name'] ?? '',
        'is_online': data['presence_online'] == true,
        'can_call': data['is_online'] == true,
        'video_call_enabled': data['video_call_enabled'] != false,
        'about': data['about'] ?? '',
        'tags': List<String>.from(data['tags'] ?? []),
        'languages': List<String>.from(data['languages'] ?? []),
        'age': data['age'],
        'occupation': data['occupation'] ?? '',
        'avg_rating': (data['avg_rating'] as num?)?.toDouble(),
        'rating_count': data['rating_count'] ?? 0,
        'created_at': data['created_at'],
        'photo_url': data['photo_url'],
        'is_following':
            UserDataCache().followOverride(widget.listenerId) ??
            (data['is_following'] == true),
        'followers_count': data['followers_count'] ?? 0,
        'total_calls': data['total_calls'] ?? 0,
        'reviews': List<Map<String, dynamic>>.from(
          (data['reviews'] as List? ?? const []).map(
            (e) => Map<String, dynamic>.from(e as Map),
          ),
        ),
        'badge_name': (data['badge_tag'] as Map?)?['name'],
        'badge_color': (data['badge_tag'] as Map?)?['color'],
      };
      unawaited(HomeCache().setJson(_cacheKey, newSnapshot));
      final oldSnapshot = {
        'name': _name,
        'is_online': _isOnline,
        'can_call': _canCall,
        'video_call_enabled': _listenerVideoCallEnabled,
        'about': _about,
        'tags': _tags,
        'languages': _languages,
        'age': _age,
        'occupation': _occupation,
        'avg_rating': _avgRating,
        'rating_count': _ratingCount,
        'created_at': _createdAt,
        'photo_url': _photoUrl,
        'is_following': _isFollowing,
        'followers_count': _followersCount,
        'total_calls': _totalCalls,
        'reviews': _reviews,
        'badge_name': _badgeName,
        'badge_color': _badgeColorHex,
      };
      if (dataChanged(oldSnapshot, newSnapshot)) {
        setState(() {
          _name = newSnapshot['name'] as String;
          _isOnline = newSnapshot['is_online'] as bool;
          _canCall = newSnapshot['can_call'] as bool;
          _listenerVideoCallEnabled = newSnapshot['video_call_enabled'] as bool;
          _about = newSnapshot['about'] as String;
          _tags = newSnapshot['tags'] as List<String>;
          _languages = newSnapshot['languages'] as List<String>;
          _age = newSnapshot['age'] as int?;
          _occupation = newSnapshot['occupation'] as String;
          _avgRating = newSnapshot['avg_rating'] as double?;
          _ratingCount = newSnapshot['rating_count'] as int;
          _createdAt = newSnapshot['created_at'] as String?;
          _photoUrl = newSnapshot['photo_url'] as String?;
          _isFollowing = newSnapshot['is_following'] as bool;
          _followersCount = newSnapshot['followers_count'] as int;
          _totalCalls = newSnapshot['total_calls'] as int;
          _reviews = newSnapshot['reviews'] as List<Map<String, dynamic>>;
          _badgeName = newSnapshot['badge_name'] as String?;
          _badgeColorHex = newSnapshot['badge_color'] as String?;
          _loading = false;
        });
      } else if (_loading) {
        setState(() => _loading = false);
      }
      _freshProfileLoaded = true;
      _freshLoadCompleter?.complete();
      _freshLoadCompleter = null;
    } catch (e) {
      _freshLoadCompleter?.complete();
      _freshLoadCompleter = null;
      if (!mounted) return;
      setState(() {
        // A failed refresh must never replace a profile that was already
        // painted from the cache: offline, the cached copy is the answer.
        _error = _hasCachedProfile
            ? null
            : friendlyError(e);
        _loading = false;
      });
    }
  }

  bool get _hasCachedProfile => _name.isNotEmpty || _createdAt != null;

  Future<void> _callListener({bool video = false}) async {
    if (_callingListener) return;
    if (ActiveCallManager.instance.hasActiveCall) {
      PillMessage.show(context, 'You are already on a call');
      return;
    }
    final token = await _localStorage.getToken();
    if (token == null) return;
    setState(() => _callingListener = true);
    if (!_freshProfileLoaded) {
      final completer = _freshLoadCompleter ??= Completer<void>();
      try {
        await completer.future.timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
    if (!mounted) return;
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
          otherPartyName: _name,
          otherPartyPhotoUrl: _photoUrl,
          isVideo: video,
          listenerId: widget.listenerId,
        ),
      );
    } catch (e) {
      if (mounted) {
        PillMessage.showError(context, friendlyError(e));
      }
    } finally {
      if (mounted) setState(() => _callingListener = false);
    }
  }

  Color _badgeColor() {
    final hex = (_badgeColorHex ?? '').replaceAll('#', '');
    final value = int.tryParse('FF$hex', radix: 16);
    return value == null ? AppColors.brand : Color(value);
  }

  String _timeAgo(String? iso) {
    final dt = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt);
    if (diff.inDays >= 30) return '${diff.inDays ~/ 30} mo ago';
    if (diff.inDays >= 1) return '${diff.inDays} days ago';
    if (diff.inHours >= 1) return '${diff.inHours} hr ago';
    if (diff.inMinutes >= 1) return '${diff.inMinutes} min ago';
    return 'just now';
  }

  String _compact(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}K';
    return '$n';
  }

  void _openChat() {
    Navigator.of(context).push(
      slideRoute(
        ChatHistoryScreen(
          listenerId: widget.listenerId,
          listenerName: _name,
          listenerPhotoUrl: _photoUrl,
        ),
      ),
    );
  }

  Future<void> _toggleFollow() async {
    if (_followBusy) return;
    final token = await _localStorage.getToken();
    if (token == null) return;
    final wasFollowing = _isFollowing;
    setState(() {
      _followBusy = true;
      _isFollowing = !wasFollowing;
      _followersCount += wasFollowing ? -1 : 1;
    });
    try {
      final result = wasFollowing
          ? await _repository.unfollowListener(token, widget.listenerId)
          : await _repository.followListener(token, widget.listenerId);
      if (!mounted) return;
      setState(() {
        _isFollowing = result['is_following'] == true;
        _followersCount = (result['followers_count'] as int?) ?? _followersCount;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isFollowing = wasFollowing;
        _followersCount += wasFollowing ? 1 : -1;
      });
      PillMessage.showError(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _followBusy = false);
    }
  }

  Widget _stars(int rating) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 1; i <= 5; i++)
          Icon(
            i <= rating ? Icons.star_rounded : Icons.star_border_rounded,
            color: Colors.amber,
            size: 15,
          ),
      ],
    );
  }

  Widget _statCell(BuildContext context, Widget value, String caption) {
    return Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          value,
          const SizedBox(height: 2),
          Text(
            caption,
            style: TextStyle(color: context.c.muted, fontSize: 12),
          ),
        ],
      ),
    );
  }

  TextStyle _statStyle(BuildContext context) => TextStyle(
    color: context.c.text,
    fontSize: 18,
    fontWeight: FontWeight.bold,
  );

  Widget _buildHeader(BuildContext context) {
    final following = _isFollowing;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            AvatarImage(photoUrl: _photoUrl, radius: 48, iconSize: 40),
            Positioned(
              right: 4,
              bottom: 4,
              child: Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color: _isOnline ? AppColors.online : AppColors.offline,
                  shape: BoxShape.circle,
                  border: Border.all(color: context.c.bg, width: 2),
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
                _name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.c.text,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_badgeName != null && _badgeName!.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: _badgeColor(),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _badgeName!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: _isOnline
                              ? AppColors.online
                              : AppColors.offline,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _isOnline ? 'Online' : 'Offline',
                        style: TextStyle(
                          color: context.c.muted,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 40,
                      child: following
                          ? OutlinedButton.icon(
                              onPressed: _followBusy ? null : _toggleFollow,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: AppColors.brand,
                                side: const BorderSide(color: AppColors.brand),
                                padding: EdgeInsets.zero,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                ),
                              ),
                              icon: const Icon(Icons.check, size: 18),
                              label: const Text('Following'),
                            )
                          : ElevatedButton.icon(
                              onPressed: _followBusy ? null : _toggleFollow,
                              style: ElevatedButton.styleFrom(
                                backgroundColor: AppColors.brand,
                                foregroundColor: Colors.white,
                                elevation: 0,
                                padding: EdgeInsets.zero,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(20),
                                ),
                              ),
                              icon: const Icon(Icons.person_add_alt_1, size: 18),
                              label: const Text('Follow'),
                            ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 40,
                      child: OutlinedButton.icon(
                        onPressed: _openChat,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: context.c.text,
                          side: BorderSide(color: context.c.border),
                          padding: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        icon: const Icon(
                          Icons.chat_bubble_outline,
                          size: 18,
                        ),
                        label: const Text('Message'),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStats(BuildContext context) {
    final divider = Container(width: 1, height: 36, color: context.c.border);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _statCell(
            context,
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _avgRating != null ? _avgRating!.toStringAsFixed(1) : '—',
                  style: _statStyle(context),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.star_rounded, color: Colors.amber, size: 20),
              ],
            ),
            '($_ratingCount reviews)',
          ),
          divider,
          _statCell(
            context,
            Text(_compact(_followersCount), style: _statStyle(context)),
            'Followers',
          ),
          divider,
          _statCell(
            context,
            Text(_compact(_totalCalls), style: _statStyle(context)),
            'Total calls',
          ),
        ],
      ),
    );
  }

  Widget _buildReview(BuildContext context, Map<String, dynamic> r) {
    final rating = (r['rating'] as num?)?.toInt() ?? 0;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.c.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AvatarImage(
            photoUrl: r['user_photo_url'] as String?,
            radius: 18,
            iconSize: 16,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Text(
                      '${r['user_name'] ?? 'User'}',
                      style: TextStyle(
                        color: context.c.text,
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    _stars(rating),
                    Text(
                      _timeAgo(r['created_at'] as String?),
                      style: TextStyle(color: context.c.muted, fontSize: 12),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '${r['review'] ?? ''}',
                  style: TextStyle(
                    color: context.c.textSecondary,
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCallButtons(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _callingListener
                ? null
                : (!_canCall
                      ? () => PillMessage.show(
                          context,
                          'This listener is currently offline',
                          bottomOffset: 78,
                        )
                      : () => _callListener()),
            style: ElevatedButton.styleFrom(
              backgroundColor: !_canCall
                  ? AppColors.brand.withValues(alpha: 0.3)
                  : AppColors.brand,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.call),
            label: const Text('Call'),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ElevatedButton.icon(
            onPressed: _callingListener
                ? null
                : (!_canCall
                      ? () => PillMessage.show(
                          context,
                          'This listener is currently offline',
                          bottomOffset: 78,
                        )
                      : (!_listenerVideoCallEnabled
                            ? () => PillMessage.show(
                                context,
                                'This listener has their video call disabled',
                                bottomOffset: 78,
                              )
                            : () => _callListener(video: true))),
            style: ElevatedButton.styleFrom(
              backgroundColor: context.c.card,
              foregroundColor: (!_listenerVideoCallEnabled || !_canCall)
                  ? context.c.faint
                  : context.c.text,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: context.c.border),
              ),
            ),
            icon: const Icon(Icons.videocam),
            label: const Text('Video Call'),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final showSpinner = _loading && _name.isEmpty;
    return Scaffold(
      backgroundColor: context.c.bg,
      appBar: AppBar(
        backgroundColor: context.c.bg,
        elevation: 0,
        title: const Text('Profile'),
      ),
      body: showSpinner
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Text(_error!, style: TextStyle(color: context.c.muted)),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                children: [
                  _buildHeader(context),
                  const SizedBox(height: 20),
                  _buildStats(context),
                  const SizedBox(height: 20),
                  _buildCallButtons(context),
                  const _SectionLabel('TOP REVIEWS'),
                  if (_reviews.isEmpty)
                    Text(
                      'No reviews yet.',
                      style: TextStyle(color: context.c.muted),
                    )
                  else
                    for (final r in _reviews) _buildReview(context, r),
                  const _SectionLabel('AGE & OCCUPATION'),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: context.c.card,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: context.c.border),
                    ),
                    child: Text(
                      '${_age?.toString() ?? '...'} · ${_occupation.isEmpty ? '...' : _occupation}',
                      style: TextStyle(
                        color: context.c.textSecondary,
                        height: 1.4,
                      ),
                    ),
                  ),
                  const _SectionLabel('ABOUT'),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: context.c.card,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: context.c.border),
                    ),
                    child: Text(
                      _about.isEmpty ? 'No description yet.' : _about,
                      style: TextStyle(
                        color: context.c.textSecondary,
                        height: 1.4,
                      ),
                    ),
                  ),
                  const _SectionLabel('INTERESTS'),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _tags.isEmpty
                        ? [
                            Text(
                              'Not set',
                              style: TextStyle(color: context.c.muted),
                            ),
                          ]
                        : _tags.map((t) => _Chip(t)).toList(),
                  ),
                  const _SectionLabel('LANGUAGES'),
                  Text(
                    _languages.isEmpty ? 'Not set' : _languages.join(' • '),
                    style: TextStyle(
                      color: _languages.isEmpty
                          ? context.c.faint
                          : AppColors.brand,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const _SectionLabel('YOUR PRIVACY'),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: AppColors.brand.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: AppColors.brand.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.shield_outlined,
                          color: AppColors.brand,
                          size: 20,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '100% anonymous. $_name never sees your real identity. Conversations stay between the two of you.',
                            style: TextStyle(
                              color: context.c.textSecondary,
                              fontSize: 13,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: Text(
                      _memberSinceYear(_createdAt).isEmpty
                          ? ''
                          : 'Member since ${_memberSinceYear(_createdAt)}',
                      style: TextStyle(color: context.c.faint, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
