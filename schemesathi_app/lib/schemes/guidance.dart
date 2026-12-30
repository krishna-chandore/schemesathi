import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../citizen_form/app_strings.dart';
import '../citizen_form/document_catalogue.dart';
import '../citizen_form/form_service.dart';
import '../citizen_form/state_document_registry.dart';
import 'scheme_service.dart';

typedef Json = Map<String, dynamic>;

String label(String key) => AppStrings.tr(key);

/// Opens the restored modal bottom sheet for scheme details, document checklist,
/// saved schemes, reminders, or personalized eligibility overview.
Future<void> openGuide(
  BuildContext context,
  String section, {
  String? key,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(sheetCtx).viewInsets.bottom),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: DraggableScrollableSheet(
            initialChildSize: 0.78,
            minChildSize: 0.45,
            maxChildSize: 0.94,
            expand: false,
            builder: (_, scrollController) => Container(
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
              child: Guide(
                section: section,
                schemeKey: key,
                asSheet: true,
                sheetController: scrollController,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class Guide extends StatefulWidget {
  final String section;
  final String? schemeKey;
  final bool asSheet;
  final bool embedded;
  final ScrollController? sheetController;

  const Guide({
    super.key,
    required this.section,
    this.schemeKey,
    this.asSheet = false,
    this.embedded = false,
    this.sheetController,
  });

  @override
  State<Guide> createState() => _GuideState();
}

class _GuideState extends State<Guide> {
  static const Color _ink = Color(0xFF131B2E);
  static const Color _muted = Color(0xFF464555);
  static const Color _soft = Color(0xFF777587);
  static const Color _indigo = Color(0xFF3525CD);
  static const Color _lavender = Color(0xFFF2F3FF);
  static const Color _slateSurface = Color(0xFFF8FAFC);
  static const Color _slateBorder = Color(0xFFE2E8F0);
  static const Color _green = Color(0xFF15803D);
  static const Color _greenBg = Color(0xFFDCFCE7);
  static const Color _red = Color(0xFFDC2626);
  static const Color _redBg = Color(0xFFFEF2F2);

  Json profile = {}, data = {}, details = {}, reply = {};
  Json? rulesMetadata;
  List<Json> submissions = const [];
  final Json answers = {};
  final TextEditingController _questionController = TextEditingController();
  final TextEditingController _reminderController = TextEditingController();
  bool busy = true, failed = false, asking = false, saving = false;
  bool checklistFailed = false;
  int _loadRequestId = 0;

  bool get officialListing =>
      details['verification_scope'] == 'official_listing';
  String get section => widget.section;
  String get id => widget.schemeKey ?? '';
  String get route => '/schemes/${Uri.encodeComponent(id)}';
  String? get _profileState => profile['state']?.toString();
  List<String> get saved => List<String>.from(profile['saved_schemes'] ?? []);
  Map<String, dynamic> get statuses =>
      Map<String, dynamic>.from(profile['recorded_status'] ?? {});

  String get answerPrefix => '$id:${data['rule_version']}:';

  Iterable<String> get storedFollowUps =>
      Map<String, dynamic>.from(profile['scheme_answers'] ?? {}).keys
          .where((key) => key.startsWith(answerPrefix));

  Json get followUps {
    final savedAnswers =
        Map<String, dynamic>.from(profile['scheme_answers'] ?? {});
    final result = <String, dynamic>{};
    for (final rule in data['criteria'] ?? []) {
      final key = '$answerPrefix${rule['rule_id']}';
      final value = answers[rule['rule_id']];
      if (rule['can_save_answer'] == true &&
          value != null &&
          savedAnswers[key] != value) {
        result[key] = value;
      }
    }
    return result;
  }

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(covariant Guide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.section != widget.section ||
        oldWidget.schemeKey != widget.schemeKey) {
      data = {};
      details = {};
      reply = {};
      rulesMetadata = null;
      submissions = const [];
      load();
    }
  }

  @override
  void dispose() {
    _questionController.dispose();
    _reminderController.dispose();
    super.dispose();
  }

  Future<void> load() async {
    final reqId = ++_loadRequestId;
    setState(() {
      busy = true;
      failed = false;
      checklistFailed = false;
    });
    try {
      profile = await FormService.request('/profile');
      if (!mounted || reqId != _loadRequestId) return;
      if (id.isNotEmpty) {
        reply = {};
        rulesMetadata = null;
        details = await FormService.request(route);
        if (!mounted || reqId != _loadRequestId) return;
        if (officialListing) {
          data = {};
        } else {
          data = await FormService.request(
            '/eligibility/check',
            post: {'scheme_key': id, 'answers': answers},
          );
          if (!mounted || reqId != _loadRequestId) return;
          rulesMetadata = await SchemeService.instance.fetchSchemeRules(id);
        }
      } else if (section == 'submissions') {
        submissions = await FormService.instance.fetchSubmissions(limit: 15);
      } else if (section == 'documents') {
        try {
          data = await FormService.request('/documents/checklist');
        } catch (_) {
          // Keep saved citizen documents & catalogue accessible even if
          // scheme checklist endpoint fails (Bug 8H).
          if (mounted && reqId == _loadRequestId) {
            data = {'documents': const []};
            checklistFailed = true;
          }
        }
      } else if (section == 'check') {
        data = await FormService.request(
          '/eligibility/recommendations',
          post: {},
        );
      } else if (section == 'saved') {
        data = {
          'schemes': await Future.wait(
            saved.map((k) async {
              try {
                return await FormService.request(
                  '/schemes/${Uri.encodeComponent(k)}',
                );
              } catch (_) {
                return <String, dynamic>{
                  'scheme_key': k,
                  'name': 'Unavailable scheme',
                };
              }
            }),
          ),
        };
      } else if (section == 'reminders') {
        data = await FormService.request('/upcoming-milestones');
      }
    } catch (_) {
      if (mounted && reqId == _loadRequestId) {
        failed = true;
      }
    }
    if (mounted && reqId == _loadRequestId) setState(() => busy = false);
  }

  Future<void> save(Json changes) async {
    if (saving) return;
    saving = true;
    final payload = Map<String, dynamic>.from(changes);
    setState(() => busy = true);
    try {
      final result = await FormService.instance.updateProfile(payload);
      if (!mounted) return;
      if (result == null) {
        setState(() => busy = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Changes could not be saved.')),
        );
      } else {
        await load();
      }
    } finally {
      saving = false;
    }
  }

  List<DocumentDeclarationConflict> _profileDeclarationConflicts() {
    final answersMap = Map<String, dynamic>.from(
      (profile['scheme_answers'] as Map?) ?? const {},
    );
    final includeSensitive = answersMap['profile:sensitive_consent'] != false;
    final submittedDocs = DocumentCatalog.normalizeList(
      profile['documents'] as List? ?? const [],
      stateName: _profileState,
    );
    return DocumentCatalog.findDeclarationConflicts(
      declaredDocs: submittedDocs,
      incomeCertStatus: profile['income_certificate_status']?.toString(),
      casteCertStatus: profile['caste_certificate_status']?.toString(),
      domicileStatus: profile['domicile_status']?.toString(),
      includeSensitiveStatuses: includeSensitive,
      stateName: _profileState,
    );
  }

  Json _buildDocumentDeltaUpdate(
    String rawDocName, {
    required bool declared,
    Map<String, dynamic>? extraSubmittedFields,
  }) {
    final submittedDocs = DocumentCatalog.applyDocumentDelta(
      profile['documents'] as List? ?? const [],
      rawDocName,
      declared: declared,
      stateName: _profileState,
    );
    final updates = <String, dynamic>{
      'documents': submittedDocs,
      ...?extraSubmittedFields,
    };
    final rawDraft = profile['draft'];
    if (rawDraft is Map && rawDraft.isNotEmpty) {
      final nextDraft = Map<String, dynamic>.from(rawDraft);
      if (nextDraft['documents'] is List) {
        nextDraft['documents'] = DocumentCatalog.applyDocumentDelta(
          nextDraft['documents'] as List,
          rawDocName,
          declared: declared,
          stateName: _profileState,
        );
      }
      if (extraSubmittedFields != null) {
        for (final entry in extraSubmittedFields.entries) {
          if (nextDraft.containsKey(entry.key)) {
            nextDraft[entry.key] = entry.value;
          }
        }
      }
      updates['draft'] = nextDraft;
    }
    return updates;
  }

  Future<void> _toggleDocumentDeclaration(
    String rawDocName,
    bool declared,
  ) async {
    if (saving) return;
    if (declared) {
      final answersMap = Map<String, dynamic>.from(
        (profile['scheme_answers'] as Map?) ?? const {},
      );
      final includeSensitive =
          answersMap['profile:sensitive_consent'] != false;
      final conflict = DocumentCatalog.potentialConflictOnDeclare(
        targetDoc: rawDocName,
        incomeCertStatus: profile['income_certificate_status']?.toString(),
        casteCertStatus: profile['caste_certificate_status']?.toString(),
        domicileStatus: profile['domicile_status']?.toString(),
        includeSensitiveStatuses: includeSensitive,
        stateName: _profileState,
      );
      if (conflict != null) {
        final resolve = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Resolve Certificate Conflict'),
            content: Text(
              'You currently marked ${conflict.docName} as "${conflict.humanStatus}" on your profile.\n\nWould you like to update that status to Available along with declaring this document, or keep it as "${conflict.humanStatus}"?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text('Keep "${conflict.humanStatus}"'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Declare & Update Status'),
              ),
            ],
          ),
        );
        if (resolve != true || !mounted) return;
        await save(
          _buildDocumentDeltaUpdate(
            rawDocName,
            declared: true,
            extraSubmittedFields: {
              conflict.profileFieldKey: conflict.availableStatusValue,
            },
          ),
        );
        return;
      }
    }
    await save(_buildDocumentDeltaUpdate(rawDocName, declared: declared));
  }

  Widget _buildConflictResolutionCards() {
    final conflicts = _profileDeclarationConflicts();
    if (conflicts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 8),
      child: _sectionBox(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.warning_amber_rounded,
                  color: Color(0xFFD97706),
                  size: 19,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Resolve Conflicting Certificate Declarations',
                    style: TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF92400E),
                    ),
                  ),
                ),
              ],
            ),
            for (final c in conflicts) ...[
              const SizedBox(height: 8),
              Text(
                c.reason,
                style: const TextStyle(fontSize: 12, color: Color(0xFF78350F)),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton(
                    onPressed: () => _toggleDocumentDeclaration(c.docName, false),
                    child: Text(
                      'Keep "${c.humanStatus}" & uncheck',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: _indigo,
                    ),
                    onPressed: () {
                      final updates = <String, dynamic>{
                        c.profileFieldKey: c.availableStatusValue,
                      };
                      final rawDraft = profile['draft'];
                      if (rawDraft is Map && rawDraft.isNotEmpty) {
                        final nextDraft = Map<String, dynamic>.from(rawDraft);
                        if (nextDraft.containsKey(c.profileFieldKey)) {
                          nextDraft[c.profileFieldKey] = c.availableStatusValue;
                        }
                        updates['draft'] = nextDraft;
                      }
                      save(updates);
                    },
                    child: Text(
                      'Mark ${c.docName} as Available',
                      style: const TextStyle(fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
        bg: const Color(0xFFFFFBEB),
        border: const Color(0xFFFDE68A),
      ),
    );
  }

  Future<void> _launchOfficialUrl(dynamic url) async {
    final uri = Uri.tryParse(url.toString());
    if (uri != null &&
        uri.scheme == 'https' &&
        (uri.host.endsWith('.gov.in') || uri.host.endsWith('.nic.in'))) {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Link unavailable')));
    }
  }

  Widget _pill(String text, Color bg, Color fg, {IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              fontFamily: 'Plus Jakarta Sans',
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
        ],
      ),
    );
  }

  Widget heading(String title, {IconData? icon, Color? color}) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 8),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, color: color ?? _indigo, size: 19),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: color ?? _ink,
                ),
              ),
            ),
          ],
        ),
      );

  Widget _sectionBox(Widget child, {Color bg = _slateSurface, Color border = _slateBorder}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: child,
    );
  }

  Widget link(String title, dynamic url) => TextButton.icon(
        style: TextButton.styleFrom(
          foregroundColor: _indigo,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          alignment: Alignment.centerLeft,
        ),
        icon: const Icon(Icons.open_in_new_rounded, size: 16),
        label: Text(
          title,
          style: const TextStyle(
            fontFamily: 'Plus Jakarta Sans',
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        onPressed: () => _launchOfficialUrl(url),
      );

  Widget schemeTile(dynamic item) {
    final key = item['scheme_key']?.toString() ?? '';
    final isListing = item['verification_scope'] == 'official_listing';
    final statusLabel = statuses[key]?.toString();
    final sub = statusLabel ??
        (isListing
            ? 'Official listing'
            : (item['explanation']?.toString() ?? ''));
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: () async {
          await openGuide(context, 'check', key: key);
          if (mounted) load();
        },
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: _slateSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _slateBorder),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: _lavender,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  isListing ? Icons.verified_outlined : Icons.account_balance_rounded,
                  color: _indigo,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item['scheme_title'] ?? item['name'] ?? key,
                      style: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: _ink,
                      ),
                    ),
                    if (sub.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        sub,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 12,
                          color: _muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.chevron_right_rounded, color: _soft),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> ask(String input) async {
    if (asking) return;
    final trimmed = input.trim();
    if (trimmed.length < 2) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please enter at least 2 characters to ask a question.'),
          ),
        );
      }
      return;
    }
    _questionController.clear();
    setState(() {
      asking = true;
      reply = {};
    });
    try {
      reply = await FormService.request(
        '$route/ask',
        post: {'question': trimmed},
      );
    } catch (e) {
      final msg = e.toString().contains('429')
          ? 'Too many requests. Please wait a moment before asking again.'
          : null;
      reply = {
        'mode': 'unavailable',
        'answer': ?msg,
      };
    }
    if (mounted) setState(() => asking = false);
  }

  String _cleanText(dynamic raw) {
    if (raw == null) return '';
    return raw
        .toString()
        .replaceAll('<br>', '\n')
        .replaceAll('<br/>', '\n')
        .replaceAll('<br />', '\n')
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .trim();
  }

  List<Widget> detail() {
    final info = (details['data'] as Map?) ?? {};
    final supported = (data['citations'] as List?)?.isNotEmpty ?? false;
    final summary = _cleanText(info['description']);
    final benefits = _cleanText(info['benefits']);
    final eligibilityText = _cleanText(info['eligibility']);
    final docsRequiredText = _cleanText(info['documents_required']);
    final appProcessText = _cleanText(info['application_process']);
    final categoriesList = (info['categories'] as List?)
            ?.map((e) => e.toString().replaceAll(RegExp(r',\s*'), ', ').trim())
            .where((e) => e.isNotEmpty)
            .toList() ??
        const <String>[];
    final sourcePage = details['source_page'];
    final quote = _cleanText(details['source_quote']);
    final verified = DateTime.tryParse(
      details['verified_at']?.toString() ?? '',
    );
    final levelText =
        info['level']?.toString().trim().isNotEmpty == true
            ? info['level'].toString().trim()
            : (details['state']?.toString() ?? '');
    final statusStr = data['status']?.toString() ?? '';

    final Color statusBg = switch (statusStr) {
      'eligible' => _greenBg,
      'ineligible' => _redBg,
      _ => const Color(0xFFEFF4FF),
    };
    final Color statusFg = switch (statusStr) {
      'eligible' => _green,
      'ineligible' => _red,
      _ => const Color(0xFF243580),
    };

    return [
      // Top Status & Level Badges
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          if (officialListing)
            _pill(AppStrings.tr('official_listing'), const Color(0xFFEFF4FF), const Color(0xFF243580),
                icon: Icons.verified_outlined)
          else if (statusStr == 'eligible' && data['is_application_open'] == false)
            _pill(AppStrings.tr('application_closed'), _redBg, _red,
                icon: Icons.event_busy_rounded)
          else if (statusStr.isNotEmpty)
            _pill(label(statusStr), statusBg, statusFg),
          if (levelText.isNotEmpty)
            _pill(levelText, _lavender, _indigo),
          if (details['deadline'] != null &&
              details['deadline'].toString().trim().isNotEmpty)
            _pill('Deadline: ${details['deadline']}', const Color(0xFFFFF7ED),
                const Color(0xFF92400E)),
          if (!officialListing && rulesMetadata != null) ...[
            if (rulesMetadata!['rule_version'] != null)
              _pill(
                'Rule v${rulesMetadata!['rule_version']}',
                const Color(0xFFF1F5F9),
                _muted,
              ),
            if ((rulesMetadata!['application_start_date']?.toString().trim().isNotEmpty ?? false) ||
                (rulesMetadata!['application_end_date']?.toString().trim().isNotEmpty ?? false))
              _pill(
                'Window: ${rulesMetadata!['application_start_date'] ?? '?'} – ${rulesMetadata!['application_end_date'] ?? '?'}',
                const Color(0xFFEFF6FF),
                const Color(0xFF1D4ED8),
                icon: Icons.date_range_rounded,
              ),
            if (rulesMetadata!['official_expiry_date']?.toString().trim().isNotEmpty ?? false)
              _pill(
                'Rules valid till ${rulesMetadata!['official_expiry_date']}',
                const Color(0xFFF8FAFC),
                _soft,
              ),
          ],
        ],
      ),
      const SizedBox(height: 12),

      // Scheme Title & Authority Subtitle
      Text(
        data['scheme_title'] ?? details['name'] ?? info['title'] ?? id,
        style: const TextStyle(
          fontFamily: 'Plus Jakarta Sans',
          fontSize: 21,
          fontWeight: FontWeight.w800,
          color: _ink,
          height: 1.2,
        ),
      ),
      const SizedBox(height: 6),
      Text(
        [
          details['authority'],
          details['state'],
          details['application_status'],
        ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' · '),
        style: const TextStyle(
          fontFamily: 'Plus Jakarta Sans',
          fontSize: 12.5,
          color: _soft,
          fontWeight: FontWeight.w500,
        ),
      ),
      const SizedBox(height: 12),

      // Bookmark & Personal Status Action Chips
      Wrap(
        spacing: 10,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: _indigo,
              side: BorderSide(
                color: saved.contains(id) ? _indigo : const Color(0xFFD6E3FF),
              ),
              backgroundColor: saved.contains(id) ? _lavender : Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            ),
            icon: Icon(
              saved.contains(id) ? Icons.bookmark_rounded : Icons.bookmark_outline_rounded,
              size: 18,
            ),
            label: Text(
              saved.contains(id) ? 'Remove bookmark' : 'Save scheme',
              style: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            onPressed: () => save({
              'saved_schemes': saved.contains(id)
                  ? saved.where((k) => k != id).toList()
                  : [...saved, id],
            }),
          ),
          PopupMenuButton<String>(
            onSelected: (v) => save({
              'recorded_status': {...statuses, id: v},
              'saved_schemes': {...saved, id}.toList(),
            }),
            itemBuilder: (_) => [
              for (final v in [
                'Interested',
                'Preparing',
                'Applied',
                'Completed',
              ])
                PopupMenuItem(value: v, child: Text(v)),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: _slateSurface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: _slateBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.flag_outlined, size: 16, color: _muted),
                  const SizedBox(width: 6),
                  Text(
                    'My record · ${statuses[id] ?? "Set status"} ▾',
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: _ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),

      // ── Official Directory Listing Mode ──
      if (officialListing) ...[
        const SizedBox(height: 16),
        if (categoriesList.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final cat in categoriesList)
                _pill(cat, _slateSurface, _muted),
            ],
          ),
          const SizedBox(height: 12),
        ],
        _sectionBox(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.info_outline_rounded, color: _indigo, size: 18),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Official Source Verification',
                      style: TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: _ink,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (verified != null || sourcePage is int)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (verified != null)
                        _pill(
                          'Listing checked on ${verified.toIso8601String().split('T').first}',
                          Colors.white,
                          _muted,
                        ),
                      if (sourcePage is int)
                        _pill('PDF page $sourcePage', Colors.white, _indigo),
                    ],
                  ),
                ),
              if (quote.isNotEmpty) ...[
                SelectableText(
                  '“$quote”',
                  style: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 13,
                    fontStyle: FontStyle.italic,
                    color: _ink,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              const Text(
                'This scheme appears in an official government source. Machine-checked rules and live application dates have not been reviewed.',
                style: TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 12,
                  color: _muted,
                  height: 1.45,
                ),
              ),
            ],
          ),
          bg: const Color(0xFFEFF4FF),
          border: const Color(0xFFCBDDF8),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: _indigo,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text(
              AppStrings.tr('view_official_source'),
              style: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            onPressed: () => _launchOfficialUrl(
              sourcePage is int
                  ? '${details['source_url']}#page=$sourcePage'
                  : details['source_url'],
            ),
          ),
        ),
        if (summary.isNotEmpty) ...[
          heading('Scheme Details', icon: Icons.info_outline_rounded),
          _sectionBox(
            Text(
              summary,
              style: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 13.5,
                color: _ink,
                height: 1.5,
              ),
            ),
          ),
        ],
        if (benefits.isNotEmpty) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _lavender,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.currency_rupee_rounded, color: _indigo, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Benefits',
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: _soft,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        benefits,
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        heading('Eligibility Details', icon: Icons.rule_rounded),
        _sectionBox(
          Text(
            eligibilityText.isNotEmpty
                ? eligibilityText
                : 'Eligibility criteria for this official directory listing have not been machine-verified yet. Check the official source link below for current eligibility rules.',
            style: TextStyle(
              fontFamily: 'Plus Jakarta Sans',
              fontSize: 13,
              color: eligibilityText.isNotEmpty ? _ink : _muted,
              height: 1.5,
            ),
          ),
        ),
        heading(label('documents'), icon: Icons.description_outlined),
        _sectionBox(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                docsRequiredText.isNotEmpty
                    ? docsRequiredText
                    : 'Document requirements for this listing are published on the issuing portal. Use Track My Documents to keep common citizen records ready (currently ${(profile['documents'] as List?)?.length ?? 0} selected).',
                style: TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 13,
                  color: docsRequiredText.isNotEmpty ? _ink : _muted,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: _indigo,
                  side: const BorderSide(color: _indigo),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => openGuide(context, 'documents'),
                icon: const Icon(Icons.checklist_rounded, size: 16),
                label: Text(AppStrings.tr('track_my_docs')),
              ),
            ],
          ),
        ),
        if (appProcessText.isNotEmpty) ...[
          heading('How to Apply (Process)', icon: Icons.directions_walk_rounded),
          _sectionBox(
            Text(
              appProcessText,
              style: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 13,
                color: _ink,
                height: 1.5,
              ),
            ),
          ),
        ],
      ] else ...[
        // ── Reviewed Scheme Guidance Mode ──
        const SizedBox(height: 14),
        if (summary.isNotEmpty) ...[
          Text(
            summary,
            style: const TextStyle(
              fontFamily: 'Plus Jakarta Sans',
              fontSize: 14,
              color: _muted,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 16),
        ],

        // Benefit Card (matches 3b912a4 Benefit Value card)
        if (benefits.isNotEmpty) ...[
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _lavender,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.currency_rupee_rounded, color: _indigo, size: 20),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Benefits',
                        style: TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: _soft,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        benefits,
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // Application closed warning
        if (data['is_application_open'] == false) ...[
          _sectionBox(
            const Row(
              children: [
                Icon(Icons.info_outline_rounded, color: _red, size: 20),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Applications are not currently open.',
                    style: TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF991B1B),
                    ),
                  ),
                ),
              ],
            ),
            bg: _redBg,
            border: const Color(0xFFFCA5A5),
          ),
          const SizedBox(height: 14),
        ],

        // Eligibility Outcome Banner
        if (!supported)
          _sectionBox(
            Text(
              '${label('uncertain')} · ${label('guidance')}',
              style: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _muted,
              ),
            ),
          )
        else ...[
          _sectionBox(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label(statusStr),
                  style: TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: statusFg,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  label(switch (statusStr) {
                    'eligible' => 'why_yes',
                    'ineligible' => 'why_no',
                    _ => 'why_more',
                  }),
                  style: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label('guidance'),
                  style: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 11.5,
                    color: _soft,
                  ),
                ),
              ],
            ),
            bg: statusBg,
            border: statusFg.withValues(alpha: 0.25),
          ),

          // Passed & Failed Conditions
          if ((data['passed_conditions'] as List).isNotEmpty ||
              (data['failed_conditions'] as List).isNotEmpty) ...[
            heading('Eligibility Summary', icon: Icons.verified_outlined),
            for (final reason in data['passed_conditions'])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.check_circle_rounded, color: Color(0xFF16A34A), size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        reason.toString(),
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 13,
                          color: _muted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            for (final reason in data['failed_conditions'])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.cancel_rounded, color: _red, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        reason.toString(),
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 13,
                          color: Color(0xFF7F1D1D),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],

          // Rule-by-rule criteria with citation badges
          if ((data['criteria'] as List).isNotEmpty) ...[
            heading('Verified Eligibility Criteria', icon: Icons.rule_rounded),
            _sectionBox(
              Column(
                children: [
                  for (int idx = 0; idx < (data['criteria'] as List).length; idx++) ...[
                    if (idx > 0) const Divider(height: 16, color: _slateBorder),
                    Builder(builder: (_) {
                      final rule = (data['criteria'] as List)[idx];
                      final rStatus = rule['status']?.toString() ?? '';
                      final icon = switch (rStatus) {
                        'eligible' => Icons.check_circle_rounded,
                        'ineligible' => Icons.cancel_rounded,
                        _ => Icons.help_outline_rounded,
                      };
                      final color = switch (rStatus) {
                        'eligible' => const Color(0xFF16A34A),
                        'ineligible' => _red,
                        _ => _indigo,
                      };
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(icon, color: color, size: 18),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  rule['description'].toString(),
                                  style: const TextStyle(
                                    fontFamily: 'Plus Jakarta Sans',
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: _ink,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${label(rStatus)} · [${(rule['references'] as List).join(", ")}]',
                                  style: const TextStyle(
                                    fontFamily: 'Plus Jakarta Sans',
                                    fontSize: 11.5,
                                    color: _soft,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    }),
                  ],
                ],
              ),
            ),
          ],

          // Follow-up Questions Card
          if ((data['missing_information'] as List).isNotEmpty) ...[
            heading('Answer Follow-up Questions', icon: Icons.quiz_outlined),
            _sectionBox(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final q in data['missing_information']) ...[
                    Text(
                      q['question'].toString(),
                      style: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _ink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    TextFormField(
                      key: ValueKey<String>(q['rule_id'].toString()),
                      initialValue: answers[q['rule_id']]?.toString(),
                      style: const TextStyle(fontSize: 13.5, color: _ink),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: Colors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        helperText: 'Optional · recheck this scheme only',
                        helperStyle: const TextStyle(fontSize: 11, color: _soft),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: _slateBorder),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: _slateBorder),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: _indigo, width: 1.5),
                        ),
                      ),
                      onChanged: (v) {
                        final value = v.trim();
                        setState(() {
                          for (final field in [q['rule_id'], q['field_name']]) {
                            if (value.isEmpty) {
                              answers.remove(field);
                            } else {
                              answers[field] = value;
                            }
                          }
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                  ],
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: _indigo,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: load,
                        child: Text(label('recheck')),
                      ),
                      if (followUps.isNotEmpty)
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _indigo,
                            side: const BorderSide(color: _indigo),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () => save({'scheme_answers': followUps}),
                          child: const Text('Save answers for recommendations'),
                        ),
                      if (storedFollowUps.isNotEmpty)
                        TextButton(
                          onPressed: () {
                            answers.clear();
                            save({
                              'scheme_answers': {
                                for (final k in storedFollowUps) k: null,
                              },
                            });
                          },
                          child: const Text('Clear saved answers for this scheme'),
                        ),
                    ],
                  ),
                ],
              ),
              bg: _lavender,
              border: const Color(0xFFD6E3FF),
            ),
          ] else if (followUps.isNotEmpty || storedFollowUps.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (followUps.isNotEmpty)
                  OutlinedButton(
                    onPressed: () => save({'scheme_answers': followUps}),
                    child: const Text('Save answers for recommendations'),
                  ),
                if (storedFollowUps.isNotEmpty)
                  TextButton(
                    onPressed: () {
                      answers.clear();
                      save({
                        'scheme_answers': {
                          for (final k in storedFollowUps) k: null,
                        },
                      });
                    },
                    child: const Text('Clear saved answers for this scheme'),
                  ),
              ],
            ),
          ],

          // Published Criteria, Exceptions & Application Guidance
          for (final pair in {
            'eligibility': 'Published criteria',
            'exclusions': 'Exceptions',
            'application_process': 'How to Apply (Process)',
          }.entries)
            if (_cleanText(info[pair.key]).isNotEmpty) ...[
              heading(
                pair.value,
                icon: pair.key == 'application_process'
                    ? Icons.directions_walk_rounded
                    : Icons.article_outlined,
              ),
              _sectionBox(
                Text(
                  _cleanText(info[pair.key]),
                  style: const TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 13,
                    height: 1.5,
                    color: Color(0xFF334155),
                  ),
                ),
              ),
            ],

          // Documents Readiness Checklist
          Row(
            children: [
              Expanded(child: heading(label('documents'), icon: Icons.description_outlined)),
              TextButton.icon(
                onPressed: () async {
                  await openGuide(context, 'documents');
                  if (mounted) load();
                },
                icon: const Icon(Icons.edit_outlined, size: 15),
                label: Text(
                  AppStrings.tr('edit_in_my_docs'),
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          _buildConflictResolutionCards(),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '${label('self')} Declared documents are reused across all schemes automatically. Your eligibility is checked independently of unchecked documents.',
              style: const TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 12,
                color: _soft,
              ),
            ),
          ),
          if (docsRequiredText.isNotEmpty) ...[
            _sectionBox(
              Text(
                docsRequiredText,
                style: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 13,
                  height: 1.5,
                  color: Color(0xFF334155),
                ),
              ),
            ),
            if ((data['checklist'] as List).isNotEmpty) const SizedBox(height: 10),
          ],
          if ((data['checklist'] as List).isEmpty && docsRequiredText.isEmpty)
            _sectionBox(
              const Text(
                'No reviewed requirements available.',
                style: TextStyle(fontSize: 12.5, color: _muted),
              ),
            )
          else
            for (final doc in data['checklist']) document(doc),

          // Official Evidence Citations
          heading(label('source'), icon: Icons.menu_book_rounded),
          for (final (i, c) in (data['citations'] as List).indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _sectionBox(
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    link(
                      '[${i + 1}] ${c["title"]} · ${c["section"]} ${c["page"] ?? ""}',
                      c['url'],
                    ),
                    const SizedBox(height: 4),
                    SelectableText(
                      c['quote'].toString(),
                      style: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 12.5,
                        color: _ink,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '${c["authority"]} · ${c["reference"]} · Retrieved ${c["retrieved_at"].toString().split("T").first}',
                      style: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 11,
                        color: _soft,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // Ask About These Sources Card
          heading(AppStrings.tr('ask_about_sources'), icon: Icons.smart_toy_rounded),
          _sectionBox(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _questionController,
                  maxLength: 500,
                  textInputAction: TextInputAction.send,
                  onSubmitted: ask,
                  style: const TextStyle(fontSize: 13.5, color: _ink),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white,
                    hintText: 'Ask a question and press Enter',
                    helperText: 'Do not include personal information.',
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.send_rounded, color: _indigo),
                      onPressed: () => ask(_questionController.text),
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: _slateBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: _slateBorder),
                    ),
                  ),
                ),
                if (asking) ...[
                  const SizedBox(height: 8),
                  const LinearProgressIndicator(),
                ],
                if (reply.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  if (reply['highlight'] != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        'Local model excerpt · ${reply["highlight"]}',
                        style: const TextStyle(
                          fontFamily: 'Plus Jakarta Sans',
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _indigo,
                        ),
                      ),
                    ),
                  SelectableText(
                    reply['answer']?.toString() ?? label('uncertain'),
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 13,
                      color: _ink,
                      height: 1.45,
                    ),
                  ),
                  ...RegExp(r'https?://[^\s)\]>]+')
                      .allMatches(reply['answer']?.toString() ?? '')
                      .map((m) => m.group(0)!.replaceAll(RegExp(r'[.,;:]+$'), ''))
                      .toSet()
                      .take(4)
                      .map((rawUrl) => link('Open official link', rawUrl)),
                  if (reply['citation'] != null)
                    link(reply['citation']['section'], reply['citation']['url']),
                ],
              ],
            ),
            bg: _lavender,
            border: const Color(0xFFD6E3FF),
          ),

          // Official Portal Buttons
          Builder(
            builder: (context) {
              final applyLinks = (details['apply_links'] as List?) ?? const [];
              final canApply = data['is_application_open'] == true && applyLinks.isNotEmpty;
              final rawSourceUrl = details['source_url']?.toString().trim() ?? '';
              final showPortalLink = rawSourceUrl.isNotEmpty &&
                  !applyLinks.any((link) => link.toString().trim() == rawSourceUrl);

              if (!canApply && !showPortalLink) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(top: 18),
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    if (canApply)
                      for (final url in applyLinks)
                        SizedBox(
                          height: 46,
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: _indigo,
                              foregroundColor: Colors.white,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.open_in_new_rounded, size: 18),
                            label: Text(
                              AppStrings.tr('official_portal'),
                              style: const TextStyle(
                                fontFamily: 'Plus Jakarta Sans',
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: () => _launchOfficialUrl(url),
                          ),
                        ),
                    if (showPortalLink)
                      SizedBox(
                        height: 46,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _indigo,
                            side: const BorderSide(color: _indigo),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.link_rounded, size: 18),
                          label: Text(
                            AppStrings.tr('portal_link'),
                            style: const TextStyle(
                              fontFamily: 'Plus Jakarta Sans',
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          onPressed: () => _launchOfficialUrl(rawSourceUrl),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ],
    ];
  }

  Widget document(dynamic doc) {
    final name = doc['name'] as String;
    final rawHave = List<String>.from(profile['documents'] ?? []);
    final have = DocumentCatalog.normalizeList(rawHave, stateName: _profileState);
    final isChecked = DocumentCatalog.containsDocument(
      have,
      name,
      stateName: _profileState,
    );
    final catalogMeta = DocumentCatalog.findItem(name, stateName: _profileState);
    final guidanceUrl = doc['guidance_url'] ?? catalogMeta?.guidanceUrl;
    final statusHint = isChecked
        ? 'You have already declared this document (reused across schemes).'
        : 'This document may be required when applying. Your eligibility can still be checked using your available information.';
    final sub = [
      statusHint,
      if (doc['required_at_application'] == true) 'Needed at application',
      if (doc['description'] != null && doc['description'] != name)
        doc['description'],
      for (final s in doc['schemes'] ?? []) s['name'],
    ].whereType<String>().join(' · ');

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: isChecked ? const Color(0xFFF0FDF4) : _slateSurface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: isChecked ? const Color(0xFFBBF7D0) : _slateBorder,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CheckboxListTile(
              activeColor: _indigo,
              title: Text(
                name,
                style: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: _ink,
                ),
              ),
              value: isChecked,
              subtitle: Text(
                sub,
                style: const TextStyle(
                  fontFamily: 'Plus Jakarta Sans',
                  fontSize: 11.5,
                  color: _muted,
                ),
              ),
              onChanged: (v) => _toggleDocumentDeclaration(name, v == true),
            ),
            if (guidanceUrl != null)
              Padding(
                padding: const EdgeInsets.only(left: 8, bottom: 6),
                child: link('How to obtain it', guidanceUrl),
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> content() {
    if (id.isNotEmpty) return detail();
    if (section == 'documents') {
      final stateName = _profileState;
      final stateConfig = StateDocumentRegistry.configForState(stateName);
      final availableDocs = DocumentCatalog.normalizeList(
        profile['documents'] as List? ?? const [],
        stateName: stateName,
      );
      final relevantDocs = (data['documents'] as List?) ?? const [];
      final occupation = profile['occupation']?.toString() ?? '';
      final groups = DocumentCatalog.buildFormGroups(
        occupation: occupation,
        stateName: stateName,
        previewSuggestions: const [],
        savedDocuments: availableDocs,
      );
      final stateGroup = groups.where((g) => g.id == 'state_specific').toList();
      final undeclaredGroups = <DocumentCategoryGroup>[
        for (final g in groups)
          if (g.id != 'additional' && g.id != 'state_specific')
            DocumentCategoryGroup(
              id: g.id,
              title: g.title,
              subtitle: g.subtitle,
              icon: g.icon,
              items: g.items
                  .where(
                    (it) => !DocumentCatalog.containsDocument(
                      availableDocs,
                      it.name,
                      stateName: stateName,
                    ),
                  )
                  .toList(),
            ),
      ].where((g) => g.items.isNotEmpty).toList();

      return [
        _sectionBox(
          const Row(
            children: [
              Icon(Icons.info_outline_rounded, color: _indigo, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Self-reported readiness only. Selecting a document saves your declaration across all schemes and never verifies documents or establishes eligibility.',
                  style: TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _ink,
                  ),
                ),
              ),
            ],
          ),
          bg: const Color(0xFFEFF4FF),
          border: const Color(0xFFCBDDF8),
        ),
        _buildConflictResolutionCards(),

        // 1. My Available Documents (independent of matching schemes)
        heading(
          '${AppStrings.tr('my_available_docs')} (${availableDocs.length})',
          icon: Icons.check_circle_outline_rounded,
        ),
        if (availableDocs.isEmpty)
          _sectionBox(
            const Text(
              'No documents declared yet. Declare any documents you possess below.',
              style: TextStyle(fontSize: 13, color: _muted),
            ),
          )
        else
          for (final docName in availableDocs)
            Builder(
              builder: (_) {
                final meta = DocumentCatalog.findItem(
                  docName,
                  stateName: stateName,
                );
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _sectionBox(
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              meta?.icon ?? Icons.description_outlined,
                              color: _green,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    docName,
                                    style: const TextStyle(
                                      fontFamily: 'Plus Jakarta Sans',
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: _ink,
                                    ),
                                  ),
                                  Text(
                                    meta?.description ??
                                        'You have already declared this document.',
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: _muted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: 'Remove declared document',
                              icon: const Icon(
                                Icons.remove_circle_outline_rounded,
                                color: _red,
                                size: 20,
                              ),
                              onPressed: () =>
                                  _toggleDocumentDeclaration(docName, false),
                            ),
                          ],
                        ),
                        if (meta?.guidanceUrl != null)
                          link('Official document portal', meta!.guidanceUrl),
                      ],
                    ),
                    bg: const Color(0xFFF0FDF4),
                    border: const Color(0xFFBBF7D0),
                  ),
                );
              },
            ),

        // 2. Relevant State-Specific Documents
        if (stateConfig != null) ...[
          heading(
            'State-Specific Documents (${stateConfig.stateName})',
            icon: Icons.location_on_outlined,
          ),
          _sectionBox(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  stateConfig.guidanceNote,
                  style: const TextStyle(fontSize: 12, color: _muted),
                ),
                if (stateGroup.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  for (final item in stateGroup.first.items) ...[
                    Builder(
                      builder: (_) {
                        final hasDoc = DocumentCatalog.containsDocument(
                          availableDocs,
                          item.name,
                          stateName: stateName,
                        );
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            item.icon,
                            color: hasDoc ? _green : _indigo,
                            size: 20,
                          ),
                          title: Text(
                            item.name,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: _ink,
                            ),
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.description,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: _muted,
                                ),
                              ),
                              if (item.guidanceUrl != null)
                                link('Official state guidance', item.guidanceUrl),
                            ],
                          ),
                          trailing: hasDoc
                              ? const Icon(Icons.check_circle_rounded, color: _green)
                              : OutlinedButton(
                                  onPressed: () =>
                                      _toggleDocumentDeclaration(item.name, true),
                                  child: Text(
                                    AppStrings.tr('declare'),
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                ),
                        );
                      },
                    ),
                  ],
                ],
              ],
            ),
          ),
        ],

        // 3. Documents Required for Relevant Schemes (with independent failure/retry handling - Bug 8H)
        heading(
          AppStrings.tr('docs_required_schemes'),
          icon: Icons.fact_check_outlined,
        ),
        if (checklistFailed)
          _sectionBox(
            Row(
              children: [
                const Icon(Icons.cloud_off_rounded, color: _red, size: 20),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Could not load scheme-specific requirements. Your saved documents remain available above.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF991B1B)),
                  ),
                ),
                TextButton(
                  onPressed: load,
                  child: Text(AppStrings.tr('retry')),
                ),
              ],
            ),
            bg: _redBg,
            border: const Color(0xFFFCA5A5),
          )
        else if (relevantDocs.isEmpty)
          _sectionBox(
            const Text(
              'No specific reviewed scheme requirements matched this profile yet. Your eligibility can still be checked using your available information.',
              style: TextStyle(fontSize: 13, color: _muted),
            ),
          )
        else
          for (final doc in relevantDocs) document(doc),

        // 4. Documents Not Yet Declared (Full Catalog & Official Guidance)
        if (undeclaredGroups.isNotEmpty) ...[
          heading(
            AppStrings.tr('docs_not_declared'),
            icon: Icons.playlist_add_outlined,
          ),
          for (final group in undeclaredGroups)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: _slateBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: ExpansionTile(
                  initiallyExpanded: false,
                  shape: const Border(),
                  leading: Icon(group.icon, color: _indigo, size: 20),
                  title: Text(
                    group.title,
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  subtitle: Text(
                    '${group.items.length} not yet declared',
                    style: const TextStyle(fontSize: 11.5, color: _soft),
                  ),
                  children: [
                    for (final item in group.items)
                      ListTile(
                        leading: Icon(item.icon, color: _muted, size: 20),
                        title: Text(
                          item.name,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: _ink,
                          ),
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.description,
                              style: const TextStyle(fontSize: 11.5, color: _muted),
                            ),
                            if (item.guidanceUrl != null)
                              link('How to obtain it', item.guidanceUrl),
                          ],
                        ),
                        trailing: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _indigo,
                            side: const BorderSide(color: _indigo),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                          ),
                          onPressed: () =>
                              _toggleDocumentDeclaration(item.name, true),
                          icon: const Icon(Icons.add_rounded, size: 15),
                          label: Text(
                            AppStrings.tr('declare'),
                            style: const TextStyle(fontSize: 11.5),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ];
    }
    if (section == 'submissions') {
      return [
        _sectionBox(
          const Row(
            children: [
              Icon(Icons.history_rounded, color: _indigo, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Chronological record of your citizen profile submissions.',
                  style: TextStyle(
                    fontFamily: 'Plus Jakarta Sans',
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _ink,
                  ),
                ),
              ),
            ],
          ),
          bg: const Color(0xFFEFF4FF),
          border: const Color(0xFFCBDDF8),
        ),
        const SizedBox(height: 14),
        if (submissions.isEmpty)
          _sectionBox(
            const Row(
              children: [
                Icon(Icons.assignment_outlined, color: _indigo, size: 22),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'No submissions recorded yet. Complete the Citizen Form to save your first profile snapshot.',
                    style: TextStyle(fontSize: 13, color: _muted),
                  ),
                ),
              ],
            ),
          ),
        for (final sub in submissions)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _sectionBox(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          sub['full_name']?.toString().trim().isNotEmpty == true
                              ? sub['full_name'].toString()
                              : 'Citizen Submission',
                          style: const TextStyle(
                            fontFamily: 'Plus Jakarta Sans',
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: _ink,
                          ),
                        ),
                      ),
                      if (sub['profile_completion_percentage'] != null)
                        _pill(
                          '${sub['profile_completion_percentage']}% Complete',
                          _greenBg,
                          _green,
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    [
                      if (sub['occupation']?.toString().trim().isNotEmpty ?? false)
                        sub['occupation'].toString(),
                      if (sub['district']?.toString().trim().isNotEmpty ?? false)
                        sub['district'].toString(),
                      if (sub['state']?.toString().trim().isNotEmpty ?? false)
                        sub['state'].toString(),
                    ].join(' · '),
                    style: const TextStyle(fontSize: 12.5, color: _muted),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      if (sub['submitted_at']?.toString().trim().isNotEmpty ?? false)
                        _pill(
                          'Submitted ${sub['submitted_at'].toString().split('T').first}',
                          Colors.white,
                          _soft,
                          icon: Icons.calendar_today_rounded,
                        ),
                      if (sub['documents'] is List)
                        _pill(
                          '${(sub['documents'] as List).length} documents',
                          _lavender,
                          _indigo,
                        ),
                    ],
                  ),
                ],
              ),
              bg: _slateSurface,
              border: _slateBorder,
            ),
          ),
      ];
    }
    if (section == 'saved') {
      return [
        if (saved.isEmpty)
          _sectionBox(
            const Row(
              children: [
                Icon(Icons.bookmark_border_rounded, color: _indigo, size: 22),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Save a scheme from its details to see it here.',
                    style: TextStyle(fontSize: 13, color: _muted),
                  ),
                ),
              ],
            ),
          ),
        for (final item in data['schemes'])
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: schemeTile(item)),
              IconButton(
                tooltip: 'Remove bookmark',
                icon: const Icon(Icons.bookmark_remove_outlined, color: _red),
                onPressed: () => save({
                  'saved_schemes':
                      saved.where((k) => k != item['scheme_key']).toList(),
                }),
              ),
            ],
          ),
      ];
    }
    if (section == 'reminders') {
      final dates = Map<String, dynamic>.from(profile['reminder_dates'] ?? {});
      return [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            AppStrings.tr('no_push_note'),
            style: const TextStyle(fontSize: 12, color: _soft),
          ),
        ),
        Material(
          color: _slateSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: _slateBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: SwitchListTile(
            activeThumbColor: _indigo,
            title: const Text(
              'Show personal reminders and scheme updates',
              style: TextStyle(
                fontFamily: 'Plus Jakarta Sans',
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: _ink,
              ),
            ),
            value: profile['reminders_enabled'] == true,
            onChanged: (v) => save({'reminders_enabled': v}),
          ),
        ),
        if (profile['reminders_enabled'] == true) ...[
          const SizedBox(height: 14),
          _sectionBox(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _reminderController,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white,
                    labelText: 'Reminder title',
                    helperText: 'Enter a title and choose a date',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: _slateBorder),
                    ),
                  ),
                  onSubmitted: (_) => _pickReminderDate(dates),
                ),
                const SizedBox(height: 10),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _indigo,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(Icons.event_rounded, size: 17),
                  label: const Text('Choose Date & Save Reminder'),
                  onPressed: () => _pickReminderDate(dates),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          for (final event in (data['milestones'] as List?) ?? const [])
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: _slateBorder),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: _lavender,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.notifications_active_outlined, color: _indigo, size: 20),
                  ),
                  title: Text(
                    event['title'].toString(),
                    style: const TextStyle(
                      fontFamily: 'Plus Jakarta Sans',
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                    ),
                  ),
                  subtitle: Text(
                    event['subtitle'].toString(),
                    style: const TextStyle(fontSize: 12, color: _muted),
                  ),
                  trailing: event['date'] != null
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, color: _soft),
                          onPressed: () {
                            final nextDates = Map<String, dynamic>.from(dates)
                              ..remove(event['title']);
                            save({'reminder_dates': nextDates});
                          },
                        )
                      : null,
                  onTap: event['scheme_slug'] == null
                      ? null
                      : () => openGuide(
                            context,
                            'check',
                            key: event['scheme_slug'],
                          ),
                ),
              ),
            ),
        ],
      ];
    }
    return [
      _sectionBox(
        Text(
          label('guidance'),
          style: const TextStyle(
            fontFamily: 'Plus Jakarta Sans',
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: _ink,
          ),
        ),
        bg: _lavender,
        border: const Color(0xFFD6E3FF),
      ),
      const SizedBox(height: 12),
      if (data['summary']['total_evaluated'] == 0)
        _sectionBox(
          const Text(
            'No schemes with reviewed eligibility rules are available yet.',
            style: TextStyle(fontSize: 13, color: _muted),
          ),
        ),
      for (final key in [
        'eligible',
        'needs_more_information',
        'ineligible',
        'application_closed',
      ])
        if (data[key].isNotEmpty) ...[
          heading(
            key == 'application_closed' ? 'Applications closed' : label(key),
          ),
          for (final row in data[key]) schemeTile(row),
        ],
    ];
  }

  Future<void> _pickReminderDate(Map<String, dynamic> dates) async {
    final title = _reminderController.text.trim();
    if (title.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Enter a reminder title first, then choose a date.'),
          ),
        );
      }
      return;
    }
    final day = await showDatePicker(
      context: context,
      firstDate: DateTime.now(),
      lastDate: DateTime(2100),
    );
    if (day != null && mounted) {
      _reminderController.clear();
      await save({
        'reminder_dates': {
          ...dates,
          title: day.toIso8601String().split('T').first,
        },
      });
    }
  }

  Widget _buildBody() {
    if (busy) {
      return const Center(
        child: CircularProgressIndicator(
          valueColor: AlwaysStoppedAnimation<Color>(_indigo),
        ),
      );
    }
    if (failed) {
      return Center(
        child: OutlinedButton(
          onPressed: load,
          child: const Text('Unavailable. Retry'),
        ),
      );
    }
    return ListView(
      controller: widget.sheetController,
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 28),
      children: content(),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.embedded) {
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: _buildBody(),
        ),
      );
    }

    if (widget.asSheet) {
      return Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.grey.shade300,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          if (id.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 14, 14, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      label(section),
                      style: const TextStyle(
                        fontFamily: 'Plus Jakarta Sans',
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: _soft),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
          Expanded(child: _buildBody()),
        ],
      );
    }

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        title: Text(
          officialListing ? 'Scheme details' : label(section),
          style: const TextStyle(
            fontFamily: 'Plus Jakarta Sans',
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _buildBody(),
          ),
        ),
      ),
    );
  }
}
