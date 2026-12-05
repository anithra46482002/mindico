import 'package:livekitapp/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:livekitapp/core/network/local_storage.dart';
import 'package:livekitapp/core/network/listener_data_cache.dart';
import 'package:livekitapp/listener/repository/listener_repository.dart';
import 'package:livekitapp/common/widgets/pill_message.dart';
import 'package:livekitapp/common/utils/friendly_error.dart';

class ListenerWalletScreen extends StatefulWidget {
  const ListenerWalletScreen({super.key});

  @override
  State<ListenerWalletScreen> createState() => _ListenerWalletScreenState();
}

class _ListenerWalletScreenState extends State<ListenerWalletScreen> {
  final _repository = ListenerRepository();
  final _localStorage = LocalStorage();
  bool _loading = true;
  bool _submittingWithdrawal = false;

  int _coins = 0;
  double _coinsPerRupee = 10.0;
  double _coinsValueRupees = 0;
  Map<String, dynamic>? _latestWithdrawal;
  String? _upiId;
  bool _upiVerified = false;
  String? _upiHolder;
  Map<String, dynamic> _currentWeekDay = {};
  Map<String, dynamic> _currentWeekNight = {};
  Map<String, dynamic> _previousWeekDay = {};
  Map<String, dynamic> _previousWeekNight = {};

  @override
  void initState() {
    super.initState();
    final cached = ListenerDataCache().cachedWallet;
    if (cached != null) {
      _applyData(cached);
      _loading = false;
    }
    _load();
  }

  String _formatNum(num n) =>
      n == n.roundToDouble() ? n.toInt().toString() : n.toString();

  void _applyData(Map<String, dynamic> data) {
    _latestWithdrawal = data['latest_withdrawal'] as Map<String, dynamic>?;
    final savedUpi = data['upi_id'] as String?;
    if (savedUpi != null && savedUpi.isNotEmpty) _upiId = savedUpi;
    _coins = (data["coins"] as num?)?.toInt() ?? 0;
    final rate = (data['coins_per_rupee'] as num?)?.toDouble() ?? 10.0;
    _coinsPerRupee = rate > 0 ? rate : 10.0;
    _coinsValueRupees =
        (data['coins_value_rupees'] as num?)?.toDouble() ?? _coins / _coinsPerRupee;
    final currentWeek = data['current_week'] ?? {};
    final previousWeek = data['previous_week'] ?? {};
    _currentWeekDay = currentWeek['day'] ?? {};
    _currentWeekNight = currentWeek['night'] ?? {};
    _previousWeekDay = previousWeek['day'] ?? {};
    _previousWeekNight = previousWeek['night'] ?? {};
  }

