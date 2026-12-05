import 'package:livekitapp/core/theme/app_theme.dart';
import 'package:flutter/material.dart';

String _callDurationLabel(int seconds) {
  final m = seconds ~/ 60;
  final s = seconds % 60;
  if (m > 0) return '$m min ${s.toString().padLeft(2, '0')} sec';
  return '$s sec';
}

String _callClockLabel(Object? iso) {
  final local = DateTime.tryParse('$iso')?.toLocal();
  if (local == null) return '';
  final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  return '$hour:$minute ${local.hour >= 12 ? 'PM' : 'AM'}';
}

class CallEventBubble extends StatelessWidget {
  final Map<String, dynamic> message;
  final bool isMe;
  final VoidCallback? onCallBack;

  static const _bubbleOut = AppColors.brand;

  const CallEventBubble({
    super.key,
    required this.message,
    required this.isMe,
    this.onCallBack,
  });

  @override
  Widget build(BuildContext context) {
    final callType = message['call_type'];
    final status = message['call_status'];
    final duration = (message['call_duration_seconds'] as num?)?.toInt() ?? 0;
    final rawText = '${message['message'] ?? ''}';
    final fallbackLabel = rawText
        .replaceFirst(RegExp('^[\u{1F4DE}\u{1F4F9}]\\s*', unicode: true), '')
        .trim();
    final isVideo = callType == 'video' || rawText.startsWith('\u{1F4F9}');
    final isMissed = status == 'missed' ||
        status == 'declined' ||
        (status == null &&
            RegExp('missed|declined', caseSensitive: false)
                .hasMatch(fallbackLabel));

    final time = _callClockLabel(message['created_at']);
    final onBubble = isMe ? Colors.white : context.c.text;
    final onBubbleMuted = isMe ? Colors.white70 : context.c.muted;

    String subtitle;
    switch (status) {
      case 'missed':
        subtitle = isMe
            ? 'No answer'
            : 'Missed ${isVideo ? 'video' : 'voice'} call';
        break;
      case 'declined':
        subtitle = isMe ? 'Call declined' : 'You declined this call';
        break;
      case 'cancelled':
        subtitle = isMe
            ? 'Call cancelled'
            : 'Missed ${isVideo ? 'video' : 'voice'} call';
        break;
      case 'completed':
        subtitle = duration > 0
            ? _callDurationLabel(duration)
            : '${isVideo ? 'Video' : 'Voice'} call';
        break;
      default:
        subtitle = fallbackLabel.isNotEmpty
            ? fallbackLabel
            : '${isVideo ? 'Video' : 'Voice'} call';
    }

    IconData icon;
    if (isVideo) {
      icon = Icons.videocam;
    } else if (isMissed) {
      icon = Icons.call_missed;
    } else {
      icon = isMe ? Icons.call_made : Icons.call_received;
    }

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 3),
        constraints: const BoxConstraints(minWidth: 170, maxWidth: 220),
        decoration: BoxDecoration(
          color: isMe ? _bubbleOut : context.c.card,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              onTap: onCallBack,
              borderRadius: BorderRadius.circular(10),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                decoration: BoxDecoration(
                  color: isMe ? Colors.white.withValues(alpha: 0.16) : context.c.bg,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: isMe ? Colors.white.withValues(alpha: 0.22) : AppColors.brand.withValues(alpha: 0.15),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        icon,
                        size: 16,
                        color: isMissed && !isMe ? AppColors.danger : (isMe ? Colors.white : AppColors.brand),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            isVideo ? 'Video call' : 'Voice call',
                            style: TextStyle(
                              color: onBubble,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            subtitle,
                            style: TextStyle(
                              color: isMissed && !isMe
                                  ? AppColors.danger
                                  : onBubbleMuted,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (time.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 3, right: 4),
                child: Text(
                  time,
                  style: TextStyle(color: onBubbleMuted, fontSize: 10),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
