import 'package:flutter/material.dart';

/// Friendly illustrative vector icons (Style 4) for SchemeSathi categories.
/// Matches the playful outlined + shaded isometric style using pure Flutter
/// CustomPainters so they stay razor-sharp at any DPI with zero asset overhead.
class CategoryIllustrativeIcon extends StatelessWidget {
  final String categoryQuery;
  final IconData fallbackIcon;
  final Color fallbackColor;
  final double size;

  const CategoryIllustrativeIcon({
    super.key,
    required this.categoryQuery,
    required this.fallbackIcon,
    required this.fallbackColor,
    this.size = 38,
  });

  @override
  Widget build(BuildContext context) {
    final q = categoryQuery.toLowerCase();
    CustomPainter? painter;

    if (q.contains('agri') || q.contains('farm') || q.contains('rural')) {
      painter = _AgriculturePainter();
    } else if (q.contains('edu') || q.contains('student') || q.contains('school')) {
      painter = _EducationPainter();
    } else if (q.contains('women') || q.contains('child')) {
      painter = _WomenChildPainter();
    } else if (q.contains('senior') || q.contains('elder') || q.contains('pension') || q.contains('social welfare')) {
      painter = _SeniorPainter();
    } else if (q.contains('health') || q.contains('insur') || q.contains('medical')) {
      painter = _HealthPainter();
    } else if (q.contains('employ') || q.contains('skill') || q.contains('job')) {
      painter = _EmploymentPainter();
    } else if (q.contains('hous') || q.contains('urban') || q.contains('shelter')) {
      painter = _HousingPainter();
    } else if (q.contains('business') || q.contains('startup') || q.contains('msme')) {
      painter = _BusinessPainter();
    }

    if (painter == null) {
      return Icon(fallbackIcon, color: fallbackColor, size: size * 0.62);
    }

    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: painter),
    );
  }
}

Paint _stroke(Color color, double width) => Paint()
  ..color = color
  ..style = PaintingStyle.stroke
  ..strokeWidth = width
  ..strokeCap = StrokeCap.round
  ..strokeJoin = StrokeJoin.round;

Paint _fill(Color color) => Paint()
  ..color = color
  ..style = PaintingStyle.fill;

// 1. Agriculture & Farmers
class _AgriculturePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    // Soil mound
    final soil = Path()
      ..moveTo(s * 0.14, s * 0.80)
      ..quadraticBezierTo(s * 0.50, s * 0.64, s * 0.86, s * 0.80)
      ..quadraticBezierTo(s * 0.50, s * 0.86, s * 0.14, s * 0.80);
    canvas.drawPath(soil, _fill(const Color(0xFFB47B4E)));
    canvas.drawPath(soil, _stroke(const Color(0xFF4A2E19), s * 0.04));

    // Stem
    final stem = Path()
      ..moveTo(s * 0.50, s * 0.72)
      ..quadraticBezierTo(s * 0.48, s * 0.48, s * 0.54, s * 0.34);
    canvas.drawPath(stem, _stroke(const Color(0xFF166534), s * 0.055));

    // Left leaf
    final leftLeaf = Path()
      ..moveTo(s * 0.49, s * 0.52)
      ..quadraticBezierTo(s * 0.20, s * 0.48, s * 0.18, s * 0.28)
      ..quadraticBezierTo(s * 0.40, s * 0.28, s * 0.49, s * 0.52);
    canvas.drawPath(leftLeaf, _fill(const Color(0xFF4ADE80)));
    canvas.drawPath(leftLeaf, _stroke(const Color(0xFF14532D), s * 0.04));

    // Right leaf
    final rightLeaf = Path()
      ..moveTo(s * 0.51, s * 0.48)
      ..quadraticBezierTo(s * 0.60, s * 0.20, s * 0.84, s * 0.18)
      ..quadraticBezierTo(s * 0.82, s * 0.46, s * 0.51, s * 0.48);
    canvas.drawPath(rightLeaf, _fill(const Color(0xFF22C55E)));
    canvas.drawPath(rightLeaf, _stroke(const Color(0xFF14532D), s * 0.04));

    // Leaf vein
    canvas.drawLine(
      Offset(s * 0.54, s * 0.44),
      Offset(s * 0.74, s * 0.26),
      _stroke(const Color(0xFFBBF7D0), s * 0.025),
    );

    // Sparkles
    canvas.drawCircle(Offset(s * 0.28, s * 0.18), s * 0.03, _fill(const Color(0xFF4ADE80)));
    canvas.drawCircle(Offset(s * 0.86, s * 0.56), s * 0.025, _fill(const Color(0xFF22C55E)));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 2. Students & Education
