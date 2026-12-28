import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

/// One tab of [FloatingTabBar] (and of AppShell's side rail on a tablet).
class FloatingTab {
  final IconData icon;
  final IconData selectedIcon;
  final String label;

  const FloatingTab({required this.icon, required this.selectedIcon, required this.label});
}

/// The phone's bottom bar, same look as the CRM app: a rounded capsule that
/// floats over the page, with a pill behind the selected tab. The pill slides
/// to the tab you tap, or follows your finger when you drag along the bar and
/// picks the tab you let go on.
///
/// Frosted glass on iPhone / iPad; a solid surface on Android (a blur is costly
/// there) and with iOS "Increase Contrast" on.
///
/// The page scrolls underneath (AppShell's Scaffold has `extendBody`), so every
/// scrolling tab adds `MediaQuery.paddingOf(context).bottom` to its own bottom
/// padding: that is the height this bar covers.
class FloatingTabBar extends StatefulWidget {
  final List<FloatingTab> tabs;
  final int index;
  final ValueChanged<int> onSelect;

  const FloatingTabBar({super.key, required this.tabs, required this.index, required this.onSelect});

  static const height = 58.0;

  @override
  State<FloatingTabBar> createState() => _FloatingTabBarState();
}

class _FloatingTabBarState extends State<FloatingTabBar> with SingleTickerProviderStateMixin {
  // Where the pill is, in tabs (0 = first tab).
  late final AnimationController _pill = AnimationController.unbounded(vsync: this, value: widget.index.toDouble());
  bool _dragging = false;
  int _pressed = -1;

  @override
  void didUpdateWidget(FloatingTabBar old) {
    super.didUpdateWidget(old);
    if (!_dragging && old.index != widget.index) _slideTo(widget.index);
  }

  @override
  void dispose() {
    _pill.dispose();
    super.dispose();
  }

  void _slideTo(int i) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _pill.value = i.toDouble();
      return;
    }
    _pill.animateWith(
      SpringSimulation(const SpringDescription(mass: 1, stiffness: 420, damping: 30), _pill.value, i.toDouble(), 0),
    );
  }

  int _tabAt(double dx, double width) => (dx / (width / widget.tabs.length)).floor().clamp(0, widget.tabs.length - 1);

  void _select(int i) {
    if (i != widget.index) HapticFeedback.selectionClick();
    _slideTo(i);
    widget.onSelect(i);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final frosted = theme.platform == TargetPlatform.iOS && !MediaQuery.highContrastOf(context);
    final bottom = MediaQuery.paddingOf(context).bottom;
    final count = widget.tabs.length;
    final radius = BorderRadius.circular(FloatingTabBar.height / 2);

    final fill = frosted
        ? BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: isDark
                  ? [const Color(0xFF2C2C2E).withValues(alpha: 0.72), const Color(0xFF1C1C1E).withValues(alpha: 0.62)]
                  : [Colors.white.withValues(alpha: 0.82), Colors.white.withValues(alpha: 0.62)],
            ),
            border: Border.all(color: Colors.white.withValues(alpha: isDark ? 0.14 : 0.75), width: 0.8),
          )
        : BoxDecoration(
            borderRadius: radius,
            color: isDark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLowest,
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: isDark ? 0.5 : 0.6), width: 0.8),
          );

    Widget bar = Container(
      height: FloatingTabBar.height,
      decoration: fill,
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth;
          final tabWidth = width / count;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            // Each tab is its own button for a screen reader (see _TabItem).
            excludeFromSemantics: true,
            onTapDown: (d) => setState(() => _pressed = _tabAt(d.localPosition.dx, width)),
            onTapCancel: () => setState(() => _pressed = -1),
            onTapUp: (d) {
              setState(() => _pressed = -1);
              _select(_tabAt(d.localPosition.dx, width));
            },
            onHorizontalDragStart: (_) {
              _dragging = true;
              _pill.stop();
            },
            onHorizontalDragUpdate: (d) {
              final before = _pill.value.round();
              _pill.value = ((d.localPosition.dx - tabWidth / 2) / tabWidth).clamp(0.0, count - 1.0);
              if (_pill.value.round() != before) HapticFeedback.selectionClick();
            },
            onHorizontalDragEnd: (_) {
              _dragging = false;
              _select(_pill.value.round().clamp(0, count - 1));
            },
            onHorizontalDragCancel: () {
              if (!_dragging) return;
              _dragging = false;
              _slideTo(widget.index);
            },
            child: AnimatedBuilder(
              animation: _pill,
              builder: (context, _) {
                final pos = _pill.value;
                // The pill swells a little while it moves, like iOS.
                final moving = ((pos - pos.roundToDouble()).abs() * 2).clamp(0.0, 1.0);
                final grow = lerpDouble(0, 6, moving)!;
                return Stack(
                  children: [
                    Positioned(
                      left: pos * tabWidth + 5 - grow / 2,
                      top: 5 - grow / 4,
                      width: tabWidth - 10 + grow,
                      height: FloatingTabBar.height - 10 + grow / 2,
                      child: _Pill(isDark: isDark, tint: scheme.primary, frosted: frosted),
                    ),
                    Row(
                      children: [
                        for (var i = 0; i < count; i++)
                          Expanded(
                            child: _TabItem(
                              tab: widget.tabs[i],
                              // Lit while the pill is mostly over it.
                              lit: (pos - i).abs() < 0.5,
                              selected: i == widget.index,
                              pressed: _pressed == i,
                              onTap: () => _select(i),
                            ),
                          ),
                      ],
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
    if (frosted) bar = BackdropFilter(filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22), child: bar);

    return Padding(
      // Just above the iPhone's home line, or Android's gesture bar / buttons.
      padding: EdgeInsets.fromLTRB(20, 0, 20, frosted ? (bottom > 0 ? bottom - 6 : 12) : bottom + 10),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.10),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: ClipRRect(borderRadius: radius, child: bar),
          ),
        ),
      ),
    );
  }
}