  Future<void> _load() async {
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      final data = await _repository.getWallet(token, forceRefresh: true);
      if (!mounted) return;
      setState(() {
        _applyData(data);
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  static final _upiRegex = RegExp(r'^[A-Za-z0-9._-]{2,256}@[A-Za-z][A-Za-z0-9.-]{1,63}$');

  Future<String?> _askUpiId() {
    return showDialog<String>(
      context: context,
      builder: (_) => _UpiIdDialog(initial: _upiId ?? '', regex: _upiRegex),
    );
  }

  Future<void> _editUpiId() async {
    final upi = await _askUpiId();
    if (upi == null) return;
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      final res = await _repository.updateUpiId(token, upi);
      if (!mounted) return;
      final holder = res['holder_name'] as String?;
      setState(() {
        _upiId = res['upi_id'] as String;
        _upiVerified = res['verified'] == true;
        _upiHolder = holder;
      });
      PillMessage.showSuccess(
        context,
        _upiVerified
            ? 'UPI ID verified${holder != null && holder.isNotEmpty ? ' • $holder' : ''}'
            : 'UPI ID saved',
      );
    } catch (e) {
      if (mounted) PillMessage.showError(context, friendlyError(e));
    }
  }

  Future<void> _confirmAndSendWithdrawRequest() async {
    final upi = _upiId;
    if (upi == null || upi.isEmpty) {
      PillMessage.showError(context, 'Add your UPI ID before withdrawing');
      return;
    }
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: context.c.card,
        title: Text(
          'Send Withdrawal Request',
          style: TextStyle(color: context.c.text),
        ),
        content: Text(
          '₹${_coinsValueRupees.toStringAsFixed(2)} will be sent to $upi '
          'once the admin approves. Continue?',
          style: TextStyle(color: context.c.textSecondary, fontSize: 14),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              'Cancel',
              style: TextStyle(color: context.c.muted),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text(
              'Send Request',
              style: TextStyle(color: AppColors.brand),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _sendWithdrawRequest(upi);
  }

  Future<void> _sendWithdrawRequest(String upi) async {
    setState(() => _submittingWithdrawal = true);
    try {
      final token = await _localStorage.getToken();
      if (token == null) return;
      final wallet = await _repository.getWallet(token, forceRefresh: true);
      final coins = wallet['coins'] ?? 0;
      await _repository.createWithdrawalRequest(token, coins, upiId: upi);
      if (mounted) {
        PillMessage.showSuccess(context, 'Withdrawal request sent to admin');
      }
      _load();
    } catch (e) {
      if (mounted) {
        PillMessage.showError(
          context,
          friendlyError(e),
        );
      }
    } finally {
      if (mounted) setState(() => _submittingWithdrawal = false);
    }
  }


  Widget _buildTimeSection(String title, Map<String, dynamic> data) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.c.card,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: AppColors.brand,
              fontSize: 13,
              fontWeight: FontWeight.bold,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 12),
          _statTile(
            'Audio Calls',
            '${data['audio_call_minutes'] ?? 0} min',
            _earnedText(data['audio_call_coins']),
          ),
          _statTile(
            'Video Calls',
            '${data['video_call_minutes'] ?? 0} min',
            _earnedText(data['video_call_coins']),
          ),
          _statTile(
            'Chat Messages',
            '${data['chat_messages'] ?? 0}',
            _earnedText(data['chat_coins']),
          ),
          _statTile(
            'Voice Chats',
            '${data['voice_messages'] ?? 0}',
            _earnedText(data['voice_coins']),
          ),
          Divider(color: context.c.faint.withValues(alpha: 0.3), height: 20),
          _statTile(
            'Total Earned',
            '${_coinInt(data['total_coins'])} coins',
            '≈ ₹${_rupees(data['total_coins'])}',
            true,
          ),
        ],
      ),
    );
  }

  int _coinInt(dynamic v) => (v as num?)?.toInt() ?? 0;

  String _rupees(dynamic coins) =>
      (_coinInt(coins) / _coinsPerRupee).toStringAsFixed(2);

  String _earnedText(dynamic coins) =>
      '${_coinInt(coins)} coins ≈ ₹${_rupees(coins)}';

  bool get _withdrawalPending => _latestWithdrawal?['status'] == 'pending';

  Widget _buildWithdrawalStatus() {
    final status = _latestWithdrawal?['status'] as String? ?? '';
    final coins = _coinInt(_latestWithdrawal?['coins']);
    late final String label;
    late final Color color;
    late final String note;
    switch (status) {
      case 'paid':
        label = 'Success';
        color = const Color(0xFF43A047);
        note = 'Your withdrawal was paid to your UPI ID.';
        break;
      case 'approved':
        label = 'Processing';
        color = const Color(0xFF42A5F5);
        note = 'Your withdrawal was approved and is being processed.';
        break;
      case 'rejected':
        label = 'Rejected';
        color = const Color(0xFFEF5350);
        note = 'Your withdrawal request was rejected by the admin.';
        break;
      default:
        label = 'Pending';
        color = const Color(0xFFFFB300);
        note = 'Waiting for admin review.';
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Withdrawal: $label',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
              Text(
                '$coins coins ≈ ₹${_rupees(coins)}',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            note,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _statTile(String label, String value, [String? sub, bool bold = false]) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: context.c.textSecondary,
              fontSize: 14,
              fontWeight: bold ? FontWeight.bold : FontWeight.normal,
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value,
                style: TextStyle(
                  color: context.c.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (sub != null)
                Text(
                  sub,
                  style: TextStyle(
                    color: bold ? AppColors.brand : context.c.muted,
                    fontSize: 12,
                    fontWeight: bold ? FontWeight.bold : FontWeight.normal,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.c.bg,
      appBar: AppBar(
        foregroundColor: context.c.text,
        backgroundColor: context.c.bg,

        title: Text(
          'Wallet',
          style: TextStyle(
            color: context.c.text,
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.brand),
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF0B3D1E), Color(0xFF062314)],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$_coins coins',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '≈ ₹${_coinsValueRupees.toStringAsFixed(2)}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '₹1 = ${_formatNum(_coinsPerRupee)} coins  •  1 coin = ₹${(1 / _coinsPerRupee).toStringAsFixed(_coinsPerRupee >= 100 ? 4 : 2)}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _upiId == null || _upiId!.isEmpty
                                      ? 'No UPI ID added'
                                      : 'UPI: $_upiId',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                  ),
                                  overflow: TextOverflow.ellipsis,
                                ),
                                if (_upiId == null || _upiId!.isEmpty)
                                  const Text(
                                    'Add a UPI ID to enable withdrawals',
                                    style: TextStyle(
                                      color: Colors.white54,
                                      fontSize: 11,
                                    ),
                                  )
                                else if (_upiVerified)
                                  Text(
                                    _upiHolder != null && _upiHolder!.isNotEmpty
                                        ? 'Verified • $_upiHolder'
                                        : 'Verified',
                                    style: const TextStyle(
                                      color: Color(0xFF43A047),
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          TextButton(
                            onPressed: _editUpiId,
                            child: Text(
                              _upiId == null || _upiId!.isEmpty ? 'Add' : 'Edit',
                              style: const TextStyle(color: AppColors.brand),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      SizedBox(
                        width: double.infinity,
                        child: ElevatedButton(
                          onPressed: (_submittingWithdrawal ||
                                  _withdrawalPending ||
                                  _upiId == null ||
                                  _upiId!.isEmpty ||
                                  _coins <= 0)
                              ? null
                              : _confirmAndSendWithdrawRequest,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.brand,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: _submittingWithdrawal
                              ? SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : Text(
                                  'Withdraw',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        ),
                      ),
                      if (_latestWithdrawal != null) ...[
                        const SizedBox(height: 12),
                        _buildWithdrawalStatus(),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  'THIS WEEK',
                  style: TextStyle(
                    color: context.c.muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 12),
                _buildTimeSection('DAY TIME', _currentWeekDay),
                const SizedBox(height: 16),
                _buildTimeSection('NIGHT TIME', _currentWeekNight),
                const SizedBox(height: 24),
                Text(
                  'LAST WEEK',
                  style: TextStyle(
                    color: context.c.muted,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.2,
                  ),
                ),
                const SizedBox(height: 12),
                _buildTimeSection('DAY TIME', _previousWeekDay),
                const SizedBox(height: 16),
                _buildTimeSection('NIGHT TIME', _previousWeekNight),
              ],
            ),
    );
  }
}


class _UpiIdDialog extends StatefulWidget {
  final String initial;
  final RegExp regex;

  const _UpiIdDialog({required this.initial, required this.regex});

  @override
  State<_UpiIdDialog> createState() => _UpiIdDialogState();
}

class _UpiIdDialogState extends State<_UpiIdDialog> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final value = _controller.text.trim().toLowerCase();
    if (!widget.regex.hasMatch(value)) {
      setState(() => _error = 'Enter a valid UPI ID, e.g. name@bank');
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: context.c.card,
      title: Text('Your UPI ID', style: TextStyle(color: context.c.text)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Withdrawals are paid to this UPI ID.',
            style: TextStyle(color: context.c.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.emailAddress,
            autocorrect: false,
            style: TextStyle(color: context.c.text),
            decoration: InputDecoration(
              hintText: 'name@bank',
              hintStyle: TextStyle(color: context.c.faint),
              errorText: _error,
              filled: true,
              fillColor: context.c.bg,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('Cancel', style: TextStyle(color: context.c.muted)),
        ),
        TextButton(
          onPressed: _save,
          child: const Text('Save', style: TextStyle(color: AppColors.brand)),
        ),
      ],
    );
  }
}