class _EducationPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    // Open book base
    final book = Path()
      ..moveTo(s * 0.18, s * 0.68)
      ..lineTo(s * 0.50, s * 0.78)
      ..lineTo(s * 0.80, s * 0.68)
      ..lineTo(s * 0.80, s * 0.78)
      ..lineTo(s * 0.50, s * 0.88)
      ..lineTo(s * 0.18, s * 0.78)
      ..close();
    canvas.drawPath(book, _fill(const Color(0xFFDBEAFE)));
    canvas.drawPath(book, _stroke(const Color(0xFF1E3A8A), s * 0.038));

    // Cap body
    final capBase = Path()
      ..moveTo(s * 0.28, s * 0.44)
      ..lineTo(s * 0.28, s * 0.60)
      ..quadraticBezierTo(s * 0.50, s * 0.70, s * 0.72, s * 0.60)
      ..lineTo(s * 0.72, s * 0.44)
      ..close();
    canvas.drawPath(capBase, _fill(const Color(0xFF3B82F6)));
    canvas.drawPath(capBase, _stroke(const Color(0xFF1E3A8A), s * 0.04));

    // Mortarboard diamond
    final top = Path()
      ..moveTo(s * 0.50, s * 0.18)
      ..lineTo(s * 0.90, s * 0.36)
      ..lineTo(s * 0.50, s * 0.54)
      ..lineTo(s * 0.10, s * 0.36)
      ..close();
    canvas.drawPath(top, _fill(const Color(0xFF60A5FA)));
    canvas.drawPath(top, _stroke(const Color(0xFF1E3A8A), s * 0.04));

    // Tassel
    canvas.drawLine(
      Offset(s * 0.82, s * 0.39),
      Offset(s * 0.82, s * 0.66),
      _stroke(const Color(0xFF1E3A8A), s * 0.035),
    );
    canvas.drawCircle(Offset(s * 0.82, s * 0.68), s * 0.055, _fill(const Color(0xFFFBBF24)));
    canvas.drawCircle(Offset(s * 0.82, s * 0.68), s * 0.055, _stroke(const Color(0xFF78350F), s * 0.03));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 3. Women & Child Welfare
class _WomenChildPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    // Mother hair
    canvas.drawCircle(Offset(s * 0.36, s * 0.32), s * 0.17, _fill(const Color(0xFF9A3412)));
    // Mother shoulders
    final mom = RRect.fromRectAndCorners(
      Rect.fromLTWH(s * 0.16, s * 0.48, s * 0.40, s * 0.34),
      topLeft: Radius.circular(s * 0.18),
      topRight: Radius.circular(s * 0.18),
      bottomLeft: Radius.circular(s * 0.06),
      bottomRight: Radius.circular(s * 0.06),
    );
    canvas.drawRRect(mom, _fill(const Color(0xFFFB7185)));
    canvas.drawRRect(mom, _stroke(const Color(0xFF881337), s * 0.038));
    // Mother face
    canvas.drawCircle(Offset(s * 0.36, s * 0.34), s * 0.115, _fill(const Color(0xFFFED7AA)));
    canvas.drawCircle(Offset(s * 0.36, s * 0.34), s * 0.115, _stroke(const Color(0xFF881337), s * 0.035));

    // Child 2 (right)
    final c2 = RRect.fromRectAndCorners(
      Rect.fromLTWH(s * 0.58, s * 0.54, s * 0.28, s * 0.28),
      topLeft: Radius.circular(s * 0.14),
      topRight: Radius.circular(s * 0.14),
      bottomLeft: Radius.circular(s * 0.05),
      bottomRight: Radius.circular(s * 0.05),
    );
    canvas.drawRRect(c2, _fill(const Color(0xFFFBBF24)));
    canvas.drawRRect(c2, _stroke(const Color(0xFF881337), s * 0.036));
    canvas.drawCircle(Offset(s * 0.72, s * 0.42), s * 0.10, _fill(const Color(0xFFFED7AA)));
    canvas.drawCircle(Offset(s * 0.72, s * 0.42), s * 0.10, _stroke(const Color(0xFF881337), s * 0.034));

    // Baby (front center)
    canvas.drawCircle(Offset(s * 0.48, s * 0.66), s * 0.09, _fill(const Color(0xFFFED7AA)));
    canvas.drawCircle(Offset(s * 0.48, s * 0.66), s * 0.09, _stroke(const Color(0xFF881337), s * 0.034));
    final babyBody = RRect.fromRectAndRadius(
      Rect.fromLTWH(s * 0.38, s * 0.74, s * 0.20, s * 0.12),
      Radius.circular(s * 0.06),
    );
    canvas.drawRRect(babyBody, _fill(const Color(0xFFF472B6)));
    canvas.drawRRect(babyBody, _stroke(const Color(0xFF881337), s * 0.034));

    // Care sparks
    canvas.drawLine(Offset(s * 0.76, s * 0.20), Offset(s * 0.80, s * 0.12), _stroke(const Color(0xFFFB7185), s * 0.03));
    canvas.drawLine(Offset(s * 0.84, s * 0.26), Offset(s * 0.90, s * 0.21), _stroke(const Color(0xFFFB7185), s * 0.03));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 4. Senior Citizens
