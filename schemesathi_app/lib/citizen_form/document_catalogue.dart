import 'package:flutter/material.dart';

import 'state_document_registry.dart';

/// Conflict between a profile certificate status (e.g. Pending / No) and
/// a checked possession declaration.
class DocumentDeclarationConflict {
  final String docName;
  final String profileFieldKey;
  final String humanStatus;
  final String availableStatusValue;
  final String reason;

  const DocumentDeclarationConflict({
    required this.docName,
    required this.profileFieldKey,
    required this.humanStatus,
    required this.availableStatusValue,
    required this.reason,
  });
}

/// Metadata for a self-declared citizen document or record.
class DocumentCatalogItem {
  final String name;
  final String categoryId;
  final String tag;
  final String description;
  final IconData icon;
  final CitizenDocumentKind documentKind;
  final List<String> aliases;
  final String? guidanceUrl;
  final String? stateName;
  final String? sourceReviewDate;
  final bool farmerRelevant;
  final bool studentRelevant;

  const DocumentCatalogItem({
    required this.name,
    required this.categoryId,
    required this.tag,
    required this.description,
    required this.icon,
    this.documentKind = CitizenDocumentKind.schemeBeneficiaryCard,
    this.aliases = const [],
    this.guidanceUrl,
    this.stateName,
    this.sourceReviewDate,
    this.farmerRelevant = false,
    this.studentRelevant = false,
  });

  factory DocumentCatalogItem.fromStateEntry(StateDocumentEntry entry) {
    return DocumentCatalogItem(
      name: entry.displayName,
      categoryId: 'state_specific',
      tag: entry.categoryLabel.toUpperCase(),
      description: entry.description,
      icon: entry.icon,
      documentKind: entry.documentKind,
      aliases: entry.alternativeNames,
      guidanceUrl: entry.officialReferenceUrl,
      stateName: entry.stateName,
      sourceReviewDate: entry.sourceReviewDate,
    );
  }
}

/// Grouping of citizen documents shown in Step 5 and My Documents.
class DocumentCategoryGroup {
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final List<DocumentCatalogItem> items;
  final String? infoNote;

  const DocumentCategoryGroup({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.items,
    this.infoNote,
  });
}

/// Shared centralized citizen document catalogue across Step 5 of the
/// Citizen Profile Form and the My Documents modal.
///
/// Selecting any item only records self-declared possession; it does not verify
/// document authenticity or establish scheme eligibility on its own.
class DocumentCatalog {
  DocumentCatalog._();

