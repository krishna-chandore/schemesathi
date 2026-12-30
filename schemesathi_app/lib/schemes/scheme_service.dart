import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../citizen_form/form_service.dart';
import 'package:http/http.dart' as http;

import 'scheme_model.dart';

/// Service responsible for fetching real government schemes from SchemeSathi MongoDB backend.
class SchemeService {
  SchemeService._();
  static final SchemeService instance = SchemeService._();

  static String get baseUrl => FormService.baseUrl;

  Future<List<String>> categories() async {
    final response = await FormService.request('/schemes/categories');
    return List<String>.from(response['categories']);
  }

  /// Fetches schemes stored in MongoDB via the backend `/schemes` endpoint.

  Future<List<SchemeItem>> fetchSchemes({
    String? state,
    String? q,
    String? category,
    String? level,
    int limit = 200,
    int skip = 0,
  }) async {
    try {
      final queryParams = <String, String>{
        'limit': limit.toString(),
        'skip': skip.toString(),
      };
      if (state != null && state.trim().isNotEmpty && state.trim().toLowerCase() != 'all' && state.trim().toLowerCase() != 'all states') {
        queryParams['state'] = state.trim();
      }
      if (q != null && q.trim().isNotEmpty) {
        queryParams['q'] = q.trim();
      }
      if (category != null && category.trim().isNotEmpty && category.trim().toLowerCase() != 'all') {
        queryParams['category'] = category.trim();
      }
      if (level != null && level.trim().isNotEmpty && level.trim().toLowerCase() != 'all' && level.trim().toLowerCase() != '✨ eligible for me') {
        queryParams['level'] = level.trim();
      }

      final uri = Uri.parse('$baseUrl/schemes').replace(queryParameters: queryParams);
      final response = await http.get(uri).timeout(const Duration(seconds: 12));

      if (response.statusCode == 200) {
        return await _parseSchemes(response.bodyBytes);
      }
    } catch (e) {
      debugPrint('SchemeService.fetchSchemes failed: $e');
    }

    throw Exception('Could not load schemes');
  }

  /// Fetches personalized scheme recommendations from /eligibility/recommendations
  /// Returning categorized results: eligible, needs_more_information, application_closed, ineligible.
  Future<Map<String, List<SchemeItem>>> fetchPersonalizedRecommendations({
    String? clerkUserId,
    String? sessionToken,
    String? email,
    String? state,
    int limit = 100,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/eligibility/recommendations');
      final headers = await FormService.headers();
      final Map<String, dynamic> body = {
        'limit': limit,
        'allow_unapproved': false,
      };
      if (state != null && state != 'All States') body['state'] = state;

      final response = await http
          .post(uri, headers: headers, body: jsonEncode(body))
          .timeout(const Duration(seconds: 30));

      if (response.statusCode == 200) {
        final Map<String, dynamic> data = jsonDecode(utf8.decode(response.bodyBytes));
        final Map<String, List<SchemeItem>> result = {
          'eligible': [],
          'needs_more_information': [],
          'application_closed': [],
          'ineligible': [],
        };

        for (final key in result.keys) {
          final list = data[key];
          if (list is List) {
            for (final item in list) {
              if (item is Map<String, dynamic>) {
                final scheme = SchemeItem.fromJson(item);
                if (!scheme.isOfficialListing) result[key]!.add(scheme);
              }
            }
          }
        }
        return result;
      }
    } catch (e) {
      debugPrint('SchemeService.fetchPersonalizedRecommendations failed: $e');
    }
    return {};
  }

  /// Fetches upcoming milestones & reminders for a citizen
  Future<List<Map<String, dynamic>>> fetchUpcomingMilestones({
    String? email,
    String? clerkUserId,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/upcoming-milestones');
      final response = await http.get(uri, headers: await FormService.headers()).timeout(const Duration(seconds: 30));
      if (response.statusCode == 200) {
        final data = jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
        final raw = data['milestones'];
        if (raw is List) {
          return raw.cast<Map<String, dynamic>>();
        }
      }
    } catch (e) {
      debugPrint('SchemeService.fetchUpcomingMilestones failed: $e');
    }
    return [];
  }

  /// Fetches the newest schemes added to the platform from /schemes/latest
  Future<List<SchemeItem>> fetchLatestSchemes({String? state, int limit = 10}) async {
    try {
      final queryParams = <String, String>{
        'limit': limit.toString(),
      };
      if (state != null && state.trim().isNotEmpty && state.trim().toLowerCase() != 'all' && state.trim().toLowerCase() != 'all states') {
        queryParams['state'] = state.trim();
      }

      final uri = Uri.parse('$baseUrl/schemes/latest').replace(queryParameters: queryParams);
      final response = await http.get(uri).timeout(const Duration(seconds: 10));

      if (response.statusCode == 200) {
        return await _parseSchemes(response.bodyBytes);
      }
    } catch (e) {
      debugPrint('SchemeService.fetchLatestSchemes failed: $e');
    }
    return [];
  }

  static Future<List<SchemeItem>> _parseSchemes(Uint8List bytes) async {
    // Avoid starting an isolate for a short search result.
    if (bytes.length < 16 * 1024) return _decodeSchemes(bytes);
    return compute(_decodeSchemes, bytes);
  }