/// Behind the selected tab: a tinted pill, or a brighter pane with a light rim on frosted glass.
class _Pill extends StatelessWidget {
  final bool isDark;
  final Color tint;
  final bool frosted;

  const _Pill({required this.isDark, required this.tint, required this.frosted});

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(FloatingTabBar.height);
    return DecoratedBox(
      decoration: frosted
          ? BoxDecoration(
              borderRadius: radius,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: isDark
                    ? [Colors.white.withValues(alpha: 0.16), Colors.white.withValues(alpha: 0.07)]
                    : [tint.withValues(alpha: 0.10), tint.withValues(alpha: 0.16)],
              ),
              border: Border.all(color: Colors.white.withValues(alpha: isDark ? 0.22 : 0.9), width: 1),
            )
          : BoxDecoration(borderRadius: radius, color: tint.withValues(alpha: isDark ? 0.22 : 0.12)),
    );
  }
}

class _TabItem extends StatelessWidget {
  final FloatingTab tab;
  final bool lit;
  final bool selected;
  final bool pressed;
  final VoidCallback onTap;

  const _TabItem({
    required this.tab,
    required this.lit,
    required this.selected,
    required this.pressed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = lit ? scheme.primary : scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      label: tab.label,
      onTap: onTap,
      excludeSemantics: true,
      child: AnimatedScale(
        scale: pressed ? 0.9 : 1,
        duration: const Duration(milliseconds: 120),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(lit ? tab.selectedIcon : tab.icon, size: 23, color: color),
              const SizedBox(height: 2),
              // Shrinks rather than cuts: "NC Monitoring" beside three other tabs
              // on a small phone, or a large system font in a fixed-height bar.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  tab.label,
                  maxLines: 1,
                  textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2),
                  style: TextStyle(
                    fontSize: 10.5,
                    height: 1.1,
                    fontWeight: lit ? FontWeight.w700 : FontWeight.w500,
                    color: color,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
