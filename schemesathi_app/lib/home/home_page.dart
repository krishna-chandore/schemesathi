import '../schemes/guidance.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';


import '../auth/auth.dart';
import '../citizen_form/app_preferences.dart';
import '../citizen_form/app_strings.dart';
import '../citizen_form/form_service.dart';
import '../profile/profile_page.dart';
import '../schemes/scheme_model.dart';
import '../schemes/scheme_service.dart';
import '../schemes/schemes_page.dart';
import 'categories_directory_page.dart';

// ---------------------------------------------------------------------------
// SchemeSathi Home Dashboard
// Displayed after citizen profile form is submitted
// ---------------------------------------------------------------------------
class SchemeSathiHomePage extends StatefulWidget {
  final String? userName;
  const SchemeSathiHomePage({super.key, this.userName});

  @override
  State<SchemeSathiHomePage> createState() => _SchemeSathiHomePageState();
}

class _SchemeSathiHomePageState extends State<SchemeSathiHomePage> {
  int _selectedTab = 0;
  String _selectedLanguage = AppPreferences.instance.currentLanguage;
  int _selectedFilter = 0;   // 0=All 1=Likely Eligible 2=Action Needed 3=New
  String? _selectedCategoryFilter;
  int? _schemesInitialFilterIndex;
  String _userState = AppPreferences.instance.currentState;
  String? _schemesInitialSearchQuery; // For unified search bar

  // Search controller & Hero Carousel
  final TextEditingController _topSearchController = TextEditingController();
  final PageController _heroPageController = PageController();
  int _heroPageIndex = 0;

  // Personalized Eligibility & Recommendations state
  List<SchemeItem> _recommendedSchemes = [];
  bool _isLoadingRecommendations = false;
  bool _recommendationsFailed = false;
  int _eligibleCount = 0;
  int _profileCompletionPct = 0;
  String? _profileFullName;
  List<String> _missingCoreFields = [];
  Set<String> _savedSchemeKeys = {};
  List<String> _categories = [];
  bool _isLoadingCategories = true;
  bool _categoriesFailed = false;

  // Upcoming Milestones state
  List<Map<String, dynamic>> _upcomingMilestones = [];
  bool _isLoadingMilestones = false;
  bool _milestonesFailed = false;

  // Latest Schemes state
  List<SchemeItem> _latestSchemes = [];
  bool _isLoadingLatestSchemes = false;

  // Notifications state
  List<Map<String, dynamic>> _notifications = [];
  bool _isLoadingNotifications = false;
  bool _notificationsFailed = false;
  int _unreadNotificationsCount = 0;
  String _notificationsFilter = 'All'; // 'All', 'Action Needed', 'New Schemes'

