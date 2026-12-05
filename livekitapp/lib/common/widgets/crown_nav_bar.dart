import 'package:livekitapp/core/theme/app_theme.dart';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

class CrownNavBar extends StatefulWidget {
  final int selectedIndex;
  final ValueChanged<int> onDestinationSelected;
  final List<Widget> icons;
  final List<String> labels;
  final VoidCallback onCrownTap;
  final bool showCrown;
  final IconData crownIcon;
  final String? crownImageAsset;
  final double crownSize;
  final Widget? centerIcon;
  final String? centerLabel;
  final bool compact;

  const CrownNavBar({
    super.key,
    required this.selectedIndex,
    required this.onDestinationSelected,
    required this.icons,
    required this.labels,
    required this.onCrownTap,
    this.showCrown = true,
    this.crownIcon = Icons.emoji_events,
    this.crownImageAsset,
    this.crownSize = 60,
    this.centerIcon,
    this.centerLabel,
    this.compact = false,
  });

  @override
  State<CrownNavBar> createState() => _CrownNavBarState();
}

class _CrownNavBarState extends State<CrownNavBar> {
  DateTime? _lastTapAt;
  static const _debounceDuration = Duration(milliseconds: 350);

  bool _centerSelected = false;

  void _handleCenterTap() {
    final now = DateTime.now();
    if (_lastTapAt != null && now.difference(_lastTapAt!) < _debounceDuration) {
      return;
    }
    _lastTapAt = now;
    HapticFeedback.selectionClick();
    setState(() => _centerSelected = true);
    widget.onCrownTap();
    Future.delayed(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _centerSelected = false);
    });
  }

  void _handleTap(int index) {
    final now = DateTime.now();
    if (_lastTapAt != null && now.difference(_lastTapAt!) < _debounceDuration) {
      return;
    }
    _lastTapAt = now;
    if (index != widget.selectedIndex) {
      HapticFeedback.selectionClick();
      widget.onDestinationSelected(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    const activeColor = AppColors.brand;
    final itemCount = widget.icons.length;

    final showElevated = widget.showCrown && widget.centerIcon == null;

    Widget buildLabel(String? text, Color color, bool selected) {
      if (text == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      );
    }

    Widget buildCenterSlot() {
      final color = _centerSelected ? activeColor : context.c.textSecondary;
      if (widget.centerIcon != null) {
        return Expanded(
          child: InkWell(
            onTap: _handleCenterTap,
            borderRadius: BorderRadius.circular(30),
            child: SizedBox(
              height: 56,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  TweenAnimationBuilder<double>(
                    key: ValueKey('nav_icon_center_$_centerSelected'),
                    tween: Tween<double>(
                      begin: 1.0,
                      end: _centerSelected ? 1.25 : 1.0,
                    ),
                    duration: const Duration(milliseconds: 260),
                    curve: _centerSelected ? Curves.elasticOut : Curves.easeOut,
                    builder: (context, scale, child) {
                      return Transform.scale(scale: scale, child: child);
                    },
                    child: IconTheme(
                      data: IconThemeData(color: color, size: 22),
                      child: widget.centerIcon!,
                    ),
                  ),
                  buildLabel(widget.centerLabel, color, _centerSelected),
                ],
              ),
            ),
          ),
        );
      }
      return Expanded(
        child: SizedBox(
          height: 56,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: buildLabel(widget.centerLabel, color, false),
          ),
        ),
      );
    }

    Widget buildItem(int i) {
      final selected = !_centerSelected && widget.selectedIndex == i;
      final color = selected ? activeColor : context.c.textSecondary;
      return Expanded(
        child: InkWell(
          onTap: () => _handleTap(i),
          borderRadius: BorderRadius.circular(30),
          child: SizedBox(
            height: widget.compact ? 44 : 56,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                widget.compact
                    ? IconTheme(
                        data: IconThemeData(color: color, size: 22),
                        child: widget.icons[i],
                      )
                    : TweenAnimationBuilder<double>(
                        key: ValueKey('nav_icon_$i\_$selected'),
                        tween: Tween<double>(begin: 1.0, end: selected ? 1.25 : 1.0),
                        duration: const Duration(milliseconds: 260),
                        curve: selected ? Curves.elasticOut : Curves.easeOut,
                        builder: (context, scale, child) {
                          return Transform.scale(scale: scale, child: child);
                        },
                        child: IconTheme(
                          data: IconThemeData(color: color, size: 22),
                          child: widget.icons[i],
                        ),
                      ),
                buildLabel(
                  i < widget.labels.length ? widget.labels[i] : null,
                  color,
                  selected,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final barHeight = (widget.compact ? 70 : 86) + bottomInset;
    // How far the crown button pokes above the bar. Anything drawn above the
    // bar's own box is not hit-testable by default, so this is handled by
    // _OverflowHitTestBox below.
    final overhang = showElevated
        ? (widget.crownSize - 42).clamp(0.0, double.infinity)
        : 0.0;

    final content = SizedBox(
      height: barHeight + overhang,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: barHeight,
              child: Container(
                margin: EdgeInsets.fromLTRB(16, 0, 16, bottomInset + 10),
                decoration: BoxDecoration(
                  color: context.c.bg,
                  borderRadius: BorderRadius.circular(40),
                  border: Border.all(color: context.c.border),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.18),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(40),
                  child: ColoredBox(
                    color: Colors.transparent,
                    child: Padding(
                      padding: EdgeInsets.zero,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: widget.compact ? 8 : 10),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final slotCount = widget.showCrown
                              ? itemCount + 1
                              : itemCount;
                          final slotWidth = constraints.maxWidth / slotCount;
                          final crownSlot = itemCount ~/ 2;
                           final slotIndex =
                               _centerSelected && widget.centerIcon != null
                               ? crownSlot
                               : widget.showCrown &&
                                   widget.selectedIndex >= crownSlot
                               ? widget.selectedIndex + 1
                               : widget.selectedIndex;
return Stack(
                            children: [
                              if (!widget.compact) AnimatedPositioned(
                                duration: const Duration(milliseconds: 320),
                                curve: Curves.easeOutCubic,
                                left: slotIndex * slotWidth + 4,
                                top: 0,
                                width: slotWidth - 8,
                                height: 56,
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: context.c.brandTint,
                                    borderRadius: BorderRadius.circular(30),
                                    border: Border.all(
                                      color: AppColors.brand.withValues(alpha: 0.35),
                                      width: 1,
                                    ),
                                  ),
                                ),
                              ),
                              Row(
                                children: [
                                  buildItem(0),
                                  buildItem(1),
                                  if (widget.showCrown)
                                    buildCenterSlot(),
                                  for (var i = 2; i < itemCount; i++)
                                    buildItem(i),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (showElevated)
            Positioned(
              // Sits at the top of this (taller) box, which places it the same
              // distance above the bar as before: a 60px button pokes ~38px
              // above, so the offset scales off that reference.
              top: 0,
              left: 0,
              right: 0,
              child: Center(
                child: GestureDetector(
                  onTap: widget.onCrownTap,
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    width: widget.crownSize,
                    height: widget.crownSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: widget.crownImageAsset == null
                          ? context.c.brandTint
                          : null,
                      boxShadow: [
                        BoxShadow(
                          color: activeColor.withOpacity(0.5),
                          blurRadius: 16,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: widget.crownImageAsset != null
                        ? ClipOval(
                            child: Image.asset(
                              widget.crownImageAsset!,
                              width: widget.crownSize,
                              height: widget.crownSize,
                              fit: BoxFit.cover,
                              cacheWidth:
                                  (widget.crownSize *
                                          MediaQuery.devicePixelRatioOf(
                                            context,
                                          ))
                                      .round(),
                            ),
                          )
                        : Icon(
                            widget.crownIcon,
                            color: AppColors.brandDark,
                            size: widget.crownSize * 28 / 60,
                          ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    if (overhang == 0) return RepaintBoundary(child: content);

    // Reports only `barHeight` to the Scaffold (so the body's bottom padding is
    // unchanged) while painting and hit-testing the crown above it.
    return RepaintBoundary(
      child: _OverflowHitTestBox(overflow: overhang, child: content),
    );
  }
}

/// Renders [child] shifted `overflow` pixels above this box's own bounds and,
/// unlike a normal [RenderBox], keeps that overflowing area tappable.
///
/// Needed because the crown button pokes above the nav bar: Flutter rejects any
/// hit outside a box's size, so taps on the top of the button used to fall
/// through to whatever was behind it on the page.
class _OverflowHitTestBox extends SingleChildRenderObjectWidget {
  final double overflow;

  const _OverflowHitTestBox({required this.overflow, required Widget child})
    : super(child: child);

  @override
  _RenderOverflowHitTestBox createRenderObject(BuildContext context) =>
      _RenderOverflowHitTestBox(overflow);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderOverflowHitTestBox renderObject,
  ) {
    renderObject.overflow = overflow;
  }
}

class _RenderOverflowHitTestBox extends RenderShiftedBox {
  _RenderOverflowHitTestBox(this._overflow) : super(null);

  double _overflow;
  double get overflow => _overflow;
  set overflow(double value) {
    if (_overflow == value) return;
    _overflow = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(
      BoxConstraints(
        minWidth: constraints.minWidth,
        maxWidth: constraints.maxWidth,
        maxHeight: double.infinity,
      ),
      parentUsesSize: true,
    );
    (child.parentData as BoxParentData).offset = Offset(0, -_overflow);
    size = constraints.constrain(
      Size(child.size.width, child.size.height - _overflow),
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    // Intentionally skips the `size.contains(position)` guard in
    // RenderBox.hitTest so hits above this box reach the child.
    return result.addWithPaintOffset(
      offset: Offset(0, -_overflow),
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) =>
          child.hitTest(result, position: transformed),
    );
  }
}
