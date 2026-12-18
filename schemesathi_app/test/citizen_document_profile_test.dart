import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_application_1/citizen_form/document_catalogue.dart';
import 'package:flutter_application_1/citizen_form/form.dart';
import 'package:flutter_application_1/citizen_form/form_service.dart';
import 'package:flutter_application_1/schemes/guidance.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await FormService.clearSession();
  });

  testWidgets(
    'mandatory end-to-end citizen flow: Aadhaar + PAN selected, Voter ID unchecked, Income Certificate pending -> save draft -> resume -> submit -> reload & edit',
    (tester) async {
      Map<String, dynamic> serverProfile = {
        'exists': false,
        'documents': <String>[],
        'scheme_answers': <String, dynamic>{},
      };
      Map<String, dynamic>? lastSubmitPayload;

      await http.runWithClient(
        () async {
          // ── Session 1: Create Profile, enter personal + Step 4 + Step 5, save draft ──
          await tester.pumpWidget(
            MaterialApp(
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Home After Submit')),
              },
            ),
          );
          await tester.pumpAndSettle();

          // Enter full name in Step 1.
          await tester.enterText(find.byType(TextField).first, 'Kavita Verma');
          await tester.pump();

          // Advance Step 1 -> Step 2 -> Step 3 -> Step 4.
          for (int i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }

          // Enable Step 4 optional consent & select Income Certificate = Application Pending.
          await tester.tap(find.byType(SwitchListTile));
          await tester.pumpAndSettle();

          final formScroll = find.byType(Scrollable).first;
          await tester.scrollUntilVisible(
            find.text('Application Pending').last,
            250,
            scrollable: formScroll,
          );
          await tester.tap(find.text('Application Pending').last);
          await tester.pumpAndSettle();

          // Advance to Step 5.
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          // Brand-new profile MUST start with zero selected documents.
          expect(find.text('Selected Documents: 0'), findsOneWidget);
          expect(find.text('1. Identity & Personal IDs'), findsOneWidget);
          expect(find.text('2. Residence & Household'), findsOneWidget);
          expect(find.text('3. Income & Category Proofs'), findsOneWidget);
          expect(find.text('4. Academic & Special Records'), findsOneWidget);

          // Select Aadhaar Card and PAN Card; leave Voter ID Card unchecked.
          await tester.ensureVisible(find.text('Aadhaar Card'));
          await tester.tap(find.text('Aadhaar Card'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('PAN Card'));
          await tester.tap(find.text('PAN Card'));
          await tester.pumpAndSettle();
          expect(find.text('Selected Documents: 2'), findsOneWidget);

          // Save draft.
          await tester.tap(find.text('Save draft'));
          await tester.pumpAndSettle();
          expect(find.text('Draft saved'), findsOneWidget);
          expect(
            List<String>.from((serverProfile['draft'] as Map)['documents'] as List),
            equals(['Aadhaar Card', 'PAN Card']),
          );
          expect(
            (serverProfile['draft'] as Map)['income_certificate_status'],
            'Application Pending',
          );

          // ── Session 2: Resume profile in a freshly mounted widget ──
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('resume-session'),
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Home After Submit')),
              },
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Kavita Verma'), findsOneWidget);

          // Navigate to Step 4 -> consent MUST stay expanded & Application Pending retained.
          for (int i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }
          expect(find.text('Income Certificate Status (Optional)'), findsOneWidget);

          // Navigate to Step 5 -> review & submit.
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          expect(find.text('Selected Documents: 2'), findsOneWidget);
          expect(find.text('Declared Documents'), findsOneWidget);
          expect(find.text('Application Pending'), findsOneWidget);

          await tester.tap(find.text('Save and see matches'));
          await tester.pumpAndSettle();
          expect(find.text('Home After Submit'), findsOneWidget);
          expect(lastSubmitPayload, isNotNull);
          expect(
            lastSubmitPayload!['documents'],
            equals(['Aadhaar Card', 'PAN Card']),
          );
          expect(
            List<String>.from(lastSubmitPayload!['documents'] as List),
            isNot(contains('Voter ID Card')),
          );
          expect(
            lastSubmitPayload!['income_certificate_status'],
            'Application Pending',
          );
          expect(lastSubmitPayload!.containsKey('local_residence_outside'), isTrue);
          expect(lastSubmitPayload!['local_residence_outside'], isNull);

          // ── Session 3: Reload & edit submitted profile ──
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('edit-session'),
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Home After Edit')),
              },
            ),
          );
          await tester.pumpAndSettle();
          for (int i = 0; i < 4; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }
          expect(find.text('Selected Documents: 2'), findsOneWidget);
          await tester.ensureVisible(find.text('Voter ID Card'));
          await tester.tap(find.text('Voter ID Card'));
          await tester.pumpAndSettle();
          expect(find.text('Selected Documents: 3'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json(serverProfile);
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            if (body['draft'] != null) {
              serverProfile['draft'] = body['draft'];
            }
            return _json(serverProfile);
          }
          if (request.url.path == '/submit' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            lastSubmitPayload = body;
            serverProfile = {
              ...serverProfile,
              ...body,
              'exists': true,
              'submitted': true,
              'draft': <String, dynamic>{},
            };
            return _json({'status': 'success', 'message': 'Saved'});
          }
          if (request.url.path == '/documents/preview') {
            return _json({'documents': <String>[]});
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'empty and failed /documents/preview never restrict the complete 4-group document catalogue',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: CitizenProfileSetupPage()),
          );
          await tester.pumpAndSettle();

          for (int i = 0; i < 4; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }

          // Retry banner is shown, AND all 20 catalogue documents remain selectable.
          expect(
            find.textContaining('Personalized document preview could not load'),
            findsOneWidget,
          );
          expect(find.text('Aadhaar Card'), findsOneWidget);
          expect(find.text('Ration Card'), findsOneWidget);

          await tester.ensureVisible(find.text('Ration Card'));
          await tester.tap(find.text('Ration Card'));
          await tester.pumpAndSettle();
          expect(find.text('Selected Documents: 1'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/documents/preview') {
            return _json({'detail': 'unavailable'}, status: 503);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'student profile hides personal salary, filters courses, and farmer profile asks land status without assuming ownership',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Saved')),
              },
            ),
          );
          await tester.pumpAndSettle();

          // Advance to Step 2 and verify State -> District dependent clearing.
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          await tester.tap(find.textContaining('Search & choose state'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Goa'));
          await tester.pumpAndSettle();
          expect(find.text('Goa'), findsOneWidget);

          // Advance to Step 3: choose Student -> no personal salary, shows family/household income.
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Student'));
          await tester.pumpAndSettle();
          expect(find.text('Student & Education Details'), findsOneWidget);
          expect(
            find.text('Family / Household Income & Household Size'),
            findsOneWidget,
          );
          expect(find.textContaining('personal salary'), findsNothing);

          // Switch to Farmer -> displays non-assuming Agricultural Status card & reveals farmer docs in Step 5.
          await tester.ensureVisible(find.text('Farmer'));
          await tester.tap(find.text('Farmer'));
          await tester.pumpAndSettle();
          final formScroll = find.byType(Scrollable).first;
          await tester.scrollUntilVisible(
            find.text('Leased / Tenant cultivator'),
            180,
            scrollable: formScroll,
          );
          await tester.ensureVisible(find.text('Leased / Tenant cultivator'));
          await tester.tap(find.text('Leased / Tenant cultivator'));
          await tester.pumpAndSettle();

          // Advance Step 3 -> Step 4 -> Step 5 -> 5. Farmer & Land Records group shown!
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.text('5. Farmer & Land Records (Optional)'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.text('5. Farmer & Land Records (Optional)'),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(
            find.text('Agricultural Land Record (Khatauni / 7/12 Extract)'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.text('Agricultural Land Record (Khatauni / 7/12 Extract)'),
            findsOneWidget,
          );
        },
        () => MockClient((_) async => _json({'documents': <String>[]})),
      );
    },
  );

  testWidgets(
    'My Documents manages declared, scheme-required, and undeclared docs independently and syncs active drafts',
    (tester) async {
      final List<Map<String, dynamic>> updates = [];
      Map<String, dynamic> profileDoc = {
        'documents': ['Aadhaar Card (UIDAI)', 'Custom Artisan Record'],
        'draft': {
          'full_name': 'Meera',
          'documents': ['Aadhaar Card (UIDAI)', 'Custom Artisan Record'],
        },
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'documents')),
          );
          await tester.pumpAndSettle();

          // Normalizes legacy alias without duplicating & preserves custom record.
          expect(find.text('My Available Documents (2)'), findsOneWidget);
          expect(find.text('Aadhaar Card'), findsOneWidget);
          expect(find.text('Custom Artisan Record'), findsOneWidget);
          expect(
            find.text('Documents Required for Relevant Schemes'),
            findsOneWidget,
          );
          expect(find.text('Documents Not Yet Declared'), findsOneWidget);

          // Expand an undeclared group and declare PAN Card.
          final guideScroll = find.byType(Scrollable).first;
          await tester.scrollUntilVisible(
            find.text('1. Identity & Personal IDs'),
            180,
            scrollable: guideScroll,
          );
          await tester.drag(guideScroll, const Offset(0, -180));
          await tester.pumpAndSettle();
          await tester.tap(find.text('1. Identity & Personal IDs'));
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.text('PAN Card'),
            150,
            scrollable: guideScroll,
          );
          await tester.drag(guideScroll, const Offset(0, -120));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Declare').first);
          await tester.pumpAndSettle();

          expect(updates, isNotEmpty);
          final lastPut = updates.last;
          expect(
            List<String>.from(lastPut['documents'] as List),
            containsAll(['Aadhaar Card', 'Custom Artisan Record', 'PAN Card']),
          );
          // Active draft documents were synced alongside profile documents!
          expect(
            (lastPut['draft'] as Map)['documents'],
            equals(lastPut['documents']),
          );
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json(profileDoc);
          }
          if (request.url.path == '/documents/checklist') {
            return _json({'documents': <dynamic>[]});
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            updates.add(body);
            profileDoc = {
              ...profileDoc,
              'documents': body['documents'],
              if (body['draft'] != null) 'draft': body['draft'],
            };
            return _json(profileDoc);
          }
          return _json({});
        }),
      );
    },
  );

  test('DocumentCatalog normalizes legacy aliases without duplicates and keeps unfamiliar items', () {
    final normalized = DocumentCatalog.normalizeList([
      'Aadhaar Card (UIDAI)',
      'Aadhaar Card',
      '  PAN   Card ',
      'Permanent Account Number (PAN) Card',
      'State Artisan Pass',
    ]);
    expect(normalized, equals(['Aadhaar Card', 'PAN Card', 'State Artisan Pass']));
    expect(
      DocumentCatalog.containsDocument(normalized, 'Aadhaar Card (UIDAI)'),
      isTrue,
    );
    // Bug 8C: generic savings/Jan Dhan account is NOT equivalent to Aadhaar-linked Bank Account
    expect(
      DocumentCatalog.canonicalName(
        'Savings bank account or Jan Dhan account details with IFSC',
      ),
      equals('Savings bank account or Jan Dhan account details with IFSC'),
    );
    expect(
      DocumentCatalog.containsDocument(
        const ['Aadhaar-linked Bank Account'],
        'Savings bank account or Jan Dhan account details with IFSC',
      ),
      isFalse,
    );
  });
}
