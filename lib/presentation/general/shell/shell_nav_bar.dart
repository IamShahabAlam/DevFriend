import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/config/tokens.dart';

class ShellNavItem {
  const ShellNavItem(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// Floating bottom bar for the shell tabs: a rounded surface with a hairline border, and a soft
/// tinted pill that glides to the selected tab while its icon fills in.
class ShellNavBar extends StatelessWidget {
  const ShellNavBar({super.key, required this.items, required this.index, required this.onSelected});

  final List<ShellNavItem> items;
  final int index;
  final ValueChanged<int> onSelected;

  static const _barHeight = 64.0;
  static const _inset = 6.0;
  static const _motion = Duration(milliseconds: 340);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(24);
    final bottom = math.max(MediaQuery.paddingOf(context).bottom, 12.0);
    // Tab labels grow up to 130 %: enough to read, without breaking a 320 px wide bar.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, 4, 16, bottom),
        child: Container(
          height: _barHeight,
          decoration: BoxDecoration(
            color: context.df.surface,
            borderRadius: radius,
            border: Border.all(color: context.df.border),
            boxShadow: dark
                ? null
                : [
                    BoxShadow(color: context.cs.shadow.withValues(alpha: 0.07), blurRadius: 24, offset: const Offset(0, 8)),
                    BoxShadow(color: context.cs.shadow.withValues(alpha: 0.04), blurRadius: 4, offset: const Offset(0, 1)),
                  ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Padding(
              padding: const EdgeInsets.all(_inset),
              child: LayoutBuilder(builder: (context, c) {
                final w = c.maxWidth / items.length;
                return Stack(
                  children: [
                    AnimatedPositioned(
                      duration: _motion,
                      curve: Curves.easeOutCubic,
                      left: w * index,
                      top: 0,
                      bottom: 0,
                      width: w,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: context.cs.primary.withValues(alpha: dark ? 0.16 : 0.09),
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                    ),
                    Row(
                      children: [
                        for (var i = 0; i < items.length; i++)
                          Expanded(
                            child: _NavItem(
                              item: items[i],
                              selected: i == index,
                              onTap: () {
                                if (i == index) return;
                                HapticFeedback.selectionClick();
                                onSelected(i);
                              },
                            ),
                          ),
                      ],
                    ),
                  ],
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({required this.item, required this.selected, required this.onTap});
  final ShellNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? context.cs.primary : context.df.textMuted;
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        // The gliding pill is the feedback; no ripple over it.
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOutBack,
              transitionBuilder: (child, a) => FadeTransition(opacity: a, child: ScaleTransition(scale: Tween(begin: 0.8, end: 1.0).animate(a), child: child)),
              child: Icon(selected ? item.selectedIcon : item.icon, key: ValueKey(selected), color: color, size: 24),
            ),
            const SizedBox(height: 3),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 200),
                  style: TextStyle(
                    fontFamily: DfTokens.fontFamily,
                    fontSize: 11.5,
                    height: 1.2,
                    letterSpacing: 0.1,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: color,
                  ),
                  child: Text(item.label, maxLines: 1),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
