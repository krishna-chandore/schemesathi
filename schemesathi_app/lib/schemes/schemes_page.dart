import 'dart:ui';
import 'guidance.dart';
import 'dart:async';
import 'package:flutter/material.dart';

import '../citizen_form/app_preferences.dart';
import '../citizen_form/app_strings.dart';
import 'scheme_category_theme.dart';
import 'scheme_model.dart';
import 'scheme_service.dart';

// ---------------------------------------------------------------------------
// Schemes Page - Faithfully matching code.html & visual design
// Designed to be dynamic and easily connected to backend APIs
// ---------------------------------------------------------------------------

class SchemeSathiSchemesPage extends StatelessWidget {
  final VoidCallback? onBack;
  final String? initialCategory;
  final String? initialState;
  final int? initialFilterIndex;

  const SchemeSathiSchemesPage({
    super.key,
    this.onBack,
    this.initialCategory,
    this.initialState,
    this.initialFilterIndex,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF7F9FC),
      body: SafeArea(
        child: SchemesContentView(
          onBack: onBack ?? (Navigator.canPop(context) ? () => Navigator.pop(context) : null),
          initialCategory: initialCategory,
          initialState: initialState,
          initialFilterIndex: initialFilterIndex,
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Schemes Content View (Embeddable in Tab or Full Screen)
// ---------------------------------------------------------------------------
class SchemesContentView extends StatefulWidget {
  final VoidCallback? onBack;
  final List<SchemeItem>? dynamicSchemes; // Allows passing schemes from an API / Riverpod / Bloc later
  final String? initialCategory;
  final String? initialState;
  final int? initialFilterIndex;
  final String? initialSearchQuery; // Pre-fills search bar (from home top bar)

  const SchemesContentView({
    super.key,
    this.onBack,
    this.dynamicSchemes,
    this.initialCategory,
    this.initialState,
    this.initialFilterIndex,
    this.initialSearchQuery,
  });

  @override
  State<SchemesContentView> createState() => _SchemesContentViewState();
}

class _SchemesContentViewState extends State<SchemesContentView> {
  late List<SchemeItem> _allSchemes;
  final TextEditingController _searchController = TextEditingController();

  int _selectedFilterIndex = 0;
  String _selectedCategory = 'All';
  bool _sortByRelevance = true; // true = relevance, false = name
  bool _isLoading = false;
  int? _totalCount;

  // State filter
  late String _selectedState;
  List<String> _availableStates = ['All States'];

  // Top Eligibility & Level Filters
  static const List<String> _filters = [
    'All',
    '✨ Eligible for Me',
    'Central',
    'State',
  ];

  static String _formatCategoryLabel(String raw) {
    final spaced = raw.replaceAll(RegExp(r',\s*'), ', ').trim();
    if (spaced.toLowerCase() == 'social welfare & empowerment') {
      return 'Social Welfare & Empowerment';
    }
    return spaced;
  }

  List<String> _categories = ['All'];
  bool _failed=false;
  @override
  void initState() {
    super.initState();
    AppPreferences.instance.addListener(_onLanguagePrefsChanged);
    _selectedState = widget.initialState ?? 'All States';
    // Ensure _selectedState is always in _availableStates to avoid DropdownButton assertion error
    if (_selectedState != 'All States' && !_availableStates.contains(_selectedState)) {
      _availableStates = ['All States', _selectedState];
    }
    _allSchemes = widget.dynamicSchemes ?? [];
    if(widget.initialCategory!=null)_categories.add(widget.initialCategory!);
    SchemeService.instance.categories().then((items){
      if(mounted)setState(()=>_categories={..._categories,...items}.toList());
    }).catchError((_){});

    if (widget.initialFilterIndex != null) {
      _selectedFilterIndex = widget.initialFilterIndex!;
    }

    // Check if initialCategory was passed (e.g., from Home Explore by Category or All Categories directory)
    if (widget.initialCategory != null && widget.initialCategory!.isNotEmpty) {
      final passed = widget.initialCategory!.trim();
      final catMatch = _categories.firstWhere(
        (c) =>
            c != 'All' &&
            (c.toLowerCase() == passed.toLowerCase() ||
                c.toLowerCase().contains(passed.toLowerCase()) ||
                passed.toLowerCase().contains(c.toLowerCase())),
        orElse: () => '',
      );
      if (catMatch.isNotEmpty && catMatch != 'All') {
        _selectedCategory = catMatch;
      } else {
        final filterIdx = _filters.indexWhere((f) =>
            f.toLowerCase() == passed.toLowerCase() ||
            passed.toLowerCase().contains(f.toLowerCase()));
        if (filterIdx >= 0) {
          _selectedFilterIndex = filterIdx;
        } else {
          _searchController.text = passed;
        }
      }
    }

    // Pre-fill search from home top bar if provided
    if (widget.initialSearchQuery != null && widget.initialSearchQuery!.trim().isNotEmpty) {
      _searchController.text = widget.initialSearchQuery!.trim();
    }

    _lastSearchedQuery = _searchController.text.trim();
    _searchController.addListener(_onSearchChanged);
    if (widget.dynamicSchemes == null) {
      _loadStates();
      _loadSchemesFromDb();
    }
  }

  Timer? _searchDebounceTimer;
  String _lastSearchedQuery = '';

  void _onSearchChanged() {
    final currentQuery = _searchController.text.trim();
    if (currentQuery == _lastSearchedQuery) return;
    _lastSearchedQuery = currentQuery;
    if (widget.dynamicSchemes != null) {
      setState(() {});
      return;
    }
    // Invalidate the previous query immediately, including in-flight pages.
    _searchDebounceTimer?.cancel();
    setState(() {
      _activeSearchRequestId++;
      _isLoading = true;
      _isLoadingMore = false;
      _hasMore = false;
      _totalCount = null;
    });
    _searchDebounceTimer = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _loadSchemesFromDb();
    });
  }

  Future<void> _loadStates() async {
    try {
      final states = await SchemeService.instance.fetchStates();
      if (mounted && states.isNotEmpty) {
        setState(() {
          final all = ['All States', ...states];
          // Always ensure _selectedState is in the list to avoid DropdownButton crash
          if (_selectedState != 'All States' && !all.contains(_selectedState)) {
            all.add(_selectedState);
          }
          _availableStates = all;
        });
      }
    } catch (_) {}
  }

  static const int _pageSize = 100;
  int _activeSearchRequestId = 0;
  int _nextOffset = 0;
  bool _isLoadingMore = false;
  bool _hasMore = false;

  String? get _state => _selectedState == 'All States' ? null : _selectedState;
  String? get _category => _selectedCategory == 'All' ? null : _selectedCategory;
  String? get _level => _selectedFilterIndex > 1 ? _filters[_selectedFilterIndex] : null;

  Future<List<SchemeItem>> _fetchPage(int skip) =>
      SchemeService.instance.fetchSchemes(
        state: _state,
        q: _searchController.text.trim(),
        category: _category,
        level: _level,
        limit: _pageSize,
        skip: skip,
      );

  Future<void> _loadSchemesFromDb() async {
    _searchDebounceTimer?.cancel();
    if (widget.dynamicSchemes != null) return;
    final requestId = ++_activeSearchRequestId;
    setState(() {
      _failed = false;
      _isLoading = true;
      _isLoadingMore = false;
      _hasMore = false;
      _totalCount = null;
      _nextOffset = 0;
    });
    try {
      if (_selectedFilterIndex == 1) {
        final results = await SchemeService.instance.fetchPersonalizedRecommendations(
          state: _state,
          limit: 500,
        );
        if (!mounted || requestId != _activeSearchRequestId) return;
        setState(() {
          final seen = <String>{};
          _allSchemes = [
            ...(results['eligible'] ?? const <SchemeItem>[]),
            ...(results['needs_more_info'] ?? const <SchemeItem>[]),
          ].where((s) => seen.add(s.id)).toList();
          _totalCount = _filteredSchemes.length;
          _isLoading = false;
          _failed = results.isEmpty;
        });
        _translateVisibleSchemes();
        return;
      }

      // A slow count should never delay the first page.
      final countRequest = SchemeService.instance.fetchSchemeCount(
        state: _state,
        q: _searchController.text.trim(),
        category: _category,
        level: _level,
      );
      final results = await _fetchPage(0);
      if (!mounted || requestId != _activeSearchRequestId) return;
      setState(() {
        _allSchemes = results;
        _nextOffset = results.length;
        _hasMore = results.length == _pageSize;
        _isLoading = false;
      });
      final count = await countRequest;
      if (!mounted || requestId != _activeSearchRequestId || count == null) return;
      setState(() {
        _totalCount = count;
        _hasMore = _nextOffset > 0 && _nextOffset < count;
      });
    } catch (_) {
      if (mounted && requestId == _activeSearchRequestId) {
        setState(() {
          _isLoading = false;
          _failed = true;
          _allSchemes = [];
        });
      }
    }
  }

  Future<void> _loadMoreSchemes() async {
    if (_isLoading || _isLoadingMore || !_hasMore || widget.dynamicSchemes != null) return;
    final requestId = _activeSearchRequestId;
    setState(() => _isLoadingMore = true);
    try {
      final rows = await _fetchPage(_nextOffset);
      if (!mounted || requestId != _activeSearchRequestId) return;
      setState(() {
        // New publications may shift page boundaries while browsing.
        final seen = _allSchemes.map((s) => s.id).toSet();
        _allSchemes.addAll(rows.where((s) => seen.add(s.id)));
        _nextOffset += rows.length;
        _hasMore = rows.isNotEmpty && (_totalCount == null
            ? rows.length == _pageSize
            : _nextOffset < _totalCount!);
        _isLoadingMore = false;
      });
    } catch (_) {
      if (!mounted || requestId != _activeSearchRequestId) return;
      setState(() => _isLoadingMore = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not load more schemes. Try again.')),
      );
    }
  }

  @override
  void didUpdateWidget(covariant SchemesContentView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.dynamicSchemes != null && widget.dynamicSchemes != oldWidget.dynamicSchemes) {
      setState(() {
        _allSchemes = widget.dynamicSchemes!;
      });
    }
  }

  bool _translatingSchemes = false;

  void _onLanguagePrefsChanged() {
    if (!mounted) return;
    setState(() {});
    _translateVisibleSchemes();
  }

  Future<void> _translateVisibleSchemes() async {
    final lang = AppPreferences.instance.currentLanguage;
    if (lang.isEmpty || lang == 'English' || _translatingSchemes) return;
    final schemes = _filteredSchemes.take(30).toList();
    if (schemes.isEmpty) return;

    final texts = <String>[];
    for (final s in schemes) {
      if (s.title.trim().isNotEmpty) texts.add(s.title);
      if (s.summary.trim().isNotEmpty) texts.add(s.summary);
      final cat = _formatCategoryLabel(s.category);
      if (cat.trim().isNotEmpty) texts.add(cat);
    }

    _translatingSchemes = true;
    try {
      await SchemeService.instance.translateTexts(texts, lang);
      if (mounted) setState(() {});
    } finally {
      _translatingSchemes = false;
    }
  }

  @override
  void dispose() {
    AppPreferences.instance.removeListener(_onLanguagePrefsChanged);
    _searchDebounceTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  List<SchemeItem> get _filteredSchemes {
    final query = _searchController.text.trim().toLowerCase();
    final filter = _filters[_selectedFilterIndex];

    var list = _allSchemes.where((scheme) {
      // 1. Level & Eligibility filter
      if (filter == '✨ Eligible for Me') {
        if (scheme.isOfficialListing) return false;
      } else if (widget.dynamicSchemes != null && (filter == 'Central' || filter == 'State')) {
        if (scheme.level.toLowerCase() != filter.toLowerCase()) return false;
      }

      // 2. Specific Sector / Category Filter (from All Categories)
      if ((_selectedFilterIndex==1 || widget.dynamicSchemes!=null) && _selectedCategory != 'All') {
        final catClean = _selectedCategory.toLowerCase();
        final schemeCat = scheme.category.toLowerCase();
        final catMatch = schemeCat.contains(catClean) ||
            catClean.contains(schemeCat) ||
            scheme.tags.any((t) =>
                catClean.contains(t.toLowerCase()) ||
                t.toLowerCase().contains(catClean));
        if (!catMatch) return false;
      }

      // 3. Search query filter
      if ((_selectedFilterIndex==1 || widget.dynamicSchemes!=null) && query.isNotEmpty) {
        final tokens = query.split(RegExp(r'[\s\-_/()]+')).where((t) => t.isNotEmpty).toList();
        if (tokens.isNotEmpty) {
          final titleLower = scheme.title.toLowerCase();
          final descLower = scheme.description.toLowerCase();
          final catLower = scheme.category.toLowerCase();
          final tagsLower = scheme.tags.map((t) => t.toLowerCase()).toList();

          final allTokensMatch = tokens.every((token) {
            return titleLower.contains(token) ||
                descLower.contains(token) ||
                catLower.contains(token) ||
                tagsLower.any((t) => t.contains(token));
          });
          if (!allTokensMatch) return false;
        }
      }

      return true;
    }).toList();

    // Keep the API's order for catalogue pages with no match scores.
    if (!_sortByRelevance) {
      list.sort((a, b) => a.title.compareTo(b.title));
    } else if (widget.dynamicSchemes != null || _selectedFilterIndex == 1) {
      list.sort((a, b) => b.matchPercentage.compareTo(a.matchPercentage));
    }

    return list;
  }

  void _showSearchSuggestions() {
    const suggestions = [
      'Scholarship',
      'PM Kisan',
      'Health Insurance',
      'Pension',
      'MSME',
      'Housing',
      'Disability',
    ];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Center(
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
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Quick Search Topics',
                  style: TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF131B2E),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: suggestions
                      .map(
                        (topic) => ActionChip(
                          avatar: const Icon(Icons.search_rounded, size: 15, color: Color(0xFF3525CD)),
                          label: Text(topic),
                          onPressed: () {
                            Navigator.pop(ctx);
                            _searchController.text = topic;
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

  void _showSchemeDetails(SchemeItem scheme) async {
    await openGuide(context,'check',key:scheme.id);
    if(mounted && _selectedFilterIndex==1)_loadSchemesFromDb();
  }

  void _showFilterModal() {
    String tempState = _selectedState;
    int tempFilterIdx = _selectedFilterIndex;
    String tempCategory = _selectedCategory;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Container(
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                    ),
                    child: DraggableScrollableSheet(
                      initialChildSize: 0.75,
                      minChildSize: 0.5,
                      maxChildSize: 0.9,
                      expand: false,
                      builder: (context, scrollController) {
                  return SingleChildScrollView(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Drag Handle
                        Center(
                          child: Container(
                            width: 40,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.grey.shade300,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),

                        // Title row with Reset button
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Row(
                              children: [
                                const Icon(Icons.tune_rounded, size: 22, color: Color(0xFF3525CD)),
                                const SizedBox(width: 8),
                                Text(
                                  AppStrings.tr('filter_schemes'),
                                  style: const TextStyle(
                                    fontFamily: 'Plus Jakarta Sans',
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: Color(0xFF131B2E),
                                  ),
                                ),
                              ],
                            ),
                            TextButton(
                              onPressed: () {
                                setModalState(() {
                                  tempState = 'All States';
                                  tempFilterIdx = 0;
                                  tempCategory = 'All';
                                });
                              },
                              child: Text(
                                AppStrings.tr('reset_all'),
                                style: const TextStyle(
                                  fontFamily: 'Plus Jakarta Sans',
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFFDC2626),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const Divider(height: 24),

                        // 1. Eligibility & Level Filter
                        const Text(
                          'Scheme Level & Eligibility',
                          style: TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF131B2E),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: List.generate(_filters.length, (i) {
                            final isSel = i == tempFilterIdx;
                            return ChoiceChip(
                              label: Text(_filters[i]),
                              selected: isSel,
                              selectedColor: const Color(0xFF3525CD),
                              backgroundColor: Colors.grey.shade100,
                              labelStyle: TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 12.5,
                                fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                                color: isSel ? Colors.white : const Color(0xFF464555),
                              ),
                              onSelected: (_) {
                                setModalState(() => tempFilterIdx = i);
                              },
                            );
                          }),
                        ),
                        const SizedBox(height: 20),

                        // 2. State Filter Dropdown
                        const Text(
                          'State / Union Territory',
                          style: TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF131B2E),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.grey.shade50,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: tempState,
                              isExpanded: true,
                              style: const TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF131B2E),
                              ),
                              items: _availableStates.map((s) {
                                return DropdownMenuItem<String>(
                                  value: s,
                                  child: Text(
                                    s,
                                    style: const TextStyle(
                                      fontFamily: 'Plus Jakarta Sans',
                                      fontSize: 13.5,
                                    ),
                                  ),
                                );
                              }).toList(),
                              onChanged: (val) {
                                if (val != null) {
                                  setModalState(() => tempState = val);
                                }
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),

                        // 3. Category / Sector Filter
                        const Text(
                          'Sector / Category',
                          style: TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF131B2E),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: _categories.map((c) {
                            final isSel = c == tempCategory;
                            return ChoiceChip(
                              label: Text(_formatCategoryLabel(c)),
                              selected: isSel,
                              selectedColor: const Color(0xFF0F1D36),
                              backgroundColor: Colors.grey.shade100,
                              labelStyle: TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 12,
                                fontWeight: isSel ? FontWeight.w700 : FontWeight.w500,
                                color: isSel ? Colors.white : const Color(0xFF475569),
                              ),
                              onSelected: (_) {
                                setModalState(() => tempCategory = c);
                              },
                            );
                          }).toList(),
                        ),
                        const SizedBox(height: 28),

                        // Apply Button
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF3525CD),
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                              elevation: 0,
                            ),
                            onPressed: () {
                              final stateChanged = tempState != _selectedState;
                              final catChanged = tempCategory != _selectedCategory;
                              final filterChanged = tempFilterIdx != _selectedFilterIndex;
                              setState(() {
                                _selectedState = tempState;
                                _selectedFilterIndex = tempFilterIdx;
                                _selectedCategory = tempCategory;
                              });
                              Navigator.pop(ctx);
                              if (stateChanged || catChanged || filterChanged) {
                                _loadSchemesFromDb();
                              }
                            },
                            child: Text(
                              AppStrings.tr('apply_filters'),
                              style: const TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _showAIAssistant() {
    final reviewed = _filteredSchemes.where((s) => !s.isOfficialListing).toList();
    if (reviewed.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No reviewed sources available for these filters.'),
        ),
      );
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Container(
                decoration: const BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
                ),
                child: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.grey.shade300,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: const Color(0xFF3525CD),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.smart_toy_rounded,
                        color: Colors.white,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 14),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Sathi AI Scheme Advisor',
                            style: TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF131B2E),
                            ),
                          ),
                          Text(
                            'Choose a reviewed scheme to ask about its official sources',
                            style: TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 12,
                              color: Color(0xFF777587),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: reviewed.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final item = reviewed[idx];
                      return InkWell(
                        onTap: () {
                          Navigator.pop(ctx);
                          _showSchemeDetails(item);
                        },
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF2F3FF),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Row(
                            children: [
                              Icon(
                                item.iconFallback,
                                color: const Color(0xFF3525CD),
                                size: 20,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  item.title,
                                  style: const TextStyle(
                                    fontFamily: 'Plus Jakarta Sans',
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFF131B2E),
                                  ),
                                ),
                              ),
                              const Icon(
                                Icons.chevron_right_rounded,
                                color: Color(0xFF3525CD),
                                size: 20,
                              ),
                            ],
                          ),
                        ),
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
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final schemes = _filteredSchemes;

