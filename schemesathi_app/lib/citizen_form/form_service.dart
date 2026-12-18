import 'dart:math';

import '../auth/auth.dart';

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class CitizenFormData {
  // Step 1: Personal Details
  final String fullName;
  final String dob;
  final String gender;
  final String maritalStatus;

  // Step 2: Residence Details
  final String state;
  final String district;
  final String tehsil;
  final String areaType;
  final String domicileStatus;
  final bool? localResidenceOutside;
  final String familyId;

  // Step 3: Occupation & Study
  final String occupation;
  final String studyLevel;
  final String educationCourse;
  final String institutionType;
  final String schoolOrCollegeName;

  // Step 4: Special Eligibility
  final String socialCategory;
  final String casteCertificateStatus;
  final String pwdStatus;
  final String minorityStatus;
  final String incomeCertificateStatus;

  // Step 5: Documents & Review
  final List<String> documents;

  // App settings & backward compatibility
  final String language;
  final String? email;
  final String? clerkUserId;
  final String? annualIncome;
  final int? householdSize;
  final String? tenthBoard;
  final String? tenthMarks;
  final String? twelfthBoard;
  final String? twelfthMarks;
  final String? twelfthStream;

  CitizenFormData({
    required this.fullName,
    required this.dob,
    this.gender = '',
    this.maritalStatus = '',
    this.state = '',
    this.district = '',
    this.tehsil = '',
    this.areaType = '',
    this.domicileStatus = '',
    this.localResidenceOutside,
    this.familyId = '',
    required this.occupation,
    this.studyLevel = '',
    this.educationCourse = '',
    this.institutionType = '',
    this.schoolOrCollegeName = '',
    this.socialCategory = '',
    this.casteCertificateStatus = '',
    this.pwdStatus = '',
    this.minorityStatus = '',
    this.incomeCertificateStatus = '',
    this.documents = const [],
    this.language = '',
    this.email,
    this.clerkUserId,
    this.annualIncome,
    this.householdSize,
    this.tenthBoard,
    this.tenthMarks,
    this.twelfthBoard,
    this.twelfthMarks,
    this.twelfthStream,
  });

  Map<String, dynamic> toJson() {
    return {
      'full_name': fullName,
      'dob': dob,
      'gender': gender,
      'marital_status': maritalStatus,
      'state': state,
      'district': district,
      'tehsil': tehsil,
      'area_type': areaType,
      'domicile_status': domicileStatus,
      'local_residence_outside': localResidenceOutside,
      'household_size': householdSize,
      'occupation': occupation,
      'study_level': studyLevel,
      'education_course': educationCourse,
      'institution_type': institutionType,
      'school_or_college_name': schoolOrCollegeName,
      'social_category': socialCategory,
      'caste_certificate_status': casteCertificateStatus,
      'pwd_status': pwdStatus,
      'minority_status': minorityStatus,
      'income_certificate_status': incomeCertificateStatus,
      'documents': documents,
      'language': language,
      if (email != null && email!.isNotEmpty) 'email': email,
      if (clerkUserId != null && clerkUserId!.isNotEmpty)
        'clerk_user_id': clerkUserId,
      if (annualIncome != null) 'annual_income': annualIncome,
      if (tenthBoard != null) 'tenth_board': tenthBoard,
      if (tenthMarks != null) 'tenth_marks': tenthMarks,
      if (twelfthBoard != null) 'twelfth_board': twelfthBoard,
      if (twelfthMarks != null) 'twelfth_marks': twelfthMarks,
      if (twelfthStream != null) 'twelfth_stream': twelfthStream,
    };
  }
}

class FormService {
  FormService._();
  static final FormService instance = FormService._();

  static String? cachedUserState;
  static String get baseUrl {
    const build = String.fromEnvironment('BACKEND_URL');
    final configured = build.isNotEmpty
        ? build
        : (dotenv.isInitialized ? dotenv.maybeGet('BACKEND_URL') : null);
    if (configured != null && configured.trim().isNotEmpty) {
      return configured.trim().replaceFirst(RegExp(r'/+$'), '');
    }
    return !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? 'http://10.0.2.2:8001'
        : 'http://127.0.0.1:8001';
  }