class _SeniorPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    // Head
    canvas.drawCircle(Offset(s * 0.44, s * 0.22), s * 0.105, _fill(const Color(0xFFFCD34D)));
    canvas.drawCircle(Offset(s * 0.44, s * 0.22), s * 0.105, _stroke(const Color(0xFF78350F), s * 0.038));

    // Curved back/body
    final body = Path()
      ..moveTo(s * 0.36, s * 0.36)
      ..quadraticBezierTo(s * 0.56, s * 0.40, s * 0.54, s * 0.62)
      ..lineTo(s * 0.56, s * 0.84)
      ..lineTo(s * 0.46, s * 0.84)
      ..lineTo(s * 0.44, s * 0.62)
      ..lineTo(s * 0.30, s * 0.84)
      ..lineTo(s * 0.22, s * 0.82)
      ..lineTo(s * 0.34, s * 0.56)
      ..quadraticBezierTo(s * 0.26, s * 0.42, s * 0.36, s * 0.36);
    canvas.drawPath(body, _fill(const Color(0xFFF59E0B)));
    canvas.drawPath(body, _stroke(const Color(0xFF78350F), s * 0.038));

    // Arm & cane
    canvas.drawLine(Offset(s * 0.48, s * 0.44), Offset(s * 0.68, s * 0.54), _stroke(const Color(0xFF78350F), s * 0.04));
    final cane = Path()
      ..moveTo(s * 0.66, s * 0.54)
      ..quadraticBezierTo(s * 0.72, s * 0.46, s * 0.74, s * 0.58)
      ..lineTo(s * 0.74, s * 0.86);
    canvas.drawPath(cane, _stroke(const Color(0xFF78350F), s * 0.045));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 5. Health & Insurance
class _HealthPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final heart = Path()
      ..moveTo(s * 0.50, s * 0.84)
      ..cubicTo(s * 0.10, s * 0.58, s * 0.10, s * 0.22, s * 0.34, s * 0.22)
      ..cubicTo(s * 0.44, s * 0.22, s * 0.50, s * 0.30, s * 0.50, s * 0.34)
      ..cubicTo(s * 0.50, s * 0.30, s * 0.56, s * 0.22, s * 0.66, s * 0.22)
      ..cubicTo(s * 0.90, s * 0.22, s * 0.90, s * 0.58, s * 0.50, s * 0.84);
    canvas.drawPath(heart, _fill(const Color(0xFFFB7185)));
    canvas.drawPath(heart, _stroke(const Color(0xFF9F1239), s * 0.042));

    // ECG pulse line
    final ecg = Path()
      ..moveTo(s * 0.18, s * 0.50)
      ..lineTo(s * 0.34, s * 0.50)
      ..lineTo(s * 0.41, s * 0.36)
      ..lineTo(s * 0.50, s * 0.64)
      ..lineTo(s * 0.58, s * 0.42)
      ..lineTo(s * 0.64, s * 0.50)
      ..lineTo(s * 0.82, s * 0.50);
    canvas.drawPath(ecg, _stroke(Colors.white, s * 0.055));

    // Pulse spark
    canvas.drawLine(Offset(s * 0.82, s * 0.20), Offset(s * 0.88, s * 0.13), _stroke(const Color(0xFFFB7185), s * 0.032));
    canvas.drawLine(Offset(s * 0.88, s * 0.28), Offset(s * 0.95, s * 0.24), _stroke(const Color(0xFFFB7185), s * 0.032));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 6. Employment & Skills