    final header = SliverToBoxAdapter(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Header: Explore Schemes & Meta Controls ──
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    if (widget.onBack != null) ...[
                      GestureDetector(
                        onTap: widget.onBack,
                        child: Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.05),
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.arrow_back_rounded,
                            size: 20,
                            color: Color(0xFF131B2E),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            AppStrings.tr('explore_schemes'),
                            style: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF131B2E),
                              letterSpacing: -0.3,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            switch (_totalCount) {
                              null => 'Browse published schemes',
                              1 => '1 published scheme',
                              _ => '$_totalCount published schemes',
                            },
                            style: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 12,
                              color: Color(0xFF777587),
                              fontWeight: FontWeight.w400,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    onTap: _showFilterModal,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: (_selectedFilterIndex != 0 || _selectedCategory != 'All' || _selectedState != 'All States')
                            ? const Color(0xFF3525CD)
                            : Colors.white,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.tune_rounded,
                            size: 18,
                            color: (_selectedFilterIndex != 0 || _selectedCategory != 'All' || _selectedState != 'All States')
                                ? Colors.white
                                : const Color(0xFF464555),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'Filters',
                            style: TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: (_selectedFilterIndex != 0 || _selectedCategory != 'All' || _selectedState != 'All States')
                                  ? Colors.white
                                  : const Color(0xFF464555),
                            ),
                          ),
                          if (_selectedFilterIndex != 0 || _selectedCategory != 'All' || _selectedState != 'All States') ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.all(4),
                              decoration: const BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                '${(_selectedFilterIndex != 0 ? 1 : 0) + (_selectedCategory != 'All' ? 1 : 0) + (_selectedState != 'All States' ? 1 : 0)}',
                                style: const TextStyle(
                                  fontFamily: 'Plus Jakarta Sans',
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF3525CD),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GestureDetector(
                    onTap: () {
                      setState(() {
                        _sortByRelevance = !_sortByRelevance;
                      });
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            _sortByRelevance ? 'Default order' : 'Loaded schemes sorted by name (A–Z)',
                          ),
                          duration: const Duration(seconds: 1),
                        ),
                      );
                    },
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: const Icon(
                        Icons.swap_vert_rounded,
                        size: 20,
                        color: Color(0xFF464555),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),

          // ── Search Input Box ──
          Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 10,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: TextField(
              controller: _searchController,
              style: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 14,
                color: Color(0xFF131B2E),
              ),
              decoration: InputDecoration(
                hintText: 'Search government schemes...',
                hintStyle: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 13.5,
                  color: Color(0xFF777587),
                ),
                prefixIcon: const Icon(
                  Icons.search_rounded,
                  color: Color(0xFF777587),
                  size: 20,
                ),
                suffixIcon: _searchController.text.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear_rounded, size: 18, color: Color(0xFF777587)),
                        onPressed: () => _searchController.clear(),
                      )
                    : IconButton(
                        tooltip: 'Quick search topics',
                        icon: const Icon(
                          Icons.mic_none_rounded,
                          color: Color(0xFF777587),
                          size: 20,
                        ),
                        onPressed: _showSearchSuggestions,
                      ),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              ),
            ),
          ),
          const SizedBox(height: 14),

          // ── Active Filters Chips (Only displayed if filters are selected) ──
          if (_selectedFilterIndex != 0 || _selectedCategory != 'All' || _selectedState != 'All States') ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  if (_selectedFilterIndex != 0) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF4FF),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0xFFD6E3FF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _filters[_selectedFilterIndex],
                            style: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF3525CD),
                            ),
                          ),
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: () {
                              setState(() => _selectedFilterIndex = 0);
                              _loadSchemesFromDb();
                            },
                            child: const Icon(Icons.close_rounded, size: 14, color: Color(0xFF3525CD)),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (_selectedState != 'All States') ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF4FF),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0xFFD6E3FF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.location_on_rounded, size: 12, color: Color(0xFF3525CD)),
                          const SizedBox(width: 2),
                          Text(
                            _selectedState,
                            style: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF3525CD),
                            ),
                          ),
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: () {
                              setState(() => _selectedState = 'All States');
                              _loadSchemesFromDb();
                            },
                            child: const Icon(Icons.close_rounded, size: 14, color: Color(0xFF3525CD)),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  if (_selectedCategory != 'All') ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEFF4FF),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: const Color(0xFFD6E3FF)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.category_rounded, size: 12, color: Color(0xFF0F1D36)),
                          const SizedBox(width: 4),
                          Text(
                            _formatCategoryLabel(_selectedCategory),
                            style: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF0F1D36),
                            ),
                          ),
                          const SizedBox(width: 4),
                          GestureDetector(
                            onTap: () {
                              setState(() => _selectedCategory = 'All');
                              _loadSchemesFromDb();
                            },
                            child: const Icon(Icons.close_rounded, size: 14, color: Color(0xFF0F1D36)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),

          // ── Section Title Row ──
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  _selectedState != 'All States'
                      ? '${_selectedState.toUpperCase()} SCHEMES'
                      : 'ALL SCHEMES',
                  style: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF777587),
                    letterSpacing: 0.6,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              GestureDetector(
                onTap: () {
                  setState(() {
                    _sortByRelevance = !_sortByRelevance;
                  });
                },
                child: Text(
                  _sortByRelevance ? 'Default order' : 'Loaded schemes by name',
                  style: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF3525CD),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // ── Scheme Cards List ──
          if (_isLoading)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 40),
              alignment: Alignment.center,
              child: const Column(
                children: [
                  CircularProgressIndicator(
                    valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF3525CD)),
                  ),
                  SizedBox(height: 14),
                  Text(
                    'Loading schemes from database...',
                    style: TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 13.5,
                      color: Color(0xFF777587),
                    ),
                  ),
                ],
              ),
            )
          else if (schemes.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 40),
              alignment: Alignment.center,
              child: Column(
                children: [
                  const Icon(Icons.search_off_rounded, size: 48, color: Color(0xFF777587)),
                  const SizedBox(height: 12),
                  Text(
                    _failed?'Catalogue unavailable':'No schemes found',
                    style: TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF131B2E),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _failed
                        ? 'Check the connection and try again.'
                        : _selectedFilterIndex == 1
                        ? 'Under All, choose a scheme marked “Check eligibility” to review its requirements.'
                        : 'Try another keyword or filter',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 13,
                      color: Color(0xFF777587),
                    ),
                  ),
                  const SizedBox(height: 16),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF3525CD),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    onPressed: () {
                      _searchController.clear();
                      setState(() {
                        _selectedFilterIndex = 0;
                        _selectedCategory = 'All';
                        _selectedState = 'All States';
                      });
                      _loadSchemesFromDb();
                    },
                    child: Text(AppStrings.tr('reset_filters')),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    final footer = SliverToBoxAdapter(
      child: Column(
        children: [
          if (_hasMore && schemes.isNotEmpty) ...[
            const SizedBox(height: 14),
            Center(
              child: _isLoadingMore
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF3525CD)),
                        ),
                      ),
                    )
                  : OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF3525CD),
                        side: const BorderSide(color: Color(0xFFD6E3FF)),
                        backgroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _loadMoreSchemes,
                      icon: const Icon(Icons.arrow_downward_rounded, size: 16),
                      label: Text(
                        'Load More Schemes (${_allSchemes.length}${_totalCount != null ? ' of $_totalCount' : ''})',
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
            ),
          ],
          const SizedBox(height: 18),

          // ── Ask Sathi AI Card ──
          if (!_isLoading && schemes.any((s) => !s.isOfficialListing))
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFF2F3FF),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: const Color(0xFF3525CD),
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF3525CD).withValues(alpha: 0.3),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: const Icon(
                    Icons.smart_toy_rounded,
                    color: Colors.white,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Not sure which to apply?',
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF131B2E),
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'Ask about reviewed official sources',
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 12,
                          color: Color(0xFF464555),
                        ),
                      ),
                    ],
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF3525CD),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    elevation: 1,
                  ),
                  onPressed: _showAIAssistant,
                  child: const Text(
                    'Ask AI',
                    style: TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 80),
        ],
      ),
    );

    final theme = SchemeCategoryTheme.fromCategory(_selectedCategory);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: CustomScrollView(
            slivers: [
              header,
              if (!_isLoading)
                SliverList.separated(
                  itemCount: schemes.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (_, index) => _buildSchemeCard(schemes[index], theme),
                ),
              footer,
            ],
          ),
        ),
      ),
    );

    if (!theme.isGlassEnabled) return content;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [theme.bgTop, theme.bgBottom, Colors.white],
        ),
      ),
      child: Stack(
        children: [
          // Soft ambient green orbs for glassmorphism depth
          Positioned(
            top: -60,
            right: -50,
            child: Container(
              width: 220,
              height: 220,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.orbOne,
              ),
            ),
          ),
          Positioned(
            bottom: 120,
            left: -70,
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.orbTwo,
              ),
            ),
          ),
          Positioned.fill(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 48, sigmaY: 48),
              child: const SizedBox.expand(),
            ),
          ),
          content,
        ],
      ),
    );
  }

  Widget _buildSchemeCard(SchemeItem scheme, [SchemeCategoryTheme theme = SchemeCategoryTheme.defaultTheme]) {
    final card = Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.isGlassEnabled ? theme.glassTint : Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: theme.isGlassEnabled
            ? Border.all(color: theme.borderTint, width: 1.2)
            : null,
        boxShadow: [
          BoxShadow(
            color: theme.isGlassEnabled
                ? theme.primary.withValues(alpha: 0.10)
                : Colors.black.withValues(alpha: 0.04),
            blurRadius: theme.isGlassEnabled ? 16 : 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            // Thumbnail image or icon fallback
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Container(
                width: 56,
                height: 56,
                color: scheme.iconBg,
                child: scheme.imageUrl != null
                    ? Image.network(
                        scheme.imageUrl!,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stackTrace) => Icon(
                          scheme.iconFallback,
                          color: scheme.iconColor,
                          size: 26,
                        ),
                      )
                    : Icon(
                        scheme.iconFallback,
                        color: scheme.iconColor,
                        size: 26,
                      ),
              ),
            ),
            const SizedBox(width: 14),

            // Scheme details
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Badges Row
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: scheme.matchBadgeBg,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          scheme.matchBadge,
                          style: TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: scheme.matchBadgeTextColor,
                          ),
                        ),
                      ),
                      if (scheme.level.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF2F3FF),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          scheme.level,
                          style: const TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF464555),
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE2E7FF),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          SchemeService.instance.getCachedTranslation(
                            _formatCategoryLabel(scheme.category),
                            AppPreferences.instance.currentLanguage,
                          ),
                          style: const TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF3525CD),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),

                  // Title
                  Text(
                    SchemeService.instance.getCachedTranslation(
                      scheme.title,
                      AppPreferences.instance.currentLanguage,
                    ),
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF131B2E),
                      height: 1.2,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),

                  // Description
                  Text(
                    SchemeService.instance.getCachedTranslation(
                      scheme.summary,
                      AppPreferences.instance.currentLanguage,
                    ),
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 12,
                      color: Color(0xFF464555),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),

            // Trailing Chevron
            Container(
              width: 28,
              height: 28,
              decoration: const BoxDecoration(
                color: Color(0xFFF2F3FF),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: Color(0xFF777587),
              ),
            ),
          ],
        ),
      );

    return GestureDetector(
      onTap: () => _showSchemeDetails(scheme),
      child: theme.isGlassEnabled
          ? ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: card,
              ),
            )
          : card,
    );
  }
}