  static const List<DocumentCategoryGroup> coreGroups = [
    DocumentCategoryGroup(
      id: 'identity',
      title: '1. Identity & Personal IDs',
      subtitle: 'Aadhaar, PAN, Voter ID Card, Driving Licence',
      icon: Icons.badge_outlined,
      items: [
        DocumentCatalogItem(
          name: 'Aadhaar Card',
          categoryId: 'identity',
          tag: 'INDIVIDUAL ID',
          documentKind: CitizenDocumentKind.individualIdentification,
          description:
              'Commonly used for citizen identity matching and DBT bank seeding.',
          icon: Icons.fingerprint_rounded,
          aliases: ['Aadhaar Card (UIDAI)'],
          guidanceUrl: 'https://uidai.gov.in',
        ),
        DocumentCatalogItem(
          name: 'PAN Card',
          categoryId: 'identity',
          tag: 'TAX / BANKING',
          documentKind: CitizenDocumentKind.individualIdentification,
          description:
              'Permanent Account Number used for higher stipends, MSME credit and banking.',
          icon: Icons.credit_card_rounded,
          aliases: ['Permanent Account Number (PAN) Card'],
        ),
        DocumentCatalogItem(
          name: 'Voter ID Card',
          categoryId: 'identity',
          tag: 'ELECTORAL ID',
          documentKind: CitizenDocumentKind.individualIdentification,
          description:
              'Electoral Photo Identity Card (EPIC) issued by Election Commission of India.',
          icon: Icons.how_to_vote_outlined,
          aliases: ['Voter ID Card (EPIC)'],
        ),
        DocumentCatalogItem(
          name: 'Driving Licence',
          categoryId: 'identity',
          tag: 'TRANSPORT ID',
          documentKind: CitizenDocumentKind.individualIdentification,
          description:
              'Official driving licence for commercial worker & mobility schemes.',
          icon: Icons.directions_car_outlined,
          aliases: ['Driving Licence (DL)'],
          guidanceUrl: 'https://parivahan.gov.in',
        ),
      ],
    ),
    DocumentCategoryGroup(
      id: 'residence',
      title: '2. Residence & Household',
      subtitle: 'Ration Card, Domicile, Residence & DBT Bank Account',
      icon: Icons.home_work_outlined,
      items: [
        DocumentCatalogItem(
          name: 'Ration Card',
          categoryId: 'residence',
          tag: 'RATION CARD',
          documentKind: CitizenDocumentKind.rationCard,
          description:
              'NFSA or State PDS household card identifying family members.',
          icon: Icons.receipt_long_outlined,
          aliases: ['Ration Card (NFSA or State PDS)'],
        ),
        DocumentCatalogItem(
          name: 'Domicile Certificate',
          categoryId: 'residence',
          tag: 'DOMICILE',
          documentKind: CitizenDocumentKind.domicileCertificate,
          description:
              'Permanent state domicile certificate confirming native domicile quotas.',
          icon: Icons.location_city_outlined,
          aliases: [
            'State Domicile / Resident Certificate',
            'Domicile / Resident Certificate',
          ],
        ),
        DocumentCatalogItem(
          name: 'Residence Certificate',
          categoryId: 'residence',
          tag: 'RESIDENCE PROOF',
          documentKind: CitizenDocumentKind.residenceCertificate,
          description:
              'Local / revenue residence proof confirming current residential address.',
          icon: Icons.home_outlined,
        ),
        DocumentCatalogItem(
          name: 'Aadhaar-linked Bank Account',
          categoryId: 'residence',
          tag: 'ACTIVE DBT',
          documentKind: CitizenDocumentKind.schemeBeneficiaryCard,
          description:
              'Bank account explicitly seeded with Aadhaar (NPCI/DBT) for Direct Benefit Transfer.',
          icon: Icons.account_balance_outlined,
          aliases: [
            'Aadhaar-Seeded Bank Account',
            'Aadhaar-linked bank account status',
          ],
          guidanceUrl: 'https://pmjdy.gov.in',
        ),
      ],
    ),
    DocumentCategoryGroup(
      id: 'income_category',
      title: '3. Income & Category Proofs',
      subtitle: 'Income, BPL, Caste & OBC-NCL Certificates',
      icon: Icons.verified_outlined,
      items: [
        DocumentCatalogItem(
          name: 'Income Certificate',
          categoryId: 'income_category',
          tag: 'INCOME PROOF',
          documentKind: CitizenDocumentKind.incomeCategoryProof,
          description:
              'Revenue or Tehsildar issued household annual income certificate.',
          icon: Icons.currency_rupee_rounded,
          aliases: ['Annual Income Certificate'],
        ),
        DocumentCatalogItem(
          name: 'BPL Card',
          categoryId: 'income_category',
          tag: 'BPL HOUSEHOLD',
          documentKind: CitizenDocumentKind.rationCard,
          description:
              'Below Poverty Line / Antyodaya card for priority household fee waivers.',
          icon: Icons.volunteer_activism_outlined,
          aliases: ['Below Poverty Line (BPL) Card'],
        ),
        DocumentCatalogItem(
          name: 'Caste Certificate',
          categoryId: 'income_category',
          tag: 'CATEGORY PROOF',
          documentKind: CitizenDocumentKind.incomeCategoryProof,
          description:
              'State revenue issued SC / ST / OBC category certificate.',
          icon: Icons.assignment_ind_outlined,
          aliases: ['Digital Caste Certificate (SC/ST/OBC)'],
        ),
        DocumentCatalogItem(
          name: 'OBC Non-Creamy Layer Certificate',
          categoryId: 'income_category',
          tag: 'OBC-NCL',
          documentKind: CitizenDocumentKind.incomeCategoryProof,
          description:
              'Valid OBC Non-Creamy Layer certificate for central and state reservations.',
          icon: Icons.workspace_premium_outlined,
          aliases: ['OBC Non-Creamy Layer (NCL) Certificate'],
        ),
      ],
    ),
    DocumentCategoryGroup(
      id: 'academic_special',
      title: '4. Academic & Special Records',
      subtitle: 'Marksheets, Student ID, Health, UDID, e-Shram, Udyam',
      icon: Icons.school_outlined,
      items: [
        DocumentCatalogItem(
          name: 'Class 10th or 12th Marksheet',
          categoryId: 'academic_special',
          tag: 'EDUCATION',
          documentKind: CitizenDocumentKind.academicRecord,
          description:
              'Academic marksheet used for date of birth and scholarship merit checks.',
          icon: Icons.menu_book_outlined,
          studentRelevant: true,
        ),
        DocumentCatalogItem(
          name: 'College Bonafide Certificate',
          categoryId: 'academic_special',
          tag: 'STUDENT',
          documentKind: CitizenDocumentKind.academicRecord,
          description:
              'Institution certificate confirming active school or college enrolment.',
          icon: Icons.school_outlined,
          aliases: ['College Bonafide / Enrolment Certificate'],
          studentRelevant: true,
        ),
        DocumentCatalogItem(
          name: 'APAAR / ABC Student ID',
          categoryId: 'academic_special',
          tag: 'STUDENT ID',
          documentKind: CitizenDocumentKind.academicRecord,
          description:
              'Academic Bank of Credits / APAAR student identifier.',
          icon: Icons.qr_code_2_rounded,
          guidanceUrl: 'https://www.abc.gov.in',
          studentRelevant: true,
        ),
        DocumentCatalogItem(
          name: 'Ayushman Bharat Card',
          categoryId: 'academic_special',
          tag: 'SCHEME CARD',
          documentKind: CitizenDocumentKind.schemeBeneficiaryCard,
          description:
              'PM-JAY beneficiary health card for cashless hospital treatment.',
          icon: Icons.health_and_safety_outlined,
          aliases: ['Ayushman Bharat (PM-JAY) Card'],
          guidanceUrl: 'https://beneficiary.nha.gov.in',
        ),
        DocumentCatalogItem(
          name: 'UDID Card',
          categoryId: 'academic_special',
          tag: 'DISABILITY CARD',
          documentKind: CitizenDocumentKind.schemeBeneficiaryCard,
          description:
              'Unique Disability ID card for disability pensions and assistive aid schemes.',
          icon: Icons.accessible_rounded,
          aliases: ['Unique Disability ID (UDID) Card'],
          guidanceUrl: 'https://www.swavlambancard.gov.in',
        ),
        DocumentCatalogItem(
          name: 'e-Shram Registration',
          categoryId: 'academic_special',
          tag: 'WORKER CARD',
          documentKind: CitizenDocumentKind.schemeBeneficiaryCard,
          description:
              'Universal Account Number card for unorganized sector workers.',
          icon: Icons.engineering_outlined,
          aliases: ['e-Shram Universal Account Number (UAN)'],
          guidanceUrl: 'https://eshram.gov.in',
        ),
        DocumentCatalogItem(
          name: 'MSME Udyam Registration',
          categoryId: 'academic_special',
          tag: 'ENTERPRISE',
          documentKind: CitizenDocumentKind.landEnterpriseRecord,
          description:
              'Official Udyam registration certificate for micro and small enterprises.',
          icon: Icons.storefront_outlined,
          guidanceUrl: 'https://udyamregistration.gov.in',
        ),
        DocumentCatalogItem(
          name: 'DigiLocker Account',
          categoryId: 'academic_special',
          tag: 'DIGITAL WALLET',
          documentKind: CitizenDocumentKind.schemeBeneficiaryCard,
          description:
              'Digital wallet for fetching issued government certificates.',
          icon: Icons.folder_shared_outlined,
          aliases: ['DigiLocker Verified Account'],
          guidanceUrl: 'https://www.digilocker.gov.in',
        ),
      ],
    ),
  ];