  int _recsSeq = 0;
  int _milestonesSeq = 0;
  int _notificationsSeq = 0;
  int _latestSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadCategories();
    AppPreferences.instance.addListener(_onPreferencesChanged);
    _resolveUserState();
    _loadPersonalizedEligibility();
    _loadUpcomingMilestones();
    _loadLatestSchemes();
    _loadNotifications();
  }

  @override
  void dispose() {
    AppPreferences.instance.removeListener(_onPreferencesChanged);
    _topSearchController.dispose();
    _heroPageController.dispose();
    super.dispose();
  }

  void _onPreferencesChanged() {
    if (!mounted) return;
    final newState = AppPreferences.instance.currentState;
    final newLang = AppPreferences.instance.currentLanguage;
    final stateChanged = newState != _userState;
    setState(() {
      _userState = newState;
      _selectedLanguage = newLang;
    });
    if (stateChanged) {
      _loadPersonalizedEligibility();
      _loadLatestSchemes();
      _loadNotifications();
    }
  }

  Future<void> _loadCategories() async {
    if (mounted) {
      setState(() {
        _isLoadingCategories = true;
        _categoriesFailed = false;
      });
    }
    try {
      final items = await SchemeService.instance.categories();
      if (!mounted) return;
      setState(() {
        _categories = items;
        _isLoadingCategories = false;
        _categoriesFailed = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoadingCategories = false;
        _categoriesFailed = true;
      });
    }
  }

  Future<void> _loadNotifications() async {
    final seq = ++_notificationsSeq;
    if (mounted) {
      setState(() {
        _isLoadingNotifications = true;
        _notificationsFailed = false;
      });
    }
    try {
      final auth = ClerkAuthService.instance;
      final res = await SchemeService.instance.fetchNotifications(
        email: auth.userEmail,
        clerkUserId: auth.clerkUserId,
        state: _userState,
      );
      if (mounted && seq == _notificationsSeq) {
        final list = (res['notifications'] as List?)?.cast<Map<String, dynamic>>() ?? [];
        final unread = (res['unread_count'] as int?) ?? list.length;
        setState(() {
          _notifications = list;
          _unreadNotificationsCount = unread;
          _isLoadingNotifications = false;
          _notificationsFailed = false;
        });
        return;
      }
    } catch (e) {
      debugPrint('[HomePage] Error loading notifications: $e');
    }
    if (mounted && seq == _notificationsSeq) {
      setState(() {
        _isLoadingNotifications = false;
        _notificationsFailed = true;
      });
    }
  }

  Future<void> _loadLatestSchemes() async {
    final seq = ++_latestSeq;
    if (mounted) setState(() => _isLoadingLatestSchemes = true);
    try {
      final list = await SchemeService.instance.fetchLatestSchemes(
        state: _userState,
        limit: 8,
      );
      if (mounted && seq == _latestSeq) {
        setState(() {
          _latestSchemes = list;
          _isLoadingLatestSchemes = false;
        });
        return;
      }
    } catch (e) {
      debugPrint('[HomePage] Error loading latest schemes: $e');
    }
    if (mounted && seq == _latestSeq) {
      setState(() => _isLoadingLatestSchemes = false);
    }
  }

  Future<void> _resolveUserState() async {
    // 1. Check in-memory cache from form submission
    if (FormService.cachedUserState != null && FormService.cachedUserState!.isNotEmpty) {
      if (mounted) setState(() => _userState = FormService.cachedUserState!);
      return;
    }
    // 2. Fetch from backend profile
    try {
      final state = await FormService.instance.fetchUserProfileState(name: widget.userName);
      if (mounted && state != null && state.isNotEmpty) {
        setState(() => _userState = state);
        _loadLatestSchemes();
        _loadNotifications();
      }
    } catch (_) {}
  }

  Future<void> _loadPersonalizedEligibility() async {
    final seq = ++_recsSeq;
    if (mounted) setState(() => _isLoadingRecommendations = true);
    final auth = ClerkAuthService.instance;
    final email = auth.userEmail;
    final uid = auth.clerkUserId;
    final token = auth.sessionToken;

    try {
      // 1. Fetch user completion percentage if available
      {
        final profile = await FormService.instance.fetchFullProfile(
          clerkUserId: uid,
          email: email,
        );
        if (profile != null && mounted && seq == _recsSeq) {
          final pct = profile['profile_completion_percentage'];
          final fullName = profile['full_name']?.toString().trim();
          final rawMissing = profile['missing_core_fields'];
          final rawSaved = profile['saved_schemes'];
          setState(() {
            if (fullName != null && fullName.isNotEmpty) {
              _profileFullName = fullName;
            }
            if (pct is num) _profileCompletionPct = pct.toInt();
            _missingCoreFields = rawMissing is List
                ? rawMissing.map((e) => e.toString()).toList()
                : [];
            _savedSchemeKeys = rawSaved is List
                ? rawSaved.map((e) => e.toString()).toSet()
                : {};
          });
        }
      }

      // 2. Fetch personalized recommendations from Eligibility Engine
      final recsMap = await SchemeService.instance.fetchPersonalizedRecommendations(
        clerkUserId: uid,
        sessionToken: token,
        email: email,
        state: _userState,
        limit: 50,
      );

      final eligible = recsMap['eligible'] ?? [];
      final needsMore = recsMap['needs_more_information'] ?? [];
      final appClosed = recsMap['application_closed'] ?? [];

      final combined = [...eligible, ...needsMore, ...appClosed];
      if (mounted && seq == _recsSeq) {
        setState(() {
          _recommendationsFailed = recsMap.isEmpty;
          _recommendedSchemes = combined;
          _eligibleCount = eligible.length;
          _isLoadingRecommendations = false;
        });
      }
    } catch (e) {
      debugPrint('[HomePage] Error loading personalized eligibility: $e');
      if (mounted && seq == _recsSeq) {
        setState(() {
          _recommendationsFailed = true;
          _recommendedSchemes = [];
          _eligibleCount = 0;
          _isLoadingRecommendations = false;
        });
      }
    }
  }

  Future<void> _loadUpcomingMilestones() async {
    final seq = ++_milestonesSeq;
    if (mounted) {
      setState(() {
        _isLoadingMilestones = true;
        _milestonesFailed = false;
      });
    }
    try {
      final items = await SchemeService.instance.fetchUpcomingMilestones();
      if (!mounted || seq != _milestonesSeq) return;
      setState(() {
        _upcomingMilestones = items;
        _isLoadingMilestones = false;
        _milestonesFailed = false;
      });
    } catch (_) {
      if (!mounted || seq != _milestonesSeq) return;
      setState(() {
        _isLoadingMilestones = false;
        _milestonesFailed = true;
      });
    }
  }

  Future<void> _guide(String section,{String? key}) async {
    await openGuide(context, section,key:key);
    if(!mounted)return;
    _loadPersonalizedEligibility();
    _loadUpcomingMilestones();
    _loadNotifications();
  }

  void _navigateToEligibleSchemes()=>_guide('check');

  Future<void> _toggleSavedScheme(SchemeItem scheme) async {
    final key = scheme.id;
    if (key.isEmpty) return;
    final wasSaved = _savedSchemeKeys.contains(key);
    final updated = Set<String>.from(_savedSchemeKeys);
    if (wasSaved) {
      updated.remove(key);
    } else {
      updated.add(key);
    }
    setState(() => _savedSchemeKeys = updated);
    final res = await FormService.instance.updateProfile({
      'saved_schemes': updated.toList(),
    });
    if (!mounted) return;
    if (res == null) {
      // Revert optimistic toggle if backend save failed.
      setState(() {
        if (wasSaved) {
          _savedSchemeKeys.add(key);
        } else {
          _savedSchemeKeys.remove(key);
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not update saved schemes. Please retry.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          wasSaved
              ? 'Removed "${scheme.title}" from saved'
              : 'Saved "${scheme.title}"',
        ),
        backgroundColor: _dark,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _openCategory(String category) {
    setState(() {
      if (category.trim().toLowerCase() == 'eligible') {
        _selectedCategoryFilter = null;
        _schemesInitialFilterIndex = 1;
      } else {
        _selectedCategoryFilter = category;
        _schemesInitialFilterIndex = null;
      }
      _selectedTab = 1;
    });
  }

  void _showLanguageSelectionDialog() {
    final langs = AppPreferences.supportedLanguages;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      backgroundColor: Colors.white,
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(16.0),
                child: Text(
                  'Select Language / भाषा चुनें',
                  style: TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: langs.length,
                  itemBuilder: (ctx, i) {
                    final l = langs[i];
                    final isSel = l == _selectedLanguage;
                    return ListTile(
                      title: Text(
                        l,
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                          color: isSel ? _emerald : const Color(0xFF0F172A),
                        ),
                      ),
                      trailing: isSel
                          ? const Icon(Icons.check_circle_rounded, color: _emerald)
                          : null,
                      onTap: () async {
                        Navigator.pop(ctx);
                        final auth = ClerkAuthService.instance;
                        await AppPreferences.instance.setLanguage(
                          l,
                          email: auth.userEmail,
                          clerkUserId: auth.clerkUserId,
                        );
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('✓ Language set to $l'),
                              backgroundColor: _emerald,
                              behavior: SnackBarBehavior.floating,
                              duration: const Duration(seconds: 1),
                            ),
                          );
                        }
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static const _languages = ['English', 'हिन्दी', 'मराठी', 'বাংলা', 'ગુજરાતી', 'தமிழ்'];
  static const _filters   = ['All', 'Likely Eligible', 'Action Needed', 'New'];

  // Design tokens
  static const _dark    = Color(0xFF0F172A);
  static const _navy    = Color(0xFF12263F);
  static const _muted   = Color(0xFF64748B);
  static const _border  = Color(0xFFF1F5F9);
  static const _bg      = Color(0xFFF7F9FA);
  static const _emerald = Color(0xFF22A06B);
  static const _emeraldLight = Color(0xFFECFDF5);

  @override
  Widget build(BuildContext context) {
    Widget bodyContent;
    if (_selectedTab == 1) {
      bodyContent = SchemesContentView(
        key: ValueKey('schemes_${_userState}_${_selectedCategoryFilter}_$_schemesInitialFilterIndex${_schemesInitialSearchQuery ?? ''}'),
        onBack: () => setState(() {
          _selectedCategoryFilter = null;
          _schemesInitialFilterIndex = null;
          _schemesInitialSearchQuery = null;
          _topSearchController.clear();
          _selectedTab = 0;
        }),
        initialCategory: _selectedCategoryFilter,
        initialState: _userState,
        initialFilterIndex: _schemesInitialFilterIndex,
        initialSearchQuery: _schemesInitialSearchQuery,
      );
    } else if (_selectedTab == 3) {
      bodyContent = _buildNotificationsTabView();
    } else if (_selectedTab == 4) {
      bodyContent = SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: ProfileContentView(
          userName: widget.userName,
          onOpenReminders: () => _guide('reminders'),
          onOpenMySchemes: _navigateToEligibleSchemes,
          onStateChanged: (newState) {
            setState(() => _userState = newState);
            _loadPersonalizedEligibility();
            _loadLatestSchemes();
            _loadNotifications();
          },
          onLanguageChanged: (newLang) {
            setState(() => _selectedLanguage = newLang);
          },
        ),
      );
    } else {
      bodyContent = SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildHeroBanner(),
            const SizedBox(height: 12),
            _buildProfileCompletion(),
            const SizedBox(height: 16),
            _buildExploreCategories(),
            const SizedBox(height: 16),
            _buildRecommendedSection(),
            const SizedBox(height: 16),
            _buildUpcomingSection(),
            const SizedBox(height: 16),
            _buildQuickActions(),
            const SizedBox(height: 16),
            _buildLatestSchemes(),
            const SizedBox(height: 80),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Column(
              children: [
                _buildTopBar(),
                Expanded(child: bodyContent),
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: _buildBottomNav(),
    );
  }

  // ── Top Bar ──────────────────────────────────────────────────────────────
  Widget _buildTopBar() {
    final name = _profileFullName ?? widget.userName ?? 'Citizen';
    return Container(
      color: _bg,
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      child: Column(
        children: [
          // Greeting row
          Row(
            children: [
              // Avatar (tap to open profile)
              GestureDetector(
                onTap: () => setState(() => _selectedTab = 4),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF4F46E5),
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 6)],
                  ),
                  child: Center(
                    child: Text(
                      name.isNotEmpty ? name[0].toUpperCase() : 'C',
                      style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.w800, fontSize: 18,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: GestureDetector(
                  onTap: () => setState(() => _selectedTab = 4),
                  behavior: HitTestBehavior.opaque,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              'Namaste, $name',
                              style: const TextStyle(
                                fontSize: 15, fontWeight: FontWeight.w800,
                                color: Color(0xFF0F172A), fontFamily: 'Plus Jakarta Sans',
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Text('👋', style: TextStyle(fontSize: 15)),
                        ],
                      ),
                      Text(
                        AppStrings.tr('hero_tagline'),
                        style: const TextStyle(
                          fontSize: 11.5, color: _muted,
                          fontWeight: FontWeight.w500, fontFamily: 'Plus Jakarta Sans',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              // Notification bell
              GestureDetector(
                onTap: () => setState(() => _selectedTab = 3),
                child: Container(
                  width: 40, height: 40,
                  decoration: BoxDecoration(
                    color: Colors.white, shape: BoxShape.circle,
                    border: Border.all(color: _border),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 6)],
                  ),
                  child: Stack(
                    children: [
                      const Center(
                        child: Icon(Icons.notifications_outlined, size: 20, color: Color(0xFF475569)),
                      ),
                      if (_unreadNotificationsCount > 0)
                        Positioned(
                          top: 8, right: 8,
                          child: Container(
                            width: 8, height: 8,
                            decoration: BoxDecoration(
                              color: Colors.red,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 1.5),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          if (_selectedTab == 0) ...[
            const SizedBox(height: 12),

            // Search bar
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: const Color(0xFFE2E8F0)),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 8)],
            ),
            child: Row(
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: 14),
                  child: Icon(Icons.search_rounded, size: 18, color: _muted),
                ),
                Expanded(
                  child: TextField(
                    controller: _topSearchController,
                    style: const TextStyle(fontSize: 13, fontFamily: 'Plus Jakarta Sans'),
                    decoration: InputDecoration(
                      hintText: AppStrings.tr('search_hint'),
                      hintStyle: const TextStyle(fontSize: 13, color: _muted),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 13),
                    ),
                    onSubmitted: (query) {
                      if (query.trim().isNotEmpty) {
                        setState(() {
                          _schemesInitialSearchQuery = query.trim();
                          _selectedCategoryFilter = null;
                          _schemesInitialFilterIndex = 0;
                          _selectedTab = 1;
                        });
                      }
                    },
                  ),
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _topSearchController,
                  builder: (context, value, _) {
                    if (value.text.isNotEmpty) {
                      return IconButton(
                        icon: const Icon(Icons.clear_rounded, size: 18, color: _muted),
                        onPressed: () => _topSearchController.clear(),
                        padding: const EdgeInsets.only(right: 4),
                        constraints: const BoxConstraints(),
                      );
                    }
                    return IconButton(
                      tooltip: 'Quick search suggestions',
                      icon: const Icon(Icons.mic_none_rounded, size: 18, color: _muted),
                      onPressed: _showQuickSearchSuggestions,
                      padding: const EdgeInsets.only(right: 8),
                      constraints: const BoxConstraints(),
                    );
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // Language chips
          SizedBox(
            height: 32,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _languages.length + 1,
              separatorBuilder: (context, index) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                if (i == _languages.length) {
                  return GestureDetector(
                    onTap: () {
                      _showLanguageSelectionDialog();
                    },
                    child: Container(
                      width: 32, height: 32,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: const Icon(Icons.more_horiz, size: 16, color: _muted),
                    ),
                  );
                }
                final lang = _languages[i];
                final selected = lang == _selectedLanguage;
                return GestureDetector(
                  onTap: () async {
                    final messenger = ScaffoldMessenger.of(context);
                    final auth = ClerkAuthService.instance;
                    await AppPreferences.instance.setLanguage(
                      lang,
                      email: auth.userEmail,
                      clerkUserId: auth.clerkUserId,
                    );
                    if (mounted) {
                      messenger.showSnackBar(
                        SnackBar(
                          content: Text('✓ Language switched to $lang'),
                          backgroundColor: _dark,
                          behavior: SnackBarBehavior.floating,
                          duration: const Duration(seconds: 1),
                        ),
                      );
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: selected ? _dark : Colors.white,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: selected ? _dark : const Color(0xFFE2E8F0)),
                    ),
                    child: Text(
                      lang,
                      style: TextStyle(
                        fontSize: 11.5, fontWeight: FontWeight.w600,
                        color: selected ? Colors.white : _muted,
                        fontFamily: 'Plus Jakarta Sans',
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ],
    ),
  );
  }

  // ── Hero Banner ───────────────────────────────────────────────────────────
  Widget _buildHeroBanner() {
    final slides = [
      (
        title: AppStrings.tr('hero_title_1'),
        subtitle: AppStrings.tr('hero_sub_1'),
        cta: _eligibleCount > 0
            ? '${AppStrings.tr('check_my_eligibility')} ($_eligibleCount)'
            : AppStrings.tr('check_my_eligibility'),
        onPressed: _navigateToEligibleSchemes,
        icon: Icons.verified_user_rounded,
      ),
      (
        title: 'Prepare Your Documents\nBefore Applying',
        subtitle:
            'Review required certificates and mark what you already have ready for faster verification.',
        cta: AppStrings.tr('open_doc_checklist'),
        onPressed: () => _guide('documents'),
        icon: Icons.folder_copy_rounded,
      ),
      (
        title: 'Bookmark & Compare\nYour Shortlisted Schemes',
        subtitle:
            'Keep track of saved schemes, personal application status, and cited official sources.',
        cta: _savedSchemeKeys.isNotEmpty
            ? '${AppStrings.tr('saved')} (${_savedSchemeKeys.length})'
            : AppStrings.tr('view_saved_schemes'),
        onPressed: () => _guide('saved'),
        icon: Icons.bookmark_rounded,
      ),
      (
        title: 'Stay Ahead of Deadlines\n& Renewal Dates',
        subtitle:
            'Manage custom reminders and monitor upcoming application windows for your profile.',
        cta: AppStrings.tr('manage_reminders'),
        onPressed: () => _guide('reminders'),
        icon: Icons.event_available_rounded,
      ),
    ];

    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFFFF7ED), Color(0xFFFEFCE8), Color(0xFFF0FDF4)],
          begin: Alignment.topLeft, end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0xFFFDE68A).withValues(alpha: 0.6)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 16, offset: const Offset(0, 4))],
      ),
      child: Stack(
        children: [
          // Ambient glow
          Positioned(
            top: -30, right: -20,
            child: Container(
              width: 120, height: 120,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  const Color(0xFFFBBF24).withValues(alpha: 0.25),
                  Colors.transparent,
                ]),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 176,
                  child: PageView.builder(
                    controller: _heroPageController,
                    itemCount: slides.length,
                    onPageChanged: (index) => setState(() => _heroPageIndex = index),
                    itemBuilder: (context, index) {
                      final slide = slides[index];
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      slide.title,
                                      style: const TextStyle(
                                        fontSize: 17, fontWeight: FontWeight.w800,
                                        color: Color(0xFF0F172A), height: 1.3,
                                        fontFamily: 'Plus Jakarta Sans',
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      slide.subtitle,
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11.5, color: Color(0xFF475569),
                                        height: 1.45, fontFamily: 'Plus Jakarta Sans',
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              index == 0
                                  ? CustomPaint(
                                      size: const Size(80, 64),
                                      painter: _ParliamentPainter(),
                                    )
                                  : Container(
                                      width: 68,
                                      height: 64,
                                      decoration: BoxDecoration(
                                        color: Colors.white.withValues(alpha: 0.78),
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                          color: const Color(0xFFFDE68A),
                                        ),
                                      ),
                                      child: Icon(
                                        slide.icon,
                                        color: const Color(0xFFD97706),
                                        size: 32,
                                      ),
                                    ),
                            ],
                          ),
                          ElevatedButton.icon(
                            onPressed: slide.onPressed,
                            icon: const Text('', style: TextStyle(fontSize: 0)),
                            label: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  slide.cta,
                                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                                ),
                                const SizedBox(width: 6),
                                const Icon(Icons.arrow_forward_rounded, size: 14),
                              ],
                            ),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _dark, foregroundColor: Colors.white,
                              elevation: 4,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: 10),
                // Clickable interactive dots
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(slides.length, (i) {
                    final active = i == _heroPageIndex;
                    return GestureDetector(
                      onTap: () {
                        _heroPageController.animateToPage(
                          i,
                          duration: const Duration(milliseconds: 280),
                          curve: Curves.easeOut,
                        );
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: active ? 16 : 6,
                        height: 6,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          color: active ? _dark : const Color(0xFFCBD5E1),
                        ),
                      ),
                    );
                  }),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Profile Completion ────────────────────────────────────────────────────
  Widget _buildProfileCompletion() {
    final pct = _profileCompletionPct.clamp(0, 100);
    return GestureDetector(
      onTap: () async {
        await Navigator.of(context).pushNamed(
          '/form',
          arguments: ClerkAuthService.instance.userEmail,
        );
        if (!mounted) return;
        _resolveUserState();
        _loadPersonalizedEligibility();
        _loadUpcomingMilestones();
        _loadNotifications();
      },
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: _border),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 10, offset: const Offset(0, 2))],
        ),
        child: Row(
          children: [
            Container(
              width: 44, height: 44,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF7C3AED), Color(0xFF4F46E5), Color(0xFFEC4899)],
                  begin: Alignment.topLeft, end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(12),
                boxShadow: [BoxShadow(color: const Color(0xFF4F46E5).withValues(alpha: 0.3), blurRadius: 8)],
              ),
              child: const Icon(Icons.task_alt_rounded, color: Colors.white, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          AppStrings.tr('complete_profile'),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _dark, fontFamily: 'Plus Jakarta Sans'),
                        ),
                      ),
                      Text('$pct%', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: _emerald)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: pct / 100.0, minHeight: 6,
                      backgroundColor: const Color(0xFFF1F5F9),
                      valueColor: AlwaysStoppedAnimation<Color>(_emerald),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _missingCoreFields.isNotEmpty
                        ? 'Missing: ${_missingCoreFields.take(3).map((f) => f.replaceAll('_', ' ')).join(', ')}'
                        : (pct >= 100
                            ? 'All core eligibility fields ready'
                            : 'Get more accurate scheme recommendations'),
                    style: const TextStyle(fontSize: 10.5, color: _muted, fontFamily: 'Plus Jakarta Sans'),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            const Icon(Icons.chevron_right_rounded, color: _muted, size: 20),
          ],
        ),
      ),
    );
  }

  static const Map<String, ({String label, IconData icon, Color bg, Color fg})>
  _categoryVisuals = {
    'agriculture, rural & environment': (
      label: 'Agriculture\n& Farmers',
      icon: Icons.eco_rounded,
      bg: Color(0xFFD1FAE5),
      fg: Color(0xFF059669),
    ),
    'education & learning': (
      label: 'Students &\nEducation',
      icon: Icons.school_rounded,
      bg: Color(0xFFE0F2FE),
      fg: Color(0xFF0284C7),
    ),
    'women and child': (
      label: 'Women &\nChild Welfare',
      icon: Icons.diversity_1_rounded,
      bg: Color(0xFFFCE7F3),
      fg: Color(0xFFDB2777),
    ),
    'social welfare & empowerment': (
      label: 'Senior\nCitizens',
      icon: Icons.elderly_rounded,
      bg: Color(0xFFFEF3C7),
      fg: Color(0xFFD97706),
    ),
    'health & wellness': (
      label: 'Health &\nInsurance',
      icon: Icons.favorite_rounded,
      bg: Color(0xFFFEE2E2),
      fg: Color(0xFFEF4444),
    ),
    'skills & employment': (
      label: 'Employment\n& Skills',
      icon: Icons.work_rounded,
      bg: Color(0xFFF3E8FF),
      fg: Color(0xFF7C3AED),
    ),
    'housing & shelter': (
      label: 'Housing &\nUrban Dev.',
      icon: Icons.home_work_rounded,
      bg: Color(0xFFCFFAFE),
      fg: Color(0xFF0891B2),
    ),
    'business & entrepreneurship': (
      label: 'Business\n& Startups',
      icon: Icons.trending_up_rounded,
      bg: Color(0xFFE0E7FF),
      fg: Color(0xFF4338CA),
    ),
    'banking, financial services and insurance': (
      label: 'Banking &\nInsurance',
      icon: Icons.account_balance_rounded,
      bg: Color(0xFFE0E7FF),
      fg: Color(0xFF4338CA),
    ),
    'public safety, law & justice': (
      label: 'Public Safety\n& Justice',
      icon: Icons.verified_user_rounded,
      bg: Color(0xFFEDE9FE),
      fg: Color(0xFF6D28D9),
    ),
    'science, it & communications': (
      label: 'Science, IT\n& Digital',
      icon: Icons.devices_rounded,
      bg: Color(0xFFE0F2FE),
      fg: Color(0xFF0284C7),
    ),
    'sports & culture': (
      label: 'Sports &\nCulture',
      icon: Icons.emoji_events_rounded,
      bg: Color(0xFFFEF3C7),
      fg: Color(0xFFD97706),
    ),
    'transport & infrastructure': (
      label: 'Transport &\nMobility',
      icon: Icons.directions_bus_rounded,
      bg: Color(0xFFCFFAFE),
      fg: Color(0xFF0891B2),
    ),
    'travel & tourism': (
      label: 'Travel &\nTourism',
      icon: Icons.explore_rounded,
      bg: Color(0xFFDCFCE7),
      fg: Color(0xFF15803D),
    ),
    'utility & sanitation': (
      label: 'Utility &\nSanitation',
      icon: Icons.bolt_rounded,
      bg: Color(0xFFFEF9C3),
      fg: Color(0xFFCA8A04),
    ),
  };

  static String _formatCategoryDisplay(String raw) {
    final spaced = raw.replaceAll(RegExp(r',\s*'), ', ').trim();
    if (spaced.toLowerCase() == 'social welfare & empowerment') {
      return 'Social Welfare & Empowerment';
    }
    return spaced;
  }

  _CategoryItem _toCategoryTile(String rawName) {
    final normalized = _formatCategoryDisplay(rawName).toLowerCase();
    final visual = _categoryVisuals[normalized];
    if (visual != null) {
      return _CategoryItem(visual.label, visual.icon, visual.bg, visual.fg, rawName);
    }
    const fallbackPalettes = [
      (icon: Icons.account_balance_wallet_rounded, bg: Color(0xFFD1FAE5), fg: Color(0xFF059669)),
      (icon: Icons.local_hospital_rounded, bg: Color(0xFFFEE2E2), fg: Color(0xFFDC2626)),
      (icon: Icons.auto_stories_rounded, bg: Color(0xFFE0F2FE), fg: Color(0xFF0284C7)),
      (icon: Icons.handyman_rounded, bg: Color(0xFFFEF3C7), fg: Color(0xFFD97706)),
      (icon: Icons.public_rounded, bg: Color(0xFFF3E8FF), fg: Color(0xFF7C3AED)),
    ];
    final palette = fallbackPalettes[rawName.hashCode.abs() % fallbackPalettes.length];
    return _CategoryItem(
      _formatCategoryDisplay(rawName),
      palette.icon,
      palette.bg,
      palette.fg,
      rawName,
    );
  }

  // ── Explore Categories ────────────────────────────────────────────────────
  Widget _buildExploreCategories() {
    const preferredOrder = [
      'agriculture, rural & environment',
      'education & learning',
      'women and child',
      'social welfare & empowerment',
      'health & wellness',
      'skills & employment',
      'housing & shelter',
      'business & entrepreneurship',
    ];
    final sorted = List<String>.from(_categories)
      ..sort((a, b) {
        final ia = preferredOrder.indexOf(_formatCategoryDisplay(a).toLowerCase());
        final ib = preferredOrder.indexOf(_formatCategoryDisplay(b).toLowerCase());
        final ra = ia == -1 ? 999 : ia;
        final rb = ib == -1 ? 999 : ib;
        if (ra != rb) return ra.compareTo(rb);
        return a.compareTo(b);
      });
    final categories = sorted.take(8).map(_toCategoryTile).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                AppStrings.tr('explore_by_category'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: _dark,
                  fontFamily: 'Plus Jakarta Sans',
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (context) => CategoriesDirectoryPage(
                      userName: widget.userName,
                      userState: _userState,
                      onSelectCategory: (query) {
                        Navigator.of(context).pop();
                        _openCategory(query);
                      },
                    ),
                  ),
                );
              },
              child: Text(AppStrings.tr('see_all'),
                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF2563EB))),
            ),
          ],
        ),
        const SizedBox(height: 2),
        if (_isLoadingCategories)
          GridView.count(
            crossAxisCount: 4,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            mainAxisExtent: 112,
            children: List.generate(
              8,
              (_) => Container(
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: _border),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      height: 10,
                      width: 52,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF1F5F9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          )
        else if (_categoriesFailed)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _border),
            ),
            child: Row(
              children: [
                const Icon(Icons.cloud_off_rounded, color: _muted, size: 22),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Could not load scheme categories.',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _dark,
                      fontFamily: 'Plus Jakarta Sans',
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _loadCategories,
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: const Text('Retry'),
                ),
              ],
            ),
          )
        else if (categories.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _border),
            ),
            child: Row(
              children: [
                const Icon(Icons.category_outlined, color: _muted, size: 22),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'No scheme categories available right now.',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: _muted,
                      fontFamily: 'Plus Jakarta Sans',
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _loadCategories,
                  child: const Text('Refresh'),
                ),
              ],
            ),
          )
        else
          GridView.count(
            crossAxisCount: 4, shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
            crossAxisSpacing: 10, mainAxisSpacing: 10, mainAxisExtent: 112,
            children: categories.map((c) => _buildCategoryCard(c)).toList(),
          ),
      ],
    );
  }

  Widget _buildCategoryCard(_CategoryItem c) {
    return GestureDetector(
      onTap: () => _openCategory(c.categoryQuery),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _border),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 6)],
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    c.bgColor,
                    Color.lerp(c.bgColor, Colors.white, 0.35) ?? c.bgColor,
                  ],
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.iconColor.withValues(alpha: 0.18)),
                boxShadow: [
                  BoxShadow(
                    color: c.iconColor.withValues(alpha: 0.12),
                    blurRadius: 8,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned(
                    right: 5,
                    top: 5,
                    child: Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white.withValues(alpha: 0.65),
                      ),
                    ),
                  ),
                  Icon(c.icon, color: c.iconColor, size: 23),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(c.label, maxLines:2, overflow:TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: _dark, height: 1.3, fontFamily: 'Plus Jakarta Sans'),
            ),
          ],
        ),
      ),
    );
  }

  // ── Recommended Section ───────────────────────────────────────────────────
  Widget _buildRecommendedSection() {
    List<SchemeItem> schemesToShow = _recommendedSchemes;
    if (_selectedFilter == 1) {
      schemesToShow = schemesToShow.where((s) => s.isEligible && s.isApplicationOpen).toList();
    } else if (_selectedFilter == 2) {
      schemesToShow = schemesToShow.where((s) => s.missingDocuments.isNotEmpty || s.missingInformation.isNotEmpty).toList();
    }

    if (_selectedFilter == 3) schemesToShow = _latestSchemes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      _selectedFilter == 3
                          ? AppStrings.tr('latest_schemes')
                          : AppStrings.tr('recommended_for_you'),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: _dark,
                        fontFamily: 'Plus Jakarta Sans',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_selectedFilter != 3 && _eligibleCount > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: _emeraldLight,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Text(
                        '$_eligibleCount Eligible',
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF065F46),
                          fontFamily: 'Plus Jakarta Sans',
                        ),
                      ),
                    ),
                ],
              ),
            ),
            TextButton(
              onPressed: _selectedFilter == 3 ? _openCatalogue : _navigateToEligibleSchemes,
              child: Text(
                AppStrings.tr('view_all'),
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF2563EB),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),

        // Filter chips
        SizedBox(
          height: 32,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: _filters.length,
            separatorBuilder: (context, index) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final sel = i == _selectedFilter;
              return GestureDetector(
                onTap: () => setState(() => _selectedFilter = i),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: sel ? _dark : (i == 1 ? const Color(0xFFDBEAFE) : const Color(0xFFF1F5F9)),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(_filters[i],
                    style: TextStyle(
                      fontSize: 11.5, fontWeight: FontWeight.w600,
                      color: sel ? Colors.white : (i == 1 ? const Color(0xFF1D4ED8) : const Color(0xFF475569)),
                      fontFamily: 'Plus Jakarta Sans',
                    )),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),

        if (_selectedFilter == 3 ? _isLoadingLatestSchemes : _isLoadingRecommendations)
          const Center(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: CircularProgressIndicator(color: _emerald),
            ),
          )
        else ...[
          if (_selectedFilter != 3 && _recommendationsFailed)
            OutlinedButton.icon(
              onPressed: _loadPersonalizedEligibility,
              icon: const Icon(Icons.refresh_rounded, size: 16),
              label: const Text('Could not load matches. Retry'),
            )
          else if (schemesToShow.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: _border),
              ),
              child: Row(
                children: [
                  const Icon(Icons.filter_list_off_rounded, color: _muted, size: 20),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'No schemes matched this filter yet.',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: _muted,
                        fontFamily: 'Plus Jakarta Sans',
                      ),
                    ),
                  ),
                  if (_selectedFilter != 0)
                    TextButton(
                      onPressed: () => setState(() => _selectedFilter = 0),
                      child: const Text('Show All'),
                    ),
                ],
              ),
            ),
          for (int idx = 0; idx < schemesToShow.take(3).length; idx++) ...[
            _buildSchemeCardFromItem(schemesToShow[idx]),
            if (idx < schemesToShow.take(3).length - 1) const SizedBox(height: 12),
          ],
        ],
      ],
    );
  }

  Widget _buildSchemeCardFromItem(SchemeItem scheme) {
    final badge = scheme.matchBadge.isNotEmpty ? scheme.matchBadge : 'View details';
    final badgeColor = scheme.matchBadgeBg;
    final badgeTextColor = scheme.matchBadgeTextColor;

    final tags = <_TagItem>[];
    tags.add(_TagItem(
      scheme.level.isNotEmpty ? '${scheme.level} Scheme' : 'Scheme',
      const Color(0xFFFFF7ED),
      const Color(0xFF92400E),
    ));
    if (scheme.category.isNotEmpty && scheme.category != 'General') {
      tags.add(_TagItem(
        scheme.category,
        _emeraldLight,
        const Color(0xFF065F46),
      ));
    }
    if (scheme.benefitAmount.isNotEmpty) {
      tags.add(_TagItem(
        scheme.benefitAmount,
        const Color(0xFFDBEAFE),
        const Color(0xFF1D4ED8),
      ));
    }

    final isSaved = _savedSchemeKeys.contains(scheme.id);
    return _buildSchemeCard(
      badge: badge,
      badgeColor: badgeColor,
      badgeTextColor: badgeTextColor,
      badgeDot: scheme.failedConditions.isNotEmpty ? const Color(0xFFD97706) : null,
      title: scheme.title,
      subtitle: scheme.summary,
      tags: tags,
      imageIcon: scheme.iconFallback,
      imageColor: scheme.iconBg,
      buttonLabel: 'View Details →',
      isSaved: isSaved,
      onToggleSave: () => _toggleSavedScheme(scheme),
      onTap: () => _showSchemeDetails(scheme),
    );
  }

  void _showSchemeDetails(SchemeItem scheme)=>_guide('check',key:scheme.id);

  Widget _buildSchemeCard({
    required String badge,
    required Color badgeColor,
    required Color badgeTextColor,
    Color? badgeDot,
    required String title,
    required String subtitle,
    required List<_TagItem> tags,
    required IconData imageIcon,
    required Color imageColor,
    required String buttonLabel,
    bool isSaved = false,
    VoidCallback? onToggleSave,
    VoidCallback? onTap,
    bool showDots = false,
  }) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _border),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 12, offset: const Offset(0, 4))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(color: badgeColor, borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: badgeDot != null ? const Color(0xFFFDE68A) : _emeraldLight)),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (badgeDot != null) ...[
                      Container(width: 6, height: 6, decoration: BoxDecoration(color: badgeDot, shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                    ] else ...[
                      Icon(Icons.check_rounded, size: 12, color: badgeTextColor),
                      const SizedBox(width: 5),
                    ],
                    Text(badge, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800, color: badgeTextColor, fontFamily: 'Plus Jakarta Sans')),
                  ],
                ),
              ),
              IconButton(
                tooltip: isSaved ? 'Remove bookmark' : 'Save scheme',
                onPressed: onToggleSave,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(),
                icon: Icon(
                  isSaved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
                  size: 20,
                  color: isSaved ? const Color(0xFFDC2626) : _muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: _dark, fontFamily: 'Plus Jakarta Sans')),
                    const SizedBox(height: 4),
                    Text(subtitle, style: const TextStyle(fontSize: 11, color: _muted, fontFamily: 'Plus Jakarta Sans')),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6, runSpacing: 6,
                      children: tags.map((t) => Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(color: t.bg, borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: t.bg)),
                        child: Text(t.label, style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: t.text, fontFamily: 'Plus Jakarta Sans')),
                      )).toList(),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                width: 76, height: 76,
                decoration: BoxDecoration(color: imageColor, borderRadius: BorderRadius.circular(16)),
                child: Icon(imageIcon, size: 36, color: imageColor == const Color(0xFFFEF3C7) ? const Color(0xFFD97706) : const Color(0xFF0284C7)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: onTap ?? _navigateToEligibleSchemes,
              style: ElevatedButton.styleFrom(
                backgroundColor: _navy, foregroundColor: Colors.white,
                elevation: 2, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
              child: Text(buttonLabel, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800, fontFamily: 'Plus Jakarta Sans')),
            ),
          ),
          if (showDots) ...[
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(3, (i) => Container(
                margin: const EdgeInsets.symmetric(horizontal: 2),
                width: i == 1 ? 8 : 6, height: i == 1 ? 8 : 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle, color: i == 1 ? _dark : const Color(0xFFCBD5E1),
                ),
              )),
            ),
          ],
        ],
      ),
    );
  }

  // ── Upcoming Section ──────────────────────────────────────────────────────
  Widget _buildUpcomingSection() {
    // Show at most 4 items in the collapsed view
    final visibleMilestones = _upcomingMilestones.take(4).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Expanded(
              child: Text(
                'Upcoming for You',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: _dark,
                  fontFamily: 'Plus Jakarta Sans',
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (_upcomingMilestones.isNotEmpty)
              TextButton(
                onPressed: () => _showAllMilestonesSheet(),
                child: Text(
                  'View All (${_upcomingMilestones.length})',
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF2563EB),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),

        // Loading skeleton
        if (_isLoadingMilestones) ...[
          for (int i = 0; i < 3; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                height: 72,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: _border),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      Container(
                        width: 44, height: 44,
                        decoration: BoxDecoration(
                          color: const Color(0xFFF1F5F9),
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(height: 11, width: 160, decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(6),
                            )),
                            const SizedBox(height: 6),
                            Container(height: 9, width: 110, decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(6),
                            )),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ]

        else if (_milestonesFailed) ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: _border),
            ),
            child: Row(
              children: [
                const Icon(Icons.cloud_off_rounded, color: _muted, size: 22),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    'Could not load upcoming milestones.',
                    style: TextStyle(fontSize: 12.5, color: _dark, fontWeight: FontWeight.w600),
                  ),
                ),
                OutlinedButton(
                  onPressed: _loadUpcomingMilestones,
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ]

        // Empty state: no milestones (profile complete, everything in order)
        else if (visibleMilestones.isEmpty) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
            decoration: BoxDecoration(
              color: const Color(0xFFECFDF5),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0xFF6EE7B7)),
            ),
            child: const Row(
              children: [
                Icon(Icons.check_circle_rounded, color: Color(0xFF059669), size: 32),
                SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'You\'re All Caught Up! 🎉',
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF064E3B),
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'No pending milestones right now. Keep your documents updated.',
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 11.5,
                          color: Color(0xFF047857),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ]

        // Milestone cards
        else ...[
          ...visibleMilestones.map((m) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _MilestoneTile(milestone: m),
          )),
          if (_upcomingMilestones.length > 4)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: GestureDetector(
                onTap: _showAllMilestonesSheet,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF0F9FF),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFBAE6FD)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.expand_more_rounded, color: Color(0xFF0284C7), size: 18),
                      const SizedBox(width: 6),
                      Text(
                        'See ${_upcomingMilestones.length - 4} More Milestone${_upcomingMilestones.length - 4 != 1 ? 's' : ''}',
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF0284C7),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }

  void _showQuickSearchSuggestions() {
    const suggestions = [
      'Scholarship',
      'PM Kisan',
      'Health Insurance',
      'Education Loan',
      'Pension',
      'MSME',
      'Housing',
      'Disability',
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE2E8F0),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Quick Search Topics',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: _dark,
                    fontFamily: 'Plus Jakarta Sans',
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  'Tap a topic to search across published government schemes:',
                  style: TextStyle(
                    fontSize: 12,
                    color: _muted,
                    fontFamily: 'Plus Jakarta Sans',
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: suggestions
                      .map(
                        (topic) => ActionChip(
                          avatar: const Icon(Icons.search_rounded, size: 15, color: _navy),
                          label: Text(
                            topic,
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: _dark,
                              fontFamily: 'Plus Jakarta Sans',
                            ),
                          ),
                          backgroundColor: const Color(0xFFF8FAFC),
                          side: const BorderSide(color: Color(0xFFE2E8F0)),
                          onPressed: () {
                            Navigator.pop(sheetCtx);
                            _topSearchController.text = topic;
                            setState(() {
                              _schemesInitialSearchQuery = topic;
                              _selectedCategoryFilter = null;
                              _schemesInitialFilterIndex = 0;
                              _selectedTab = 1;
                            });
                          },
                        ),
                      )
                      .toList(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showHomeAIAssistantModal() {
    final candidates = <SchemeItem>[
      ..._recommendedSchemes.where((s) => !s.isOfficialListing),
      for (final s in _latestSchemes)
        if (!s.isOfficialListing && !_recommendedSchemes.any((r) => r.id == s.id)) s,
    ];
    final questionCtrl = TextEditingController();
    final scrollCtrl = ScrollController();
    SchemeItem? selectedScheme;
    bool asking = false;
    final List<Map<String, String>> messages = [];

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (context, setModalState) {
          void scrollToBottom() {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (scrollCtrl.hasClients) {
                scrollCtrl.animateTo(
                  scrollCtrl.position.maxScrollExtent,
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOut,
                );
              }
            });
          }

          Future<void> submitQuestion([String? override]) async {
            final q = (override ?? questionCtrl.text).trim();
            if (asking) return;
            if (q.length < 2) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Enter at least 2 characters to ask.')),
              );
              return;
            }
            final historyPayload = messages
                .map((m) => {'role': m['role'] ?? 'user', 'content': m['content'] ?? ''})
                .toList();
            questionCtrl.clear();
            setModalState(() {
              asking = true;
              messages.add({'role': 'user', 'content': q});
            });
            scrollToBottom();
            try {
              final res = selectedScheme != null
                  ? await FormService.request(
                      '/schemes/${Uri.encodeComponent(selectedScheme!.id)}/ask',
                      post: {'question': q, 'history': historyPayload},
                    )
                  : await FormService.request(
                      '/assistant/chat',
                      post: {'message': q, 'history': historyPayload},
                    );
              if (context.mounted) {
                final ans = res['answer']?.toString() ?? 'Reviewed evidence unavailable';
                setModalState(() {
                  messages.add({'role': 'assistant', 'content': ans});
                });
                scrollToBottom();
              }
            } catch (e) {
              if (context.mounted) {
                setModalState(() {
                  messages.add({
                    'role': 'assistant',
                    'content': e.toString().contains('429')
                        ? 'Too many questions right now. Please wait a moment and retry.'
                        : 'Reviewed AI guidance is temporarily unavailable for this scheme.',
                  });
                });
                scrollToBottom();
              }
            } finally {
              if (context.mounted) {
                setModalState(() => asking = false);
              }
            }
          }

          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
                  ),
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: const Color(0xFFE2E8F0),
                              borderRadius: BorderRadius.circular(99),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(10),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF2F3FF),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: const Icon(Icons.smart_toy_rounded, color: Color(0xFF3525CD)),
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Sathi Official-Source Q&A',
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                      color: _dark,
                                      fontFamily: 'Plus Jakarta Sans',
                                    ),
                                  ),
                                  Text(
                                    'Ask questions answered directly from reviewed official sources',
                                    style: TextStyle(fontSize: 11.5, color: _muted),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close_rounded, color: _muted),
                              onPressed: () => Navigator.pop(sheetCtx),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        if (candidates.isEmpty) ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: const Color(0xFFE2E8F0)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Browse the Schemes tab to pick a reviewed scheme and ask questions about its official criteria.',
                                  style: TextStyle(fontSize: 13, color: _muted),
                                ),
                                const SizedBox(height: 12),
                                ElevatedButton(
                                  onPressed: () {
                                    Navigator.pop(sheetCtx);
                                    setState(() => _selectedTab = 1);
                                  },
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: _navy,
                                    foregroundColor: Colors.white,
                                  ),
                                  child: const Text('Browse Schemes'),
                                ),
                              ],
                            ),
                          ),
                        ] else ...[
                        DropdownButtonFormField<SchemeItem?>(
                          initialValue: selectedScheme,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: 'Scope (optional)',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          ),
                          items: [
                            const DropdownMenuItem<SchemeItem?>(
                              value: null,
                              child: Text('All schemes (General Chat)', overflow: TextOverflow.ellipsis),
                            ),
                            ...candidates.take(15).map(
                              (s) => DropdownMenuItem<SchemeItem?>(
                                value: s,
                                child: Text(s.title, overflow: TextOverflow.ellipsis),
                              ),
                            ),
                          ],
                          onChanged: (val) => setModalState(() {
                            selectedScheme = val;
                            messages.clear();
                          }),
                        ),
                          const SizedBox(height: 10),
                          if (messages.isEmpty) ...[
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: [
                                'Who is eligible?',
                                'What documents are needed?',
                                'What is the benefit amount?',
                              ]
                                  .map(
                                    (prompt) => ActionChip(
                                      label: Text(prompt, style: const TextStyle(fontSize: 11.5)),
                                      onPressed: asking ? null : () => submitQuestion(prompt),
                                    ),
                                  )
                                  .toList(),
                            ),
                            const SizedBox(height: 10),
                          ],
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 160, maxHeight: 320),
                            child: messages.isEmpty
                                ? Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFF8FAFC),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(color: const Color(0xFFE2E8F0)),
                                    ),
                                    child: const Center(
                                      child: Text(
                                        'Start a conversation with Sathi AI about this scheme.',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(fontSize: 12.5, color: _muted),
                                      ),
                                    ),
                                  )
                                : ListView.builder(
                                    controller: scrollCtrl,
                                    shrinkWrap: true,
                                    itemCount: messages.length,
                                    itemBuilder: (_, index) {
                                      final msg = messages[index];
                                      final isUser = msg['role'] == 'user';
                                      return Align(
                                        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
                                        child: Container(
                                          margin: const EdgeInsets.symmetric(vertical: 4),
                                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                                          constraints: const BoxConstraints(maxWidth: 420),
                                          decoration: BoxDecoration(
                                            color: isUser ? const Color(0xFF3525CD) : const Color(0xFFF2F3FF),
                                            borderRadius: BorderRadius.only(
                                              topLeft: const Radius.circular(16),
                                              topRight: const Radius.circular(16),
                                              bottomLeft: Radius.circular(isUser ? 16 : 4),
                                              bottomRight: Radius.circular(isUser ? 4 : 16),
                                            ),
                                            border: isUser ? null : Border.all(color: const Color(0xFFD6E3FF)),
                                          ),
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              SelectableText(
                                                msg['content'] ?? '',
                                                style: TextStyle(
                                                  fontSize: 13,
                                                  color: isUser ? Colors.white : _dark,
                                                  height: 1.4,
                                                ),
                                              ),
                                              if (!isUser)
                                                ...RegExp(r'https?://[^\s)\]>]+')
                                                    .allMatches(msg['content'] ?? '')
                                                    .map((m) => m.group(0)!.replaceAll(RegExp(r'[.,;:]+$'), ''))
                                                    .toSet()
                                                    .take(4)
                                                    .map(
                                                      (rawUrl) => Padding(
                                                        padding: const EdgeInsets.only(top: 6),
                                                        child: InkWell(
                                                          onTap: () async {
                                                            final uri = Uri.tryParse(rawUrl);
                                                            if (uri != null) {
                                                              await launchUrl(uri, mode: LaunchMode.externalApplication);
                                                            }
                                                          },
                                                          child: Row(
                                                            mainAxisSize: MainAxisSize.min,
                                                            children: [
                                                              const Icon(Icons.open_in_new_rounded, size: 14, color: Color(0xFF3525CD)),
                                                              const SizedBox(width: 4),
                                                              Flexible(
                                                                child: Text(
                                                                  rawUrl,
                                                                  maxLines: 1,
                                                                  overflow: TextOverflow.ellipsis,
                                                                  style: const TextStyle(
                                                                    fontSize: 12,
                                                                    color: Color(0xFF3525CD),
                                                                    fontWeight: FontWeight.w600,
                                                                    decoration: TextDecoration.underline,
                                                                  ),
                                                                ),
                                                              ),
                                                            ],
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          if (asking) ...[
                            const SizedBox(height: 6),
                            const LinearProgressIndicator(),
                          ],
                          const SizedBox(height: 10),
                          TextField(
                            controller: questionCtrl,
                            maxLength: 500,
                            textInputAction: TextInputAction.send,
                            onSubmitted: (_) => submitQuestion(),
                            decoration: InputDecoration(
                              hintText: 'Type a message...',
                              counterText: '',
                              border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                              suffixIcon: IconButton(
                                icon: const Icon(Icons.send_rounded, color: Color(0xFF3525CD)),
                                onPressed: asking ? null : () => submitQuestion(),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton.icon(
                              onPressed: () {
                                final s = selectedScheme;
                                Navigator.pop(sheetCtx);
                                if (s != null) _showSchemeDetails(s);
                              },
                              icon: const Icon(Icons.open_in_new_rounded, size: 16),
                              label: const Text('Open full scheme details'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _showAllMilestonesSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: DraggableScrollableSheet(
            initialChildSize: 0.85,
            minChildSize: 0.5,
            maxChildSize: 0.95,
            expand: false,
            builder: (_, controller) => Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
              child: Column(
                children: [
                  const SizedBox(height: 10),
                  Container(
                    width: 44, height: 4,
                    decoration: BoxDecoration(
                      color: const Color(0xFFE2E8F0),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Upcoming for You',
                                style: TextStyle(
                                  fontFamily: 'Plus Jakarta Sans',
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Personalised milestones based on your profile',
                                style: TextStyle(
                                  fontFamily: 'Plus Jakarta Sans',
                                  fontSize: 12,
                                  color: Color(0xFF64748B),
                                ),
                              ),
                            ],
                          ),
                        ),
                        GestureDetector(
                          onTap: () => Navigator.pop(context),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Icon(Icons.close_rounded, size: 18, color: Color(0xFF64748B)),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Color(0xFFF1F5F9)),
                  Expanded(
                    child: ListView.builder(
                      controller: controller,
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                      itemCount: _upcomingMilestones.length,
                      itemBuilder: (_, i) {
                        final m = _upcomingMilestones[i];
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _MilestoneTile(milestone: m, expanded: true),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNotificationsTabView() {
    // Filter notifications based on selected tab filter
    final filtered = _notifications.where((n) {
      if (_notificationsFilter == 'Action Needed') {
        final cat = (n['category'] as String? ?? '').toLowerCase();
        final prio = (n['priority'] as String? ?? '').toLowerCase();
        return cat == 'urgent' ||
            cat == 'document' ||
            cat == 'document_missing' ||
            cat == 'policy_change' ||
            cat == 'newly_eligible' ||
            prio == 'urgent' ||
            prio == 'high';
      } else if (_notificationsFilter == 'New Schemes') {
        final cat = (n['category'] as String? ?? '').toLowerCase();
        return cat == 'new_scheme' ||
            cat == 'newly_eligible' ||
            cat == 'event' ||
            cat == 'policy_change';
      }
      return true;
    }).toList();

    return RefreshIndicator(
      onRefresh: _loadNotifications,
      color: _emerald,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.arrow_back_rounded, color: _dark),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () => setState(() => _selectedTab = 0),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text(
                            'Notifications',
                            style: TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: _dark,
                            ),
                          ),
                          if (_unreadNotificationsCount > 0) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.red,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '$_unreadNotificationsCount NEW',
                                style: const TextStyle(
                                  fontFamily: 'Plus Jakarta Sans',
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      const Text(
                        'Updates, critical document alerts & newly launched schemes',
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 12,
                          color: _muted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_unreadNotificationsCount > 0)
                  TextButton(
                    onPressed: () async {
                      final saved=await FormService.instance.updateProfile({'notifications_read_at':DateTime.now().toUtc().toIso8601String()});
                      if (!mounted || saved==null) return;
                      setState(() {
                        _unreadNotificationsCount = 0;
                        for (final n in _notifications) {
                          n['is_read'] = true;
                        }
                      });
                    },
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      'Mark all read',
                      style: TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: _emerald,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 14),

            // Notification category pills
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: ['All', 'Action Needed', 'New Schemes'].map((label) {
                  final active = _notificationsFilter == label;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: GestureDetector(
                      onTap: () => setState(() => _notificationsFilter = label),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                        decoration: BoxDecoration(
                          color: active ? _emerald : Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: active ? _emerald : const Color(0xFFE2E8F0),
                          ),
                          boxShadow: active
                              ? [BoxShadow(color: _emerald.withValues(alpha: 0.25), blurRadius: 6, offset: const Offset(0, 2))]
                              : null,
                        ),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 12,
                            fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                            color: active ? Colors.white : const Color(0xFF475569),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),

            const SizedBox(height: 16),

            if (_isLoadingNotifications) ...[
              for (int i = 0; i < 4; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Container(
                    height: 85,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: _border),
                    ),
                  ),
                ),
            ] else if (_notificationsFailed) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: _border),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.cloud_off_rounded, color: _muted, size: 36),
                    const SizedBox(height: 10),
                    const Text(
                      'Could not load notifications.',
                      style: TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: _dark,
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _loadNotifications,
                      icon: const Icon(Icons.refresh_rounded, size: 16),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ] else if (filtered.isEmpty) ...[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(28),
                decoration: BoxDecoration(
                  color: const Color(0xFFECFDF5),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: const Color(0xFF6EE7B7)),
                ),
                child: Column(
                  children: [
                    const Icon(Icons.mark_email_read_rounded, color: Color(0xFF059669), size: 48),
                    const SizedBox(height: 12),
                    Text(
                      _notifications.isNotEmpty
                          ? 'No $_notificationsFilter Alerts'
                          : 'All Caught Up!',
                      style: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF064E3B),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _notifications.isNotEmpty
                          ? 'Try viewing all notifications to inspect other scheme updates.'
                          : 'No new notifications right now. Check back when updates or schemes release.',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 13,
                        color: Color(0xFF047857),
                      ),
                    ),
                    if (_notifications.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      TextButton(
                        onPressed: () => setState(() => _notificationsFilter = 'All'),
                        child: const Text('Show All Notifications'),
                      ),
                    ],
                  ],
                ),
              ),
            ] else ...[
              ...filtered.map((item) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _NotificationCard(
                  notification: item,
                  onSchemeTap: (slug, name) {
                    if(slug.isEmpty){_guide('reminders');}else{_guide('check',key:slug);}
                  },
                ),
              )),
            ],
            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  // ── Quick Actions ─────────────────────────────────────────────────────────
  Widget _buildQuickActions() {
    final actions = [
      _QuickAction('Check My\nEligibility', Icons.verified_rounded, const Color(0xFFD1FAE5), _emerald),
      _QuickAction('Track My\nDocuments', Icons.description_outlined, const Color(0xFFE0F2FE), const Color(0xFF0284C7)),
      _QuickAction('Upcoming\nReminders', Icons.notifications_none_rounded, const Color(0xFFFCE7F3), const Color(0xFFDB2777)),
      _QuickAction('Ask AI\nAssistant', Icons.computer_rounded, const Color(0xFFFFF7ED), const Color(0xFFD97706)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(AppStrings.tr('quick_actions'),
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: _dark, fontFamily: 'Plus Jakarta Sans')),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final isDesktop = constraints.maxWidth >= 720;
            return GridView.count(
              crossAxisCount: isDesktop ? 4 : 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              childAspectRatio: isDesktop ? 2.05 : 2.3,
              children: actions.map((a) => GestureDetector(
                onTap: () {
                  if (a.label.contains('Eligibility')) {
                    _navigateToEligibleSchemes();
                  } else if (a.label.contains('Documents')) {
                    _guide('documents');
                  } else if (a.label.contains('Reminders')) {
                    _guide('reminders');
                  } else {
                    _showHomeAIAssistantModal();
                  }
                },
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white, borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _border),
                    boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 6)],
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 38, height: 38,
                        decoration: BoxDecoration(color: a.iconBg, borderRadius: BorderRadius.circular(10)),
                        child: Icon(a.icon, color: a.iconColor, size: 18),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(a.label,
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: _dark, height: 1.35, fontFamily: 'Plus Jakarta Sans')),
                      ),
                    ],
                  ),
                ),
              )).toList(),
            );
          },
        ),
        const SizedBox(height: 12),
        // Updates banner
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            gradient: const LinearGradient(colors: [Color(0xFFECFDF5), Color(0xFFF0FDFA), Color(0xFFE0F2FE)]),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFD1FAE5)),
          ),
          child: Row(
            children: [
              Container(
                width: 40, height: 40,
                decoration: BoxDecoration(color: _emerald, borderRadius: BorderRadius.circular(12)),
                child: const Icon(Icons.campaign_rounded, color: Colors.white, size: 20),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('New Schemes & Updates',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800, color: _dark, fontFamily: 'Plus Jakarta Sans')),
                  SizedBox(height: 2),
                  Text('See reviewed changes and reminders',
                    style: TextStyle(fontSize: 10.5, color: _muted, fontFamily: 'Plus Jakarta Sans')),
                ]),
              ),
              ElevatedButton(
                onPressed: () => setState(()=>_selectedTab=3),
                style: ElevatedButton.styleFrom(
                  backgroundColor: _dark, foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                  elevation: 2,
                ),
                child: const Text('View', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, fontFamily: 'Plus Jakarta Sans')),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Latest Schemes ────────────────────────────────────────────────────────
  void _openCatalogue() {
    setState(() {
      _selectedCategoryFilter = null;
      _schemesInitialFilterIndex = 0;
      _schemesInitialSearchQuery = null;
      _selectedTab = 1;
    });
  }

  Widget _buildLatestSchemes() {
    final schemes = _latestSchemes.take(4).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                AppStrings.tr('latest_schemes'),
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: _dark,
                  fontFamily: 'Plus Jakarta Sans',
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton(
              onPressed: _openCatalogue,
              child: Text(
                '${AppStrings.tr('view_all')} >',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF2563EB),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        if (_isLoadingLatestSchemes) ...[
          for (int i = 0; i < 2; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                height: 80,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: _border),
                ),
              ),
            ),
        ] else ...[
          if(schemes.isEmpty)const Text('No published updates available.'),
          ...schemes.map((s) {
            final tags = <_TagItem>[];
            tags.add(_TagItem(
              s.level.isNotEmpty ? '${s.level} Scheme' : 'Government',
              const Color(0xFFFFF7ED),
              const Color(0xFF92400E),
            ));
            if (s.category.isNotEmpty && s.category != 'General') {
              tags.add(_TagItem(
                _formatCategoryDisplay(s.category),
                _emeraldLight,
                const Color(0xFF065F46),
              ));
            }
            if (s.benefitAmount.isNotEmpty) {
              tags.add(_TagItem(
                s.benefitAmount,
                const Color(0xFFDBEAFE),
                const Color(0xFF1D4ED8),
              ));
            }

            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: InkWell(
                onTap: () => _showSchemeDetails(s),
                borderRadius: BorderRadius.circular(18),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: _border),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.03),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 50,
                        height: 50,
                        decoration: BoxDecoration(
                          color: s.iconBg,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          s.iconFallback,
                          size: 26,
                          color: s.iconColor,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    s.title,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: _dark,
                                      fontFamily: 'Plus Jakarta Sans',
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFDCFCE7),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    s.isOfficialListing ? 'Official listing' : 'NEW',
                                    style: const TextStyle(
                                      fontFamily: 'Plus Jakarta Sans',
                                      fontSize: 9,
                                      fontWeight: FontWeight.w800,
                                      color: Color(0xFF15803D),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              s.summary,
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: _muted,
                                fontFamily: 'Plus Jakarta Sans',
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 4,
                              runSpacing: 4,
                              children: tags.map((t) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: t.bg,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  t.label,
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w700,
                                    color: t.text,
                                    fontFamily: 'Plus Jakarta Sans',
                                  ),
                                ),
                              )).toList(),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 32,
                        height: 32,
                        decoration: const BoxDecoration(
                          color: Color(0xFFF1F5F9),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: _muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ],
      ],
    );
  }

  // ── Bottom Nav ────────────────────────────────────────────────────────────
  Widget _buildBottomNav() {
    final docTabLabel = AppPreferences.instance.currentLanguage == 'English'
        ? 'Documents'
        : label('documents');
    final tabs = [
      _NavTab(label('home'), Icons.home_rounded),
      _NavTab(label('schemes'), Icons.grid_view_rounded),
      _NavTab(docTabLabel, Icons.description_outlined),
      _NavTab(label('alerts'), Icons.notifications_outlined, badge: _unreadNotificationsCount > 0 ? '$_unreadNotificationsCount' : null),
      _NavTab(label('profile'), Icons.person_outline_rounded),
    ];
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: const Color(0xFFE2E8F0).withValues(alpha: 0.8))),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.04), blurRadius: 16, offset: const Offset(0, -4))],
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 960),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: List.generate(tabs.length, (i) {
                  final active = i == _selectedTab;
                  return Expanded(
                    child: Semantics(
                      button: true,
                      label: tabs[i].label,
                      child: GestureDetector(
                        onTap: () {
                          if (i == 2) {
                            _guide('documents');
                            return;
                          }
                          if (i == 0) _loadPersonalizedEligibility();
                          if (i == 3) _loadNotifications();
                          setState(() => _selectedTab = i);
                        },
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Stack(
                                children: [
                                  Icon(
                                    tabs[i].icon,
                                    size: 22,
                                    color: active ? _emerald : const Color(0xFF94A3B8),
                                  ),
                                  if (tabs[i].badge != null)
                                    Positioned(
                                      top: -2,
                                      right: -4,
                                      child: Container(
                                        width: 15,
                                        height: 15,
                                        decoration: const BoxDecoration(
                                          color: Colors.red,
                                          shape: BoxShape.circle,
                                        ),
                                        child: Center(
                                          child: Text(
                                            tabs[i].badge!,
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
                              const SizedBox(height: 3),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  tabs[i].label,
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: active ? FontWeight.w800 : FontWeight.w500,
                                    color: active ? _emerald : const Color(0xFF94A3B8),
                                    fontFamily: 'Plus Jakarta Sans',
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// _NotificationCard – renders a rich notification card (Milestone or New Scheme)
// ---------------------------------------------------------------------------
class _NotificationCard extends StatelessWidget {
  final Map<String, dynamic> notification;
  final void Function(String slug, String schemeName) onSchemeTap;

  const _NotificationCard({
    required this.notification,
    required this.onSchemeTap,
  });

  static IconData _resolveIcon(String? name) {
    switch (name) {
      case 'new_releases':        return Icons.auto_awesome_rounded;
      case 'celebration':         return Icons.celebration_rounded;
      case 'cake':                return Icons.cake_rounded;
      case 'how_to_vote':         return Icons.how_to_vote_rounded;
      case 'credit_card':         return Icons.credit_card_rounded;
      case 'directions_car':      return Icons.directions_car_rounded;
      case 'local_shipping':      return Icons.local_shipping_rounded;
      case 'elderly':             return Icons.elderly_rounded;
      case 'fingerprint':         return Icons.fingerprint_rounded;
      case 'home_work':           return Icons.home_work_rounded;
      case 'family_restroom':     return Icons.family_restroom_rounded;
      case 'verified_user':       return Icons.verified_user_rounded;
      case 'receipt_long':        return Icons.receipt_long_rounded;
      case 'account_balance':     return Icons.account_balance_rounded;
      case 'cloud_done':          return Icons.cloud_done_rounded;
      case 'school':              return Icons.school_rounded;
      case 'menu_book':           return Icons.menu_book_rounded;
      case 'workspace_premium':   return Icons.workspace_premium_rounded;
      case 'local_hospital':      return Icons.local_hospital_rounded;
      case 'shield':              return Icons.shield_rounded;
      case 'local_fire_department': return Icons.local_fire_department_rounded;
      case 'favorite':            return Icons.favorite_rounded;
      case 'work':                return Icons.work_rounded;
      case 'engineering':         return Icons.engineering_rounded;
      default:                    return Icons.notifications_active_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = notification['title'] as String? ?? '';
    final message = notification['message'] as String? ?? '';
    final timestamp = notification['timestamp'] as String? ?? 'Recently';
    final actionLabel = notification['action_label'] as String? ?? 'View Details';
    final actionUrl = notification['action_url'] as String? ?? '';
    final schemeSlug = notification['scheme_slug'] as String? ?? '';
    final category = notification['category'] as String? ?? '';
    final priority = notification['priority'] as String? ?? 'medium';
    final isRead = notification['is_read'] as bool? ?? false;

    // Visual styles based on category & priority
    Color accentColor;
    Color iconBg;
    Color badgeBg;
    Color badgeTextColor;
    String badgeLabel;

    if (category == 'new_scheme') {
      accentColor = const Color(0xFF0284C7); // Sky / Blue
      iconBg = const Color(0xFFE0F2FE);
      badgeBg = const Color(0xFFEFF6FF);
      badgeTextColor = const Color(0xFF1D4ED8);
      badgeLabel = 'New Scheme';
    } else if (priority == 'urgent' || priority == 'high') {
      accentColor = const Color(0xFFDC2626); // Red
      iconBg = const Color(0xFFFEE2E2);
      badgeBg = const Color(0xFFFEF2F2);
      badgeTextColor = const Color(0xFFDC2626);
      badgeLabel = 'Action Needed';
    } else if (priority == 'soon') {
      accentColor = const Color(0xFFD97706); // Amber
      iconBg = const Color(0xFFFEF3C7);
      badgeBg = const Color(0xFFFFFBEB);
      badgeTextColor = const Color(0xFFB45309);
      badgeLabel = 'Milestone';
    } else {
      accentColor = const Color(0xFF22A06B); // Emerald
      iconBg = const Color(0xFFECFDF5);
      badgeBg = const Color(0xFFF0FDF4);
      badgeTextColor = const Color(0xFF15803D);
      badgeLabel = 'Update';
    }

    final icon = _resolveIcon(notification['icon'] as String?);

    return Container(
      decoration: BoxDecoration(
        color: isRead ? Colors.white : const Color(0xFFFAFCFF),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isRead ? const Color(0xFFF1F5F9) : const Color(0xFFDBEAFE),
          width: isRead ? 1 : 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.03),
            blurRadius: 10,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: iconBg,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(icon, color: accentColor, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              style: TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 13,
                                fontWeight: isRead ? FontWeight.w700 : FontWeight.w800,
                                color: const Color(0xFF0F172A),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: badgeBg,
                              borderRadius: BorderRadius.circular(99),
                              border: Border.all(color: badgeTextColor.withValues(alpha: 0.2)),
                            ),
                            child: Text(
                              badgeLabel,
                              style: TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: badgeTextColor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        message,
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 11.5,
                          color: Color(0xFF64748B),
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Icon(Icons.schedule_rounded, size: 12, color: const Color(0xFF94A3B8)),
                          const SizedBox(width: 4),
                          Text(
                            timestamp,
                            style: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 10.5,
                              color: Color(0xFF94A3B8),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, indent: 14, endIndent: 14, color: Color(0xFFF1F5F9)),
          InkWell(
            onTap: () async {
              if (schemeSlug.isNotEmpty) {
                onSchemeTap(schemeSlug, title);
              } else if (actionUrl.isNotEmpty) {
                final uri = Uri.tryParse(actionUrl);
                if (uri != null &&
                    uri.scheme == 'https' &&
                    (uri.host.endsWith('.gov.in') || uri.host.endsWith('.nic.in'))) {
                  final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
                  if (ok || !context.mounted) return;
                }
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Official government portal link could not be opened.'),
                      backgroundColor: Color(0xFF131B2E),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
              } else {
                onSchemeTap('', title);
              }
            },
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(18)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Text(
                    actionLabel,
                    style: TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: accentColor,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    schemeSlug.isNotEmpty ? Icons.arrow_forward_rounded : Icons.open_in_new_rounded,
                    size: 14,
                    color: accentColor,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Data models ───────────────────────────────────────────────────────────────
class _CategoryItem {
  final String label;
  final IconData icon;
  final Color bgColor;
  final Color iconColor;
  final String categoryQuery;
  _CategoryItem(this.label, this.icon, this.bgColor, this.iconColor, this.categoryQuery);
}

class _TagItem {
  final String label;
  final Color bg;
  final Color text;
  _TagItem(this.label, this.bg, this.text);
}

// ---------------------------------------------------------------------------
// _MilestoneTile – renders a single upcoming milestone card
// ---------------------------------------------------------------------------
class _MilestoneTile extends StatelessWidget {
  final Map<String, dynamic> milestone;
  final bool expanded;
  const _MilestoneTile({required this.milestone, this.expanded = false});

  static const _priorityMeta = {
    'urgent':        {'label': 'Action Needed', 'bg': Color(0xFFFEF2F2), 'text': Color(0xFFDC2626), 'dot': Color(0xFFDC2626)},
    'soon':          {'label': 'Coming Soon',   'bg': Color(0xFFFFFBEB), 'text': Color(0xFFD97706), 'dot': Color(0xFFD97706)},
    'upcoming':      {'label': 'Upcoming',      'bg': Color(0xFFEFF6FF), 'text': Color(0xFF2563EB), 'dot': Color(0xFF2563EB)},
    'informational': {'label': 'Know More',     'bg': Color(0xFFF5F3FF), 'text': Color(0xFF7C3AED), 'dot': Color(0xFF7C3AED)},
  };

  static IconData _resolveIcon(String? name) {
    switch (name) {
      case 'cake':                return Icons.cake_rounded;
      case 'how_to_vote':         return Icons.how_to_vote_rounded;
      case 'credit_card':         return Icons.credit_card_rounded;
      case 'directions_car':      return Icons.directions_car_rounded;
      case 'local_shipping':      return Icons.local_shipping_rounded;
      case 'elderly':             return Icons.elderly_rounded;
      case 'fingerprint':         return Icons.fingerprint_rounded;
      case 'home_work':           return Icons.home_work_rounded;
      case 'family_restroom':     return Icons.family_restroom_rounded;
      case 'verified_user':       return Icons.verified_user_rounded;
      case 'receipt_long':        return Icons.receipt_long_rounded;
      case 'account_balance':     return Icons.account_balance_rounded;
      case 'cloud_done':          return Icons.cloud_done_rounded;
      case 'school':              return Icons.school_rounded;
      case 'menu_book':           return Icons.menu_book_rounded;
      case 'workspace_premium':   return Icons.workspace_premium_rounded;
      case 'local_hospital':      return Icons.local_hospital_rounded;
      case 'shield':              return Icons.shield_rounded;
      case 'local_fire_department': return Icons.local_fire_department_rounded;
      case 'favorite':            return Icons.favorite_rounded;
      case 'work':                return Icons.work_rounded;
      case 'engineering':         return Icons.engineering_rounded;
      default:                    return Icons.notifications_rounded;
    }
  }

  static Color _hexColor(String? hex, Color fallback) {
    if (hex == null || hex.isEmpty) return fallback;
    try {
      final clean = hex.replaceAll('#', '');
      return Color(int.parse('FF$clean', radix: 16));
    } catch (_) {
      return fallback;
    }
  }

  @override
  Widget build(BuildContext context) {
    final priority = milestone['priority'] as String? ?? 'informational';
    final meta = _priorityMeta[priority] ?? _priorityMeta['informational']!;
    final accentColor = _hexColor(milestone['color'] as String?, meta['dot'] as Color);
    final iconBg = Color.lerp(accentColor, Colors.white, 0.82) ?? const Color(0xFFF1F5F9);
    final icon = _resolveIcon(milestone['icon'] as String?);
    final title = milestone['title'] as String? ?? '';
    final subtitle = milestone['subtitle'] as String? ?? '';
    final actionLabel = milestone['action_label'] as String? ?? 'Learn More';
    final actionUrl = milestone['action_url'] as String?;
    final priorityLabel = meta['label'] as String;
    final priorityBg = meta['bg'] as Color;
    final priorityText = meta['text'] as Color;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFF1F5F9)),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.03), blurRadius: 8, offset: const Offset(0, 2))],
      ),
      child: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(14, 14, 14, expanded ? 10 : 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Icon box
                Container(
                  width: 44, height: 44,
                  decoration: BoxDecoration(color: iconBg, borderRadius: BorderRadius.circular(13)),
                  child: Icon(icon, color: accentColor, size: 22),
                ),
                const SizedBox(width: 12),
                // Text + badge
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              style: const TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF0F172A),
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: priorityBg,
                              borderRadius: BorderRadius.circular(99),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 5, height: 5,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: priorityText,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  priorityLabel,
                                  style: TextStyle(
                                    fontFamily: 'Plus Jakarta Sans',
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    color: priorityText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 11,
                          color: Color(0xFF64748B),
                          height: 1.4,
                        ),
                        maxLines: expanded ? 5 : 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (expanded && actionUrl != null && actionUrl.isNotEmpty) ...[
            const Divider(height: 1, indent: 14, endIndent: 14, color: Color(0xFFF1F5F9)),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
              child: SizedBox(
                width: double.infinity,
                height: 38,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: accentColor,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: () {
                    openGuide(context,'check',key:milestone['scheme_slug']);
                  },
                  icon: const Icon(Icons.open_in_new_rounded, size: 15),
                  label: Text(
                    actionLabel,
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ] else if (!expanded) ...[
            const Divider(height: 1, indent: 14, endIndent: 14, color: Color(0xFFF1F5F9)),
            InkWell(
              onTap: () async {
                final slug = milestone['scheme_slug']?.toString().trim() ?? '';
                if (slug.isNotEmpty) {
                  openGuide(context, 'check', key: slug);
                } else if (actionUrl != null && actionUrl.isNotEmpty) {
                  final uri = Uri.tryParse(actionUrl);
                  if (uri != null &&
                      uri.scheme == 'https' &&
                      (uri.host.endsWith('.gov.in') || uri.host.endsWith('.nic.in'))) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                    return;
                  }
                  openGuide(context, 'reminders');
                } else {
                  openGuide(context, 'reminders');
                }
              },
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(18)),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      actionLabel,
                      style: TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: accentColor,
                      ),
                    ),
                    const SizedBox(width: 3),
                    Icon(Icons.arrow_forward_rounded, size: 14, color: accentColor),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _QuickAction {
  final String label;
  final IconData icon;
  final Color iconBg, iconColor;
  _QuickAction(this.label, this.icon, this.iconBg, this.iconColor);
}

class _NavTab {
  final String label;
  final IconData icon;
  final String? badge;
  _NavTab(this.label, this.icon, {this.badge});
}

// ── Parliament Painter (decorative vector) ────────────────────────────────────
class _ParliamentPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..style = PaintingStyle.fill;

    // Base platform
    paint.color = const Color(0xFFDFC09F);
    canvas.drawRRect(RRect.fromRectAndRadius(
        Rect.fromLTWH(5, size.height * 0.70, size.width - 10, size.height * 0.25), const Radius.circular(3)), paint);

    // Body
    paint.color = const Color(0xFFEDD6BD);
    canvas.drawRect(Rect.fromLTWH(9, size.height * 0.48, size.width - 18, size.height * 0.22), paint);

    // Pillars
    paint.color = const Color(0xFFB08B5E);
    for (int i = 0; i < 6; i++) {
      final x = 12.0 + i * 10.0;
      canvas.drawRect(Rect.fromLTWH(x, size.height * 0.52, 3, size.height * 0.18), paint);
    }

    // Dome
    paint.color = const Color(0xFFCFA375);
    final domePath = Path()
      ..moveTo(size.width * 0.25, size.height * 0.48)
      ..quadraticBezierTo(size.width * 0.5, size.height * 0.2, size.width * 0.75, size.height * 0.48)
      ..close();
    canvas.drawPath(domePath, paint);

    // Flag mast
    final mastPaint = Paint()
      ..color = const Color(0xFF475569)
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    canvas.drawLine(Offset(size.width / 2, size.height * 0.22), Offset(size.width / 2, size.height * 0.04), mastPaint);

    // Saffron flag
    paint.color = const Color(0xFFFF9933);
    canvas.drawPath(Path()
      ..moveTo(size.width / 2, size.height * 0.04)
      ..lineTo(size.width / 2 + 14, size.height * 0.06)
      ..lineTo(size.width / 2 + 14, size.height * 0.1)
      ..lineTo(size.width / 2, size.height * 0.12)
      ..close(), paint);

    // Green flag
    paint.color = const Color(0xFF138808);
    canvas.drawPath(Path()
      ..moveTo(size.width / 2, size.height * 0.10)
      ..lineTo(size.width / 2 + 14, size.height * 0.10)
      ..lineTo(size.width / 2 + 14, size.height * 0.15)
      ..lineTo(size.width / 2, size.height * 0.15)
      ..close(), paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