  static List<SchemeItem> _decodeSchemes(Uint8List bodyBytes) {
    // A partial page would corrupt the offset used for the next request.
    final Map<String, dynamic> body = jsonDecode(utf8.decode(bodyBytes));
    final rows = body['schemes'] as List;
    return rows.cast<Map<String, dynamic>>().map(SchemeItem.fromJson).toList();
  }

  /// Fetches the list of states present in the database.
  Future<List<String>> fetchStates() async {
    try {
      final uri = Uri.parse('$baseUrl/schemes/states');
      final response = await http.get(uri).timeout(const Duration(seconds: 12));
      if (response.statusCode == 200) {
        final body = jsonDecode(utf8.decode(response.bodyBytes));
        final dynamic rawStates = body['states'];
        if (rawStates is List) {
          return rawStates.map((e) => e.toString()).toList();
        }
      }
    } catch (_) {}
    return [];
  }

  /// Fetches personalized notifications (alerts, milestones, newly released schemes).
  Future<Map<String, dynamic>> fetchNotifications({
    String? email,
    String? clerkUserId,
    String? state,
  }) async {
    try {
      final uri = Uri.parse('$baseUrl/notifications');
      final response = await http.get(uri, headers: await FormService.headers()).timeout(const Duration(seconds: 30));
      if (response.statusCode == 200) {
        final Map<String, dynamic> body = jsonDecode(utf8.decode(response.bodyBytes));
        return body;
      }
    } catch (e) {
      debugPrint('SchemeService.fetchNotifications failed: $e');
    }
    return {'notifications': [], 'unread_count': 0, 'total': 0};
  }

  /// Fetches the count of schemes in the database.
  Future<int?> fetchSchemeCount({
    String? state,
    String? q,
    String? category,
    String? level,
  }) async {
    try {
      final queryParams = <String, String>{};
      if (state != null && state.trim().isNotEmpty && state.trim().toLowerCase() != 'all' && state.trim().toLowerCase() != 'all states') {
        queryParams['state'] = state.trim();
      }
      if (q != null && q.trim().isNotEmpty) {
        queryParams['q'] = q.trim();
      }
      if (category != null && category.trim().isNotEmpty && category.trim().toLowerCase() != 'all') {
        queryParams['category'] = category.trim();
      }
      if (level != null && level.trim().isNotEmpty && level.trim().toLowerCase() != 'all' && level.trim().toLowerCase() != '✨ eligible for me') {
        queryParams['level'] = level.trim();
      }
      final uri = Uri.parse('$baseUrl/schemes/count').replace(queryParameters: queryParams);
      final response = await http.get(uri).timeout(const Duration(seconds: 12));
      if (response.statusCode == 200) {
        final body = jsonDecode(response.body);
        return body['count'] as int?;
      }
    } catch (_) {}
    return null;
  }

  /// Fetches structured rules metadata for an official reviewed scheme from `GET /schemes/{scheme_key}/rules`.
  /// Returns `null` when a directory listing has no structured rule (HTTP 404/409).
  Future<Map<String, dynamic>?> fetchSchemeRules(String schemeKey) async {
    final safeKey = Uri.encodeComponent(schemeKey.trim());
    if (safeKey.isEmpty) return null;
    try {
      final uri = Uri.parse('$baseUrl/schemes/$safeKey/rules');
      final response = await http.get(uri).timeout(const Duration(seconds: 12));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        if (decoded is Map<String, dynamic>) {
          return decoded;
        }
      }
    } catch (e) {
      debugPrint('SchemeService.fetchSchemeRules failed: $e');
    }
    return null;
  }

  /// In-memory translation cache: language -> (original -> translated).
  final Map<String, Map<String, String>> _translationCache = {};

  /// Returns a cached translation if already fetched, otherwise returns [text].
  String getCachedTranslation(String text, String targetLanguage) {
    if (targetLanguage.isEmpty || targetLanguage == 'English') return text;
    return _translationCache[targetLanguage]?[text] ?? text;
  }

  /// Translates a batch of scheme strings using `POST /translate` (Gemini-backed with caching).
  Future<Map<String, String>> translateTexts(
    List<String> texts,
    String targetLanguage,
  ) async {
    if (targetLanguage.isEmpty || targetLanguage == 'English') {
      return {for (final t in texts) t: t};
    }
    final langCache = _translationCache.putIfAbsent(targetLanguage, () => {});
    final missing = texts
        .where((t) => t.trim().isNotEmpty && !langCache.containsKey(t))
        .toSet()
        .toList();

    if (missing.isEmpty) {
      return {for (final t in texts) t: langCache[t] ?? t};
    }

    try {
      final uri = Uri.parse('$baseUrl/translate');
      final response = await http
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'texts': missing.take(120).toList(),
              'target_language': targetLanguage,
            }),
          )
          .timeout(const Duration(seconds: 30));

      if (response.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        final translations = decoded is Map<String, dynamic>
            ? decoded['translations']
            : null;
        if (translations is Map) {
          translations.forEach((k, v) {
            if (k is String && v is String && v.trim().isNotEmpty) {
              langCache[k] = v.trim();
            }
          });
        }
      }
    } catch (e) {
      debugPrint('SchemeService.translateTexts failed: $e');
    }

    return {for (final t in texts) t: langCache[t] ?? t};
  }
}