  static const List<DocumentCatalogItem> agriculturalRecords = [
    DocumentCatalogItem(
      name: 'Agricultural Land Record (Khatauni / 7/12 Extract)',
      categoryId: 'agriculture',
      tag: 'LAND RECORD',
      documentKind: CitizenDocumentKind.landEnterpriseRecord,
      description:
          'State revenue Record of Rights (RoR / Khatauni / 7/12) showing cultivable holding, if owned.',
      icon: Icons.agriculture_outlined,
      farmerRelevant: true,
    ),
    DocumentCatalogItem(
      name: 'Farmer Registration / PM-KISAN ID',
      categoryId: 'agriculture',
      tag: 'FARMER ID',
      documentKind: CitizenDocumentKind.schemeBeneficiaryCard,
      description:
          'State AgriStack Farmer Registry or PM-KISAN beneficiary registration record.',
      icon: Icons.eco_outlined,
      farmerRelevant: true,
      guidanceUrl: 'https://pmkisan.gov.in',
    ),
    DocumentCatalogItem(
      name: 'Kisan Credit Card / Crop Loan Passbook',
      categoryId: 'agriculture',
      tag: 'AGRI CREDIT',
      documentKind: CitizenDocumentKind.schemeBeneficiaryCard,
      description:
          'Bank passbook or Kisan Credit Card record for agricultural credit and crop insurance.',
      icon: Icons.account_balance_wallet_outlined,
      farmerRelevant: true,
    ),
  ];

