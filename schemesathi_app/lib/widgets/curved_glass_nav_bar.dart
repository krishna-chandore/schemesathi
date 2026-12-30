import 'dart:ui';
import 'package:flutter/material.dart';

class CurvedGlassNavItem {
  final String label;
  final IconData icon;
  final String? badge;

  const CurvedGlassNavItem({
    required this.label,
    required this.icon,
    this.badge,
  });
}

/// Animated curved notch bottom navigation bar with glassmorphism,
/// inspired by modern liquid-notch floating tab bars.
class CurvedGlassNavBar extends StatefulWidget {
  final List<CurvedGlassNavItem> items;
  final int currentIndex;
  final ValueChanged<int> onTap;
  final Color accentColor;
  final Color inactiveColor;

  const CurvedGlassNavBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
    this.accentColor = const Color(0xFF10B981),
    this.inactiveColor = const Color(0xFF94A3B8),
  });

  @override
  State<CurvedGlassNavBar> createState() => _CurvedGlassNavBarState();
}

class _CurvedGlassNavBarState extends State<CurvedGlassNavBar> {
  static const double _barHeight = 64.0;
  static const double _fabSize = 54.0;
  static const double _topOverflow = 22.0;

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.of(context).padding.bottom;
    final totalHeight = _barHeight + _topOverflow + bottomPadding;
    final itemCount = widget.items.length;

