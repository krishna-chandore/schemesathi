import 'package:flutter/material.dart';

/// Dynamic color & glassmorphism theme for scheme category filters.
/// Currently enabled for Agriculture (green) as the first preview.
/// Once approved, additional categories (Health, Education, etc.) can be added here.
class SchemeCategoryTheme {
  final String name;
  final Color primary;
  final Color accent;
  final Color bgTop;
  final Color bgBottom;
  final Color orbOne;
  final Color orbTwo;
  final Color glassTint;
  final Color borderTint;
  final bool isGlassEnabled;

  const SchemeCategoryTheme({
    required this.name,
    required this.primary,
    required this.accent,
    required this.bgTop,
    required this.bgBottom,
    required this.orbOne,
    required this.orbTwo,
    required this.glassTint,
    required this.borderTint,
    this.isGlassEnabled = false,
  });

  static const SchemeCategoryTheme defaultTheme = SchemeCategoryTheme(
    name: 'Default',
    primary: Color(0xFF3525CD),
    accent: Color(0xFF10B981),
    bgTop: Color(0xFFF7F9FC),
    bgBottom: Color(0xFFF7F9FC),
    orbOne: Color(0x00000000),
    orbTwo: Color(0x00000000),
    glassTint: Color(0xFFFFFFFF),
    borderTint: Color(0xFFE2E8F0),
    isGlassEnabled: false,
  );

  static const SchemeCategoryTheme agricultureTheme = SchemeCategoryTheme(
    name: 'Agriculture',
    primary: Color(0xFF15803D),
    accent: Color(0xFF22C55E),
    bgTop: Color(0xFFDCFCE7),
    bgBottom: Color(0xFFF0FDF4),
    orbOne: Color(0x5516A34A),
    orbTwo: Color(0x4434D399),
    glassTint: Color(0xB8FFFFFF),
    borderTint: Color(0x80FFFFFF),
    isGlassEnabled: true,
  );

  /// Returns the dynamic theme for a given category string.
  /// Only Agriculture uses the glassmorphism theme right now per preview request.
  static SchemeCategoryTheme fromCategory(String? category) {
    if (category == null || category.trim().isEmpty) {
      return defaultTheme;
    }
    final lower = category.toLowerCase();
    if (lower.contains('agri') ||
        lower.contains('farmer') ||
        lower.contains('rural') ||
        lower.contains('krishi') ||
        lower.contains('kisan')) {
      return agricultureTheme;
    }
    return defaultTheme;
  }
}
