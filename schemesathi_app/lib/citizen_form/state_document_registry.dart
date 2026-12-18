import 'package:flutter/material.dart';

/// Semantic classification distinguishing citizen record types across India.
enum CitizenDocumentKind {
  familyIdentification('Family Identification'),
  individualIdentification('Individual Identification'),
  rationCard('Ration Card'),
  domicileCertificate('Domicile Certificate'),
  residenceCertificate('Residence Certificate'),
  schemeBeneficiaryCard('Scheme Beneficiary Card'),
  academicRecord('Academic Record'),
  incomeCategoryProof('Income / Category Proof'),
  landEnterpriseRecord('Land / Worker / Enterprise Record');

  final String label;
  const CitizenDocumentKind(this.label);
}

/// Official metadata entry for a state-specific self-declared document.
///
/// Entries are strictly guidance-oriented: selecting a document records
/// self-declared possession only and never collects ID numbers or verifies records.
class StateDocumentEntry {
  final String key;
  final String stateName;
  final String displayName;
  final List<String> alternativeNames;
  final String description;
  final CitizenDocumentKind documentKind;
  final String officialReferenceUrl;
  final String sourceReviewDate;
  final List<String> followUpMetadata;
  final IconData icon;

  const StateDocumentEntry({
    required this.key,
    required this.stateName,
    required this.displayName,
    this.alternativeNames = const [],
    required this.description,
    required this.documentKind,
    required this.officialReferenceUrl,
    required this.sourceReviewDate,
    this.followUpMetadata = const [],
    this.icon = Icons.groups_outlined,
  });

  String get categoryLabel => documentKind.label;
}

/// Registry configuration for a single State or Union Territory.
class StateJurisdictionConfig {
  final String stateName;
  final bool isUnionTerritory;
  final List<StateDocumentEntry> documents;
  final String guidanceNote;

  const StateJurisdictionConfig({
    required this.stateName,
    this.isUnionTerritory = false,
    this.documents = const [],
    required this.guidanceNote,
  });

  bool get hasStateSpecificFamilyDocuments => documents.isNotEmpty;
}

/// Centralized configuration covering all 28 Indian States and 8 Union Territories.
///
/// States without a confirmed citizen-facing Family ID document expose common
/// national and household documents (e.g., Ration Card, Domicile) only.
class StateDocumentRegistry {
  StateDocumentRegistry._();

  static const String _commonOnlyNote =
      'Uses common national and state welfare documents (such as Ration Card and Domicile/Residence Certificate). No separate mandatory state Family ID is assumed.';