class _EmploymentPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    // Handle
    final handle = RRect.fromRectAndCorners(
      Rect.fromLTWH(s * 0.34, s * 0.18, s * 0.32, s * 0.18),
      topLeft: Radius.circular(s * 0.08),
      topRight: Radius.circular(s * 0.08),
    );
    canvas.drawRRect(handle, _stroke(const Color(0xFF4C1D95), s * 0.05));

    // Main briefcase body
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(s * 0.14, s * 0.32, s * 0.72, s * 0.50),
      Radius.circular(s * 0.10),
    );
    canvas.drawRRect(body, _fill(const Color(0xFFA78BFA)));
    canvas.drawRRect(body, _stroke(const Color(0xFF4C1D95), s * 0.042));

    // Flap line
    final flap = Path()
      ..moveTo(s * 0.14, s * 0.48)
      ..quadraticBezierTo(s * 0.50, s * 0.60, s * 0.86, s * 0.48);
    canvas.drawPath(flap, _stroke(const Color(0xFF4C1D95), s * 0.038));

    // Center clasp
    final clasp = RRect.fromRectAndRadius(
      Rect.fromLTWH(s * 0.43, s * 0.49, s * 0.14, s * 0.12),
      Radius.circular(s * 0.03),
    );
    canvas.drawRRect(clasp, _fill(const Color(0xFFEDE9FE)));
    canvas.drawRRect(clasp, _stroke(const Color(0xFF4C1D95), s * 0.035));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 7. Housing & Urban Dev.
class _HousingPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    // Tall building behind
    final bld = RRect.fromRectAndCorners(
      Rect.fromLTWH(s * 0.52, s * 0.20, s * 0.30, s * 0.62),
      topLeft: Radius.circular(s * 0.04),
      topRight: Radius.circular(s * 0.04),
    );
    canvas.drawRRect(bld, _fill(const Color(0xFFBAE6FD)));
    canvas.drawRRect(bld, _stroke(const Color(0xFF0C4A6E), s * 0.036));

    // House body
    final house = RRect.fromRectAndCorners(
      Rect.fromLTWH(s * 0.16, s * 0.48, s * 0.44, s * 0.34),
      bottomLeft: Radius.circular(s * 0.04),
      bottomRight: Radius.circular(s * 0.04),
    );
    canvas.drawRRect(house, _fill(const Color(0xFFF0F9FF)));
    canvas.drawRRect(house, _stroke(const Color(0xFF0C4A6E), s * 0.038));

    // Roof
    final roof = Path()
      ..moveTo(s * 0.10, s * 0.50)
      ..lineTo(s * 0.38, s * 0.26)
      ..lineTo(s * 0.66, s * 0.50)
      ..close();
    canvas.drawPath(roof, _fill(const Color(0xFF38BDF8)));
    canvas.drawPath(roof, _stroke(const Color(0xFF0C4A6E), s * 0.038));

    // Door
    final door = RRect.fromRectAndCorners(
      Rect.fromLTWH(s * 0.31, s * 0.62, s * 0.14, s * 0.20),
      topLeft: Radius.circular(s * 0.04),
      topRight: Radius.circular(s * 0.04),
    );
    canvas.drawRRect(door, _fill(const Color(0xFF0EA5E9)));
    canvas.drawRRect(door, _stroke(const Color(0xFF0C4A6E), s * 0.032));

    // Green bush
    canvas.drawCircle(Offset(s * 0.78, s * 0.76), s * 0.09, _fill(const Color(0xFF4ADE80)));
    canvas.drawCircle(Offset(s * 0.78, s * 0.76), s * 0.09, _stroke(const Color(0xFF14532D), s * 0.032));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// 8. Business & Startups
class _BusinessPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    // Rising bars
    final bars = [
      Rect.fromLTWH(s * 0.18, s * 0.66, s * 0.12, s * 0.18),
      Rect.fromLTWH(s * 0.36, s * 0.56, s * 0.12, s * 0.28),
      Rect.fromLTWH(s * 0.54, s * 0.44, s * 0.12, s * 0.40),
      Rect.fromLTWH(s * 0.72, s * 0.34, s * 0.12, s * 0.50),
    ];
    for (final rect in bars) {
      final rr = RRect.fromRectAndRadius(rect, Radius.circular(s * 0.03));
      canvas.drawRRect(rr, _fill(const Color(0xFF93C5FD)));
      canvas.drawRRect(rr, _stroke(const Color(0xFF1E3A8A), s * 0.032));
    }

    // Upward trend arrow
    final arrow = Path()
      ..moveTo(s * 0.14, s * 0.56)
      ..lineTo(s * 0.42, s * 0.34)
      ..lineTo(s * 0.56, s * 0.42)
      ..lineTo(s * 0.84, s * 0.18);
    canvas.drawPath(arrow, _stroke(const Color(0xFF6366F1), s * 0.08));
    canvas.drawPath(arrow, _stroke(const Color(0xFF312E81), s * 0.03));

    final head = Path()
      ..moveTo(s * 0.68, s * 0.18)
      ..lineTo(s * 0.86, s * 0.16)
      ..lineTo(s * 0.84, s * 0.34)
      ..close();
    canvas.drawPath(head, _fill(const Color(0xFF818CF8)));
    canvas.drawPath(head, _stroke(const Color(0xFF312E81), s * 0.03));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