    return SizedBox(
      height: totalHeight,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final itemWidth = width / itemCount;

              return TweenAnimationBuilder<double>(
                tween: Tween<double>(end: widget.currentIndex.toDouble()),
                duration: const Duration(milliseconds: 360),
                curve: Curves.easeOutCubic,
                builder: (context, animatedIndex, _) {
                  final centerX = (animatedIndex + 0.5) * itemWidth;

                  return Stack(
                    clipBehavior: Clip.none,
                    alignment: Alignment.bottomCenter,
                    children: [
                      // Curved frosted glass background bar
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: _barHeight + bottomPadding + _topOverflow,
                        child: ClipPath(
                          clipper: _CurvedNotchClipper(
                            centerX: centerX,
                            topOffset: _topOverflow,
                            notchRadius: 34.0,
                            notchDepth: 28.0,
                          ),
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.86),
                                border: Border(
                                  top: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.7),
                                    width: 1.2,
                                  ),
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(alpha: 0.08),
                                    blurRadius: 20,
                                    offset: const Offset(0, -6),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Subtle curve highlight border
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: _barHeight + bottomPadding + _topOverflow,
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _CurvedNotchBorderPainter(
                              centerX: centerX,
                              topOffset: _topOverflow,
                              notchRadius: 34.0,
                              notchDepth: 28.0,
                              borderColor: Colors.white.withValues(alpha: 0.9),
                            ),
                          ),
                        ),
                      ),

                      // Floating active circular glass button
                      Positioned(
                        left: centerX - (_fabSize / 2),
                        top: 2,
                        child: Container(
                          width: _fabSize,
                          height: _fabSize,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.white.withValues(alpha: 0.96),
                            border: Border.all(
                              color: widget.accentColor.withValues(alpha: 0.25),
                              width: 1.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: widget.accentColor.withValues(alpha: 0.28),
                                blurRadius: 16,
                                spreadRadius: 1,
                                offset: const Offset(0, 6),
                              ),
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.06),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Center(
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 220),
                              transitionBuilder: (child, anim) => ScaleTransition(
                                scale: anim,
                                child: FadeTransition(opacity: anim, child: child),
                              ),
                              child: Icon(
                                widget.items[widget.currentIndex].icon,
                                key: ValueKey<int>(widget.currentIndex),
                                color: widget.accentColor,
                                size: 25,
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Row of tappable nav items
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: bottomPadding,
                        height: _barHeight,
                        child: Row(
                          children: List.generate(itemCount, (i) {
                            final item = widget.items[i];
                            final active = i == widget.currentIndex;

                            return Expanded(
                              child: Semantics(
                                button: true,
                                selected: active,
                                label: item.label,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => widget.onTap(i),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      AnimatedOpacity(
                                        opacity: active ? 0.0 : 1.0,
                                        duration: const Duration(milliseconds: 180),
                                        child: Stack(
                                          clipBehavior: Clip.none,
                                          children: [
                                            Icon(
                                              item.icon,
                                              size: 22,
                                              color: widget.inactiveColor,
                                            ),
                                            if (item.badge != null)
                                              Positioned(
                                                top: -3,
                                                right: -6,
                                                child: Container(
                                                  width: 15,
                                                  height: 15,
                                                  decoration: const BoxDecoration(
                                                    color: Color(0xFFEF4444),
                                                    shape: BoxShape.circle,
                                                  ),
                                                  child: Center(
                                                    child: Text(
                                                      item.badge!,
                                                      style: const TextStyle(
                                                        color: Colors.white,
                                                        fontSize: 8,
                                                        fontWeight: FontWeight.w800,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: AnimatedDefaultTextStyle(
                                          duration: const Duration(milliseconds: 200),
                                          style: TextStyle(
                                            fontFamily: 'Plus Jakarta Sans',
                                            fontSize: active ? 10.5 : 10,
                                            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                                            color: active ? widget.accentColor : widget.inactiveColor,
                                          ),
                                          child: Text(item.label),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }),
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}

class _CurvedNotchClipper extends CustomClipper<Path> {
  final double centerX;
  final double topOffset;
  final double notchRadius;
  final double notchDepth;

  _CurvedNotchClipper({
    required this.centerX,
    required this.topOffset,
    required this.notchRadius,
    required this.notchDepth,
  });

  @override
  Path getClip(Size size) {
    final path = Path();
    final spread = notchRadius * 1.45;
    final startX = (centerX - spread).clamp(0.0, size.width);
    final endX = (centerX + spread).clamp(0.0, size.width);

    path.moveTo(0, topOffset);
    path.lineTo(startX, topOffset);

    // Smooth concave curve down into the notch and back up
    path.cubicTo(
      centerX - notchRadius * 0.95,
      topOffset,
      centerX - notchRadius * 0.9,
      topOffset + notchDepth,
      centerX,
      topOffset + notchDepth,
    );
    path.cubicTo(
      centerX + notchRadius * 0.9,
      topOffset + notchDepth,
      centerX + notchRadius * 0.95,
      topOffset,
      endX,
      topOffset,
    );

    path.lineTo(size.width, topOffset);
    path.lineTo(size.width, size.height);
    path.lineTo(0, size.height);
    path.close();
    return path;
  }

  @override
  bool shouldReclip(covariant _CurvedNotchClipper oldClipper) {
    return oldClipper.centerX != centerX ||
        oldClipper.topOffset != topOffset ||
        oldClipper.notchRadius != notchRadius ||
        oldClipper.notchDepth != notchDepth;
  }
}

class _CurvedNotchBorderPainter extends CustomPainter {
  final double centerX;
  final double topOffset;
  final double notchRadius;
  final double notchDepth;
  final Color borderColor;

  _CurvedNotchBorderPainter({
    required this.centerX,
    required this.topOffset,
    required this.notchRadius,
    required this.notchDepth,
    required this.borderColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;

    final path = Path();
    final spread = notchRadius * 1.45;
    final startX = (centerX - spread).clamp(0.0, size.width);
    final endX = (centerX + spread).clamp(0.0, size.width);

    path.moveTo(0, topOffset);
    path.lineTo(startX, topOffset);
    path.cubicTo(
      centerX - notchRadius * 0.95,
      topOffset,
      centerX - notchRadius * 0.9,
      topOffset + notchDepth,
      centerX,
      topOffset + notchDepth,
    );
    path.cubicTo(
      centerX + notchRadius * 0.9,
      topOffset + notchDepth,
      centerX + notchRadius * 0.95,
      topOffset,
      endX,
      topOffset,
    );
    path.lineTo(size.width, topOffset);

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _CurvedNotchBorderPainter oldDelegate) {
    return oldDelegate.centerX != centerX || oldDelegate.borderColor != borderColor;
  }
}