  static Future<String>? _guest;
  static Future<String> _guestToken() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('guest_session');
    if (saved != null) return saved;
    final random = Random.secure();
    final token = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    if (!await prefs.setString('guest_session', token)) {
      throw StateError('Session storage unavailable');
    }
    return token;
  }

  static Future<void> clearSession() async {
    final prefs = await SharedPreferences.getInstance();
    final key = await _currentAccountKeyIfAny(prefs);
    if (key != null) {
      await prefs.remove('draft_extras::$key');
    }
    await prefs.remove('guest_session');
    await prefs.remove('user_state');
    cachedUserState = null;
    _guest = null;
  }

  static Future<String?> _currentAccountKeyIfAny(SharedPreferences prefs) async {
    final auth = ClerkAuthService.instance;
    final uid = auth.clerkUserId?.trim();
    if (uid != null && uid.isNotEmpty) return 'user:$uid';
    final email = auth.userEmail?.trim().toLowerCase();
    if ((auth.isSignedIn) && email != null && email.isNotEmpty) {
      return 'email:$email';
    }
    final guest = prefs.getString('guest_session');
    if (guest != null && guest.isNotEmpty) return 'guest:$guest';
    return null;
  }

  /// Unique session key scoping draft-only UI preferences to the active
  /// signed-in or guest account without cross-account leakage.
  static Future<String> currentAccountKey() async {
    final auth = ClerkAuthService.instance;
    final uid = auth.clerkUserId?.trim();
    if (uid != null && uid.isNotEmpty) return 'user:$uid';
    final email = auth.userEmail?.trim().toLowerCase();
    if (auth.isSignedIn && email != null && email.isNotEmpty) {
      return 'email:$email';
    }
    return 'guest:${await (_guest ??= _guestToken())}';
  }

  static Future<void> saveDraftExtras(Map<String, dynamic> extras) async {
    final prefs = await SharedPreferences.getInstance();
    final key = await currentAccountKey();
    await prefs.setString('draft_extras::$key', jsonEncode(extras));
  }

  static Future<Map<String, dynamic>?> loadDraftExtras() async {
    final prefs = await SharedPreferences.getInstance();
    final key = await currentAccountKey();
    final raw = prefs.getString('draft_extras::$key');
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return null;
  }

  static Future<void> clearDraftExtras() async {
    final prefs = await SharedPreferences.getInstance();
    final key = await currentAccountKey();
    await prefs.remove('draft_extras::$key');
  }

  static Future<Map<String, String>> headers() async {
    final auth = ClerkAuthService.instance;
    return {
      'Content-Type': 'application/json',
      if (auth.isSignedIn || auth.clerkUserId != null)
        'Authorization': 'Bearer ${await auth.currentToken()}'
      else
        'X-Guest-Token': await (_guest ??= _guestToken()),
    };
  }

  static Future<Map<String, dynamic>> request(
    String path, {
    Map<String, dynamic>? post,
  }) async {
    final url = Uri.parse('$baseUrl$path');
    final h = await headers();
    final response =
        await (post == null
                ? http.get(url, headers: h)
                : http.post(url, headers: h, body: jsonEncode(post)))
            .timeout(Duration(seconds: path.endsWith('/ask') ? 120 : 30));
    if (response.statusCode != 200) {
      throw Exception(
        'Service unavailable (${response.statusCode}). Please retry.',
      );
    }
    return jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
  }

  Future<bool> checkProfile(String email) => isProfileCompletedLocally(email);

  /// Checks whether the current session owns a submitted profile.
  /// Returns `null` when the check fails due to a transient network/server error
  /// so callers can offer Retry rather than misclassifying returning users.
  Future<bool?> checkProfileStatus() async {
    try {
      return (await request('/profile'))['exists'] == true;
    } catch (_) {
      return null;
    }
  }

  Future<bool> isProfileCompletedLocally([String? email]) async {
    return (await checkProfileStatus()) == true;
  }

  Future<String?> fetchUserProfileState({String? email, String? name}) async =>
      (await fetchFullProfile())?['state']?.toString();

  /// Submits the citizen profile data to the backend.
  Future<Map<String, dynamic>> submitCitizenProfile(
    CitizenFormData data,
  ) async {
    final url = Uri.parse('$baseUrl/submit');

    final response = await http
        .post(url, headers: await headers(), body: jsonEncode(data.toJson()))
        .timeout(
          const Duration(seconds: 10),
          onTimeout: () => throw Exception(
            'Connection timed out. Check if backend is running at $baseUrl.',
          ),
        );

    if (response.statusCode >= 200 && response.statusCode < 300) {
      return jsonDecode(utf8.decode(response.bodyBytes))
          as Map<String, dynamic>;
    } else {
      throw Exception(
        'Profile could not be saved. Check the fields and try again.',
      );
    }
  }

  /// Syncs Clerk user identity with MongoDB backend
  Future<Map<String, dynamic>?> syncClerkUser({
    required String clerkUserId,
    required String email,
    String? fullName,
    String? avatarUrl,
  }) async {
    try {
      final url = Uri.parse('$baseUrl/users/sync');
      final response = await http
          .post(
            url,
            headers: await headers(),
            body: jsonEncode({
              'clerk_user_id': clerkUserId,
              'email': email,
              'full_name': fullName,
              'avatar_url': avatarUrl,
              'provider': 'google',
            }),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode >= 200 && response.statusCode < 300) {
        return jsonDecode(utf8.decode(response.bodyBytes))
            as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('[CitizenFormService] syncClerkUser error: $e');
    }
    return null;
  }

  /// Retrieves the complete citizen profile by clerkUserId or email
  Future<Map<String, dynamic>?> fetchFullProfile({
    String? clerkUserId,
    String? email,
  }) async {
    try {
      final url = Uri.parse('$baseUrl/profiles/me');
      final response = await http
          .get(url, headers: await headers())
          .timeout(const Duration(seconds: 10));
      if (response.statusCode == 200) {
        return jsonDecode(utf8.decode(response.bodyBytes))
            as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('[CitizenFormService] fetchFullProfile error: $e');
    }
    return null;
  }

  /// Partially or fully updates citizen profile fields
  Future<Map<String, dynamic>?> updateProfile(
    Map<String, dynamic> updates,
  ) async {
    try {
      final url = Uri.parse('$baseUrl/profiles/me');
      final response = await http
          .put(url, headers: await headers(), body: jsonEncode(updates))
          .timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return jsonDecode(utf8.decode(response.bodyBytes))
            as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('[CitizenFormService] updateProfile error: $e');
    }
    return null;
  }

  /// Fetches personalized scheme recommendations from eligibility engine
  Future<Map<String, dynamic>?> fetchRecommendations({
    String? clerkUserId,
    String? email,
    String? state,
    int limit = 100,
  }) async {
    try {
      final url = Uri.parse('$baseUrl/eligibility/recommendations');
      final Map<String, dynamic> body = {
        'limit': limit,
        'allow_unapproved': false,
      };
      if (clerkUserId != null) body['clerk_user_id'] = clerkUserId;
      if (email != null) body['email'] = email;
      if (state != null) body['state'] = state;

      final response = await http
          .post(url, headers: await headers(), body: jsonEncode(body))
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 200) {
        return jsonDecode(utf8.decode(response.bodyBytes))
            as Map<String, dynamic>;
      }
    } catch (e) {
      debugPrint('[CitizenFormService] fetchRecommendations error: $e');
    }
    return null;
  }

  /// Fetches citizen profile submission revisions from `GET /submissions`.
  Future<List<Map<String, dynamic>>> fetchSubmissions({int limit = 10}) async {
    final safeLimit = limit.clamp(1, 50);
    final url = Uri.parse('$baseUrl/submissions?limit=$safeLimit');
    final response = await http
        .get(url, headers: await headers())
        .timeout(const Duration(seconds: 15));
    if (response.statusCode == 200) {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
      return const [];
    }
    throw Exception('Could not load submission history (${response.statusCode}).');
  }
}