  static const Map<String, StateJurisdictionConfig> jurisdictions = {
    'Andhra Pradesh': StateJurisdictionConfig(
      stateName: 'Andhra Pradesh',
      guidanceNote: _commonOnlyNote,
    ),
    'Arunachal Pradesh': StateJurisdictionConfig(
      stateName: 'Arunachal Pradesh',
      guidanceNote: _commonOnlyNote,
    ),
    'Assam': StateJurisdictionConfig(
      stateName: 'Assam',
      guidanceNote: _commonOnlyNote,
    ),
    'Bihar': StateJurisdictionConfig(
      stateName: 'Bihar',
      guidanceNote: _commonOnlyNote,
    ),
    'Chhattisgarh': StateJurisdictionConfig(
      stateName: 'Chhattisgarh',
      guidanceNote: _commonOnlyNote,
    ),
    'Goa': StateJurisdictionConfig(
      stateName: 'Goa',
      guidanceNote: _commonOnlyNote,
    ),
    'Gujarat': StateJurisdictionConfig(
      stateName: 'Gujarat',
      guidanceNote: _commonOnlyNote,
    ),
    'Haryana': StateJurisdictionConfig(
      stateName: 'Haryana',
      guidanceNote:
          'Parivar Pehchan Patra (PPP) is an optional state family identification record alongside common documents.',
      documents: [
        StateDocumentEntry(
          key: 'hr_parivar_pehchan_patra',
          stateName: 'Haryana',
          displayName: 'Parivar Pehchan Patra (PPP)',
          alternativeNames: ['Parivar Pehchan Patra / Family ID', 'PPP'],
          description:
              '8-digit Haryana family identification record used for state pensions, welfare, and DBT schemes.',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl:
              'https://karnal.gov.in/service/parivar-pehchan-patra-yojna/',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Applies only to Haryana residents; do not enter PPP ID numbers.',
          ],
          icon: Icons.family_restroom_outlined,
        ),
      ],
    ),
    'Himachal Pradesh': StateJurisdictionConfig(
      stateName: 'Himachal Pradesh',
      guidanceNote:
          'HimParivar ID is Himachal Pradesh\'s optional state family registry identifier alongside common documents.',
      documents: [
        StateDocumentEntry(
          key: 'hp_himparivar_id',
          stateName: 'Himachal Pradesh',
          displayName: 'HimParivar ID',
          alternativeNames: ['HimParivar', 'Him Parivar Family ID'],
          description:
              'Integrated Himachal Pradesh family database record for accessing state welfare services.',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl: 'https://himparivar.hp.gov.in/about-us',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Optional declaration for Himachal Pradesh state schemes only.',
          ],
          icon: Icons.family_restroom_outlined,
        ),
      ],
    ),
    'Jharkhand': StateJurisdictionConfig(
      stateName: 'Jharkhand',
      guidanceNote:
          'Jharkhand operates the Unified Digital Data Platform (UDDP) Family ID alongside common PDS Ration Card and domicile records.',
      documents: [
        StateDocumentEntry(
          key: 'jh_uddp_family_id',
          stateName: 'Jharkhand',
          displayName: 'UDDP Family ID',
          alternativeNames: ['Jharkhand UDDP Family ID', 'UDDP ID'],
          description:
              'Household identifier linked with Jharkhand\'s Unified Digital Data Platform.',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl: 'https://uddp.jharkhand.gov.in',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Optional declaration for Jharkhand beneficiaries; never treat as universally mandatory.',
          ],
          icon: Icons.groups_outlined,
        ),
      ],
    ),
    'Karnataka': StateJurisdictionConfig(
      stateName: 'Karnataka',
      guidanceNote:
          'Kutumba ID is Karnataka\'s optional social registry family identifier alongside common documents.',
      documents: [
        StateDocumentEntry(
          key: 'ka_kutumba_id',
          stateName: 'Karnataka',
          displayName: 'Kutumba ID',
          alternativeNames: ['Kutumba', 'Karnataka Kutumba ID'],
          description:
              'Karnataka integrated social registry ID for household welfare entitlements.',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl:
              'https://kutumba.karnataka.gov.in/en/Index/AboutUs',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Applies only to Karnataka schemes; do not share ID numbers.',
          ],
          icon: Icons.groups_outlined,
        ),
      ],
    ),
    'Kerala': StateJurisdictionConfig(
      stateName: 'Kerala',
      guidanceNote: _commonOnlyNote,
    ),
    'Madhya Pradesh': StateJurisdictionConfig(
      stateName: 'Madhya Pradesh',
      guidanceNote:
          'Madhya Pradesh uses Samagra Family ID (8-digit) and Samagra Member ID (9-digit) for state social security and scholarship workflows.',
      documents: [
        StateDocumentEntry(
          key: 'mp_samagra_family_id',
          stateName: 'Madhya Pradesh',
          displayName: 'Samagra Family ID',
          alternativeNames: ['Samagra Parivar ID'],
          description:
              '8-digit Madhya Pradesh household ID under the Samagra Social Security Mission.',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl:
              'https://vidisha.nic.in/en/service/social-security/',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Used only for Madhya Pradesh household schemes; not a general national requirement.',
          ],
          icon: Icons.groups_outlined,
        ),
        StateDocumentEntry(
          key: 'mp_samagra_member_id',
          stateName: 'Madhya Pradesh',
          displayName: 'Samagra Member ID',
          alternativeNames: ['Samagra Sadasya ID'],
          description:
              '9-digit individual citizen identifier under Madhya Pradesh Samagra portal.',
          documentKind: CitizenDocumentKind.individualIdentification,
          officialReferenceUrl:
              'https://vidisha.nic.in/en/service/social-security/',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Distinguished from 8-digit Samagra Family ID; Madhya Pradesh only.',
          ],
          icon: Icons.badge_outlined,
        ),
      ],
    ),
    'Maharashtra': StateJurisdictionConfig(
      stateName: 'Maharashtra',
      guidanceNote:
          'Mahasarathi Family ID (integrated with DigiLocker) is Maharashtra\'s optional household identifier alongside common documents.',
      documents: [
        StateDocumentEntry(
          key: 'mh_mahasarathi_family_id',
          stateName: 'Maharashtra',
          displayName: 'Mahasarathi Family ID',
          alternativeNames: ['MahaSarathi Family ID', 'Maha ID'],
          description:
              'Maharashtra unified household ID available on DigiLocker for state welfare access.',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl:
              'https://www.pib.gov.in/PressReleasePage.aspx?PRID=2273984',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Optional declaration for Maharashtra schemes; distinct from Ration Card and Domicile.',
          ],
          icon: Icons.groups_outlined,
        ),
      ],
    ),
    'Manipur': StateJurisdictionConfig(
      stateName: 'Manipur',
      guidanceNote: _commonOnlyNote,
    ),
    'Meghalaya': StateJurisdictionConfig(
      stateName: 'Meghalaya',
      guidanceNote: _commonOnlyNote,
    ),
    'Mizoram': StateJurisdictionConfig(
      stateName: 'Mizoram',
      guidanceNote: _commonOnlyNote,
    ),
    'Nagaland': StateJurisdictionConfig(
      stateName: 'Nagaland',
      guidanceNote: _commonOnlyNote,
    ),
    'Odisha': StateJurisdictionConfig(
      stateName: 'Odisha',
      guidanceNote: _commonOnlyNote,
    ),
    'Punjab': StateJurisdictionConfig(
      stateName: 'Punjab',
      guidanceNote: _commonOnlyNote,
    ),
    'Rajasthan': StateJurisdictionConfig(
      stateName: 'Rajasthan',
      guidanceNote:
          'Jan Aadhaar is Rajasthan\'s state family identification card alongside common documents.',
      documents: [
        StateDocumentEntry(
          key: 'rj_jan_aadhaar',
          stateName: 'Rajasthan',
          displayName: 'Jan Aadhaar',
          alternativeNames: ['Jan Aadhaar Card', 'Rajasthan Jan Aadhaar'],
          description:
              'Rajasthan unified household and member card used for state DBT and welfare delivery.',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl:
              'https://janaadhaar.rajasthan.gov.in/content/raj/janaadhaar/en/about-us.html',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Applicable to Rajasthan residents; never collect Jan Aadhaar card numbers.',
          ],
          icon: Icons.credit_card_rounded,
        ),
      ],
    ),
    'Sikkim': StateJurisdictionConfig(
      stateName: 'Sikkim',
      guidanceNote: _commonOnlyNote,
    ),
    'Tamil Nadu': StateJurisdictionConfig(
      stateName: 'Tamil Nadu',
      guidanceNote: _commonOnlyNote,
    ),
    'Telangana': StateJurisdictionConfig(
      stateName: 'Telangana',
      guidanceNote: _commonOnlyNote,
    ),
    'Tripura': StateJurisdictionConfig(
      stateName: 'Tripura',
      guidanceNote: _commonOnlyNote,
    ),
    'Uttar Pradesh': StateJurisdictionConfig(
      stateName: 'Uttar Pradesh',
      guidanceNote:
          'UP Family ID (Ek Parivar Ek Pahchan), integrated with DigiLocker, maps Uttar Pradesh households alongside Ration Card.',
      documents: [
        StateDocumentEntry(
          key: 'up_family_id',
          stateName: 'Uttar Pradesh',
          displayName: 'UP Family ID / Ek Parivar Ek Pahchan',
          alternativeNames: [
            'UP Family ID',
            'Ek Parivar Ek Pahchan',
          ],
          description:
              '12-digit Uttar Pradesh household identifier available on DigiLocker (Ration Card holders use mapped ID).',
          documentKind: CitizenDocumentKind.familyIdentification,
          officialReferenceUrl:
              'https://www.pib.gov.in/PressReleasePage.aspx?PRID=2273952',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Applicable only to Uttar Pradesh residents; distinct from other states\' Family IDs.',
          ],
          icon: Icons.groups_outlined,
        ),
      ],
    ),
    'Uttarakhand': StateJurisdictionConfig(
      stateName: 'Uttarakhand',
      guidanceNote:
          'Pariwar Register Nakal (Kutumb Register) copy is an official Panchayat/Apuni Sarkar household register extract in Uttarakhand.',
      documents: [
        StateDocumentEntry(
          key: 'uk_pariwar_register',
          stateName: 'Uttarakhand',
          displayName: 'Pariwar Register Nakal (Kutumb Register)',
          alternativeNames: ['Parivar Register', 'Kutumb Register'],
          description:
              'Official Gram Panchayat / Apuni Sarkar family register copy recording household members.',
          documentKind: CitizenDocumentKind.residenceCertificate,
          officialReferenceUrl: 'https://eservices.uk.gov.in',
          sourceReviewDate: '2026-12-18',
          followUpMetadata: [
            'Classified as local Family/Residence Register extract in Uttarakhand.',
          ],
          icon: Icons.receipt_long_outlined,
        ),
      ],
    ),
    'West Bengal': StateJurisdictionConfig(
      stateName: 'West Bengal',
      guidanceNote: _commonOnlyNote,
    ),
    // 8 Union Territories
    'Andaman and Nicobar Islands': StateJurisdictionConfig(
      stateName: 'Andaman and Nicobar Islands',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
    'Chandigarh': StateJurisdictionConfig(
      stateName: 'Chandigarh',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
    'Dadra and Nagar Haveli and Daman and Diu': StateJurisdictionConfig(
      stateName: 'Dadra and Nagar Haveli and Daman and Diu',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
    'Delhi (NCT)': StateJurisdictionConfig(
      stateName: 'Delhi (NCT)',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
    'Jammu and Kashmir': StateJurisdictionConfig(
      stateName: 'Jammu and Kashmir',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
    'Ladakh': StateJurisdictionConfig(
      stateName: 'Ladakh',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
    'Lakshadweep': StateJurisdictionConfig(
      stateName: 'Lakshadweep',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
    'Puducherry': StateJurisdictionConfig(
      stateName: 'Puducherry',
      isUnionTerritory: true,
      guidanceNote: _commonOnlyNote,
    ),
  };

  static StateJurisdictionConfig? configForState(String? rawState) {
    final trimmed = rawState?.trim() ?? '';
    if (trimmed.isEmpty ||
        trimmed.toLowerCase() == 'all' ||
        trimmed.toLowerCase() == 'all states') {
      return null;
    }
    final exact = jurisdictions[trimmed];
    if (exact != null) return exact;
    final lower = trimmed.toLowerCase();
    for (final entry in jurisdictions.entries) {
      if (entry.key.toLowerCase() == lower) return entry.value;
    }
    return null;
  }

  static List<StateDocumentEntry> documentsForState(String? rawState) =>
      configForState(rawState)?.documents ?? const [];

  static Iterable<StateDocumentEntry> get allStateDocuments sync* {
    for (final cfg in jurisdictions.values) {
      yield* cfg.documents;
    }
  }

  static String _norm(String raw) =>
      raw.trim().replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  /// Resolves a state-specific document name without cross-contaminating states.
  /// When [preferredState] is provided, matches within that state first before
  /// checking unique global display names across other states.
  static StateDocumentEntry? findStateDocument(
    String name, {
    String? preferredState,
  }) {
    final target = _norm(name);
    if (target.isEmpty) return null;

    if (preferredState != null && preferredState.trim().isNotEmpty) {
      for (final doc in documentsForState(preferredState)) {
        if (_norm(doc.displayName) == target ||
            doc.alternativeNames.any((a) => _norm(a) == target)) {
          return doc;
        }
      }
    }

    StateDocumentEntry? match;
    for (final doc in allStateDocuments) {
      final matches = _norm(doc.displayName) == target ||
          doc.alternativeNames.any((a) => _norm(a) == target);
      if (matches) {
        // Reject ambiguous alias collisions across multiple states when no
        // preferred state is given.
        if (match != null && match.stateName != doc.stateName) {
          return null;
        }
        match = doc;
      }
    }
    return match;
  }
}
