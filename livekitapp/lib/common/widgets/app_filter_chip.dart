import 'package:flutter/material.dart';
import 'package:livekitapp/core/theme/app_theme.dart';

class AppFilterChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color activeColor;
  final IconData? icon;
  final Color? iconColor;
  final int? badge;

  const AppFilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.activeColor,
    this.icon,
    this.iconColor,
    this.badge,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.c;
    final fg = selected ? Colors.white : p.text;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected ? activeColor : p.bg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: selected ? activeColor : p.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(
                icon,
                size: icon == Icons.circle ? 10 : 17,
                color: selected && iconColor == null ? Colors.white : (iconColor ?? p.text),
              ),
              const SizedBox(width: 6),
            ],
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                fontSize: 14,
              ),
            ),
            if (badge != null) ...[
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
                decoration: BoxDecoration(
                  color: selected
                      ? Colors.white.withValues(alpha: 0.25)
                      : p.brandTint,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badge! > 99 ? '99+' : '$badge',
                  style: TextStyle(
                    color: selected ? Colors.white : (context.isDark ? const Color(0xFFBFF0CF) : AppColors.brandDark),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
