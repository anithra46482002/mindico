import 'package:livekitapp/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:livekitapp/common/widgets/avatar_image.dart';
import 'package:livekitapp/core/network/listener_data_cache.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/listener/repository/listener_repository.dart';

String _timeAgo(DateTime dt) {
  final diff = DateTime.now().difference(dt);
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  return '${dt.day}/${dt.month}/${dt.year}';
}

class ListenerReviewsScreen extends StatefulWidget {
  const ListenerReviewsScreen({super.key});

  @override
  State<ListenerReviewsScreen> createState() => _ListenerReviewsScreenState();
}

class _ListenerReviewsScreenState extends State<ListenerReviewsScreen> {
  final _repository = ListenerRepository();
  final _localStorage = LocalStorage();
  List<Map<String, dynamic>> _reviews = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    final cached = ListenerDataCache().lastReviews;
    if (cached != null) {
      _reviews = cached;
      _loading = false;
    }
    _load();
  }

  Future<void> _load() async {
    try {
      final token = await _localStorage.getToken();
      final reviews = await _repository.getReviews(token!);
      if (mounted) {
        setState(() {
          _reviews = reviews;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() async {
    try {
      final token = await _localStorage.getToken();
      final reviews = await _repository.getReviews(
        token!,
        forceRefresh: true,
      );
      if (mounted) setState(() => _reviews = reviews);
    } catch (_) {
      // Keep showing whatever is already on screen if the refresh fails.
    }
  }

  @override
  Widget build(BuildContext context) {

    return Scaffold(
      backgroundColor: context.c.bg,
      appBar: AppBar(
        backgroundColor: context.c.bg,
        foregroundColor: context.c.text,
        elevation: 0,
        title: Text(
          'Reviews & Ratings',
          style: TextStyle(
            color: context.c.text,
            fontWeight: FontWeight.bold,
            fontSize: 20,
          ),
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.brand),
            )
          : RefreshIndicator(
              color: AppColors.brand,
              onRefresh: _refresh,
              child: _reviews.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      children: [
                        SizedBox(height: 120),
                        Center(
                          child: Text(
                            'No reviews yet',
                            style: TextStyle(color: context.c.muted),
                          ),
                        ),
                      ],
                    )
                  : ListView.builder(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      itemCount: _reviews.length,
                      itemBuilder: (context, index) {
                        final r = _reviews[index];
                        final rating = (r['rating'] ?? 0) as int;
                        final review = r['review'] as String?;
                        final createdAt = DateTime.tryParse(
                          r['created_at'] ?? '',
                        );
                        return Container(
                          margin: const EdgeInsets.only(bottom: 14),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: context.c.card,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  AvatarImage(
                                    photoUrl: r['user_photo_url'],
                                    radius: 20,
                                    iconSize: 20,
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Text(
                                      r['user_name'] ?? 'Unknown',
                                      style: TextStyle(
                                        color: context.c.text,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (createdAt != null)
                                    Text(
                                      _timeAgo(createdAt),
                                      style: TextStyle(
                                        color: context.c.muted,
                                        fontSize: 12,
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              if (review != null && review.isNotEmpty) ...[
                                Text(
                                  review,
                                  style: TextStyle(
                                    color: context.c.textSecondary,
                                    fontSize: 13,
                                    height: 1.4,
                                  ),
                                ),
                                const SizedBox(height: 8),
                              ],
                              Row(
                                children: [
                                  const Icon(
                                    Icons.star,
                                    color: Colors.amber,
                                    size: 16,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    rating.toString(),
                                    style: const TextStyle(
                                      color: Colors.amber,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                      },
                    ),
            ),
    );
  }
}