  static final Map<String, DocumentCatalogItem> _byNormalizedKey = _buildIndex();

  static String _norm(String raw) =>
      raw.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  static Map<String, DocumentCatalogItem> _buildIndex() {
    final map = <String, DocumentCatalogItem>{};
    for (final group in coreGroups) {
      for (final item in group.items) {
        map[_norm(item.name)] = item;
        for (final alias in item.aliases) {
          map[_norm(alias)] = item;
        }
      }
    }
    for (final item in agriculturalRecords) {
      map[_norm(item.name)] = item;
      for (final alias in item.aliases) {
        map[_norm(alias)] = item;
      }
    }
    return map;
  }

  /// Resolves a stored or API document label to its canonical catalog entry
  /// when known (checking core groups and state-specific registry safely),
  /// or returns null for custom/backend-specific entries.
  static DocumentCatalogItem? findItem(String name, {String? stateName}) {
    final coreMatch = _byNormalizedKey[_norm(name)];
    if (coreMatch != null) return coreMatch;
    final stateEntry = StateDocumentRegistry.findStateDocument(
      name,
      preferredState: stateName,
    );
    if (stateEntry != null) {
      return DocumentCatalogItem.fromStateEntry(stateEntry);
    }
    return null;
  }

  /// Normalizes a document name for deduplication and matching, preserving
  /// any unfamiliar or backend-specific entry verbatim (whitespace-trimmed).
  static String canonicalName(String raw, {String? stateName}) {
    final cleaned = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.isEmpty) return '';
    return findItem(cleaned, stateName: stateName)?.name ?? cleaned;
  }

  /// Normalizes and deduplicates a list of declared document names while
  /// preserving insertion order and unfamiliar entries.
  static List<String> normalizeList(
    Iterable<dynamic> rawDocs, {
    String? stateName,
  }) {
    final seen = <String>{};
    final result = <String>[];
    for (final entry in rawDocs) {
      if (entry == null) continue;
      final canonical = canonicalName(entry.toString(), stateName: stateName);
      if (canonical.isEmpty) continue;
      final key = _norm(canonical);
      if (seen.add(key)) {
        result.add(canonical);
      }
    }
    return result;
  }

  /// Checks whether [targetName] matches any entry in [declaredDocs]
  /// (case-insensitive, alias-aware, preserving exact backend matching semantics).
  static bool containsDocument(
    Iterable<String> declaredDocs,
    String targetName, {
    String? stateName,
  }) {
    final targetKey = _norm(canonicalName(targetName, stateName: stateName));
    if (targetKey.isEmpty) return false;
    return declaredDocs.any(
      (d) => _norm(canonicalName(d, stateName: stateName)) == targetKey,
    );
  }

  /// Returns groups combining the 4 core categories, the active state's
  /// optional Family Identification documents (when confirmed for that state),
  /// farmer records, dynamic preview suggestions, and previously saved items.
  static List<DocumentCategoryGroup> buildFormGroups({
    required String occupation,
    String? stateName,
    required Iterable<String> previewSuggestions,
    required Iterable<String> savedDocuments,
  }) {
    final groups = <DocumentCategoryGroup>[...coreGroups];
    final knownNames = <String>{
      for (final g in coreGroups)
        for (final item in g.items) _norm(item.name),
    };

    final stateConfig = StateDocumentRegistry.configForState(stateName);
    if (stateConfig != null && stateConfig.hasStateSpecificFamilyDocuments) {
      final stateItems = stateConfig.documents
          .map(DocumentCatalogItem.fromStateEntry)
          .toList();
      groups.add(
        DocumentCategoryGroup(
          id: 'state_specific',
          title:
              '${groups.length + 1}. State-Specific Documents (${stateConfig.stateName})',
          subtitle:
              'Optional regional family or citizen IDs for ${stateConfig.stateName}',
          icon: Icons.location_on_outlined,
          infoNote: stateConfig.guidanceNote,
          items: stateItems,
        ),
      );
      for (final item in stateItems) {
        knownNames.add(_norm(item.name));
      }
    }

    final showFarmerGroup = occupation == 'Farmer' ||
        agriculturalRecords.any(
          (item) =>
              containsDocument(savedDocuments, item.name, stateName: stateName) ||
              containsDocument(previewSuggestions, item.name, stateName: stateName),
        );
    if (showFarmerGroup) {
      groups.add(
        DocumentCategoryGroup(
          id: 'agriculture',
          title: '${groups.length + 1}. Farmer & Land Records (Optional)',
          subtitle: 'Agricultural land records, Farmer ID & KCC',
          icon: Icons.agriculture_outlined,
          items: agriculturalRecords,
        ),
      );
      for (final item in agriculturalRecords) {
        knownNames.add(_norm(item.name));
      }
    }

    final extraItems = <DocumentCatalogItem>[];
    final extraSeen = <String>{};
    for (final raw in [...previewSuggestions, ...savedDocuments]) {
      final canonical = canonicalName(raw, stateName: stateName);
      if (canonical.isEmpty) continue;
      final key = _norm(canonical);
      if (knownNames.contains(key) || !extraSeen.add(key)) continue;
      final meta = findItem(canonical, stateName: stateName);
      if (meta != null) {
        extraItems.add(
          DocumentCatalogItem(
            name: meta.name,
            categoryId: 'additional',
            tag: meta.stateName != null
                ? '${meta.stateName!.toUpperCase()} · SAVED'
                : meta.tag,
            description: meta.stateName != null
                ? '${meta.description} (Previously declared under ${meta.stateName}.)'
                : meta.description,
            icon: meta.icon,
            documentKind: meta.documentKind,
            guidanceUrl: meta.guidanceUrl,
            stateName: meta.stateName,
            sourceReviewDate: meta.sourceReviewDate,
          ),
        );
      } else {
        final isSuggested = containsDocument(
          previewSuggestions,
          canonical,
          stateName: stateName,
        );
        extraItems.add(
          DocumentCatalogItem(
            name: canonical,
            categoryId: 'additional',
            tag: isSuggested ? 'SUGGESTED' : 'SAVED',
            description: isSuggested
                ? 'Requested by one or more matching scheme guidelines.'
                : 'Previously declared on your citizen profile.',
            icon: Icons.description_outlined,
          ),
        );
      }
    }

    if (extraItems.isNotEmpty) {
      groups.add(
        DocumentCategoryGroup(
          id: 'additional',
          title: '${groups.length + 1}. Scheme-Suggested & Saved Records',
          subtitle: 'Additional scheme requirements or previously saved declarations',
          icon: Icons.auto_awesome_outlined,
          items: extraItems,
        ),
      );
    }
    return groups;
  }

  /// Applies a single document declaration toggle ([declared] = true to add,
  /// false to remove) to [existingDocs] without altering unrelated items,
  /// draft-only selections, intentional removals, or unfamiliar/state docs.
  static List<String> applyDocumentDelta(
    Iterable<dynamic> existingDocs,
    String targetDoc, {
    required bool declared,
    String? stateName,
  }) {
    final normalized = normalizeList(existingDocs, stateName: stateName);
    final canonicalTarget = canonicalName(targetDoc, stateName: stateName);
    if (canonicalTarget.isEmpty) return normalized;
    final targetKey = _norm(canonicalTarget);
    if (declared) {
      final exists = normalized.any(
        (d) => _norm(canonicalName(d, stateName: stateName)) == targetKey,
      );
      if (exists) return normalized;
      return [...normalized, canonicalTarget];
    }
    return normalized
        .where(
          (d) => _norm(canonicalName(d, stateName: stateName)) != targetKey,
        )
        .toList();
  }

  /// Detects contradictions between profile certificate status answers and
  /// declared possession documents consistently across Citizen Form, My Documents,
  /// and Scheme Details.
  static List<DocumentDeclarationConflict> findDeclarationConflicts({
    required Iterable<String> declaredDocs,
    String? incomeCertStatus,
    String? casteCertStatus,
    String? domicileStatus,
    bool includeSensitiveStatuses = true,
    String? stateName,
  }) {
    final normalized = normalizeList(declaredDocs, stateName: stateName);
    final conflicts = <DocumentDeclarationConflict>[];

    void addIfConflicting({
      required String docName,
      required String fieldKey,
      required String? rawStatus,
      required bool isPendingOrAbsent,
      required String humanStatus,
      required String availableStatusValue,
    }) {
      if (!isPendingOrAbsent) return;
      if (!containsDocument(normalized, docName, stateName: stateName)) return;
      conflicts.add(
        DocumentDeclarationConflict(
          docName: docName,
          profileFieldKey: fieldKey,
          humanStatus: humanStatus,
          availableStatusValue: availableStatusValue,
          reason:
              'You marked $docName as "$humanStatus", while also declaring it as available.',
        ),
      );
    }

    if (includeSensitiveStatuses) {
      final inc = (incomeCertStatus ?? '').trim();
      addIfConflicting(
        docName: 'Income Certificate',
        fieldKey: 'income_certificate_status',
        rawStatus: inc,
        isPendingOrAbsent: inc == 'Application Pending' ||
            inc == 'No' ||
            inc == "Not Sure / Don't Know",
        humanStatus: inc,
        availableStatusValue: 'Yes (Available & Valid)',
      );
      final caste = (casteCertStatus ?? '').trim();
      addIfConflicting(
        docName: 'Caste Certificate',
        fieldKey: 'caste_certificate_status',
        rawStatus: caste,
        isPendingOrAbsent: caste == 'Application Pending' ||
            caste == 'No' ||
            caste == "Not Sure / Don't Know",
        humanStatus: caste,
        availableStatusValue: 'Yes (Available)',
      );
    }

    final dom = (domicileStatus ?? '').trim();
    addIfConflicting(
      docName: 'Domicile Certificate',
      fieldKey: 'domicile_status',
      rawStatus: dom,
      isPendingOrAbsent: dom == 'in_progress' || dom == 'no',
      humanStatus: dom == 'in_progress' ? 'Applied / In Progress' : 'Do not have',
      availableStatusValue: 'yes',
    );

    return conflicts;
  }

  /// Checks whether declaring [targetDoc] creates a conflict with existing
  /// certificate statuses (for pre-toggle prompts in My Documents & Scheme Details).
  static DocumentDeclarationConflict? potentialConflictOnDeclare({
    required String targetDoc,
    String? incomeCertStatus,
    String? casteCertStatus,
    String? domicileStatus,
    bool includeSensitiveStatuses = true,
    String? stateName,
  }) {
    final conflicts = findDeclarationConflicts(
      declaredDocs: [targetDoc],
      incomeCertStatus: incomeCertStatus,
      casteCertStatus: casteCertStatus,
      domicileStatus: domicileStatus,
      includeSensitiveStatuses: includeSensitiveStatuses,
      stateName: stateName,
    );
    return conflicts.isEmpty ? null : conflicts.first;
  }
}
