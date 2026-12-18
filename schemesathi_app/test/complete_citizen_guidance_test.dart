import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_application_1/citizen_form/app_preferences.dart';
import 'package:flutter_application_1/citizen_form/app_strings.dart';
import 'package:flutter_application_1/citizen_form/document_catalogue.dart';
import 'package:flutter_application_1/citizen_form/form.dart';
import 'package:flutter_application_1/citizen_form/form_service.dart';
import 'package:flutter_application_1/citizen_form/state_document_registry.dart';
import 'package:flutter_application_1/home/home_page.dart';
import 'package:flutter_application_1/main.dart';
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
    AppPreferences.instance.resetSessionState();
    await AppPreferences.instance.setLanguage('English');
  });

  test('StateDocumentRegistry covers all 28 States and 8 Union Territories without false equivalents', () {
    expect(AppPreferences.supportedStates.length, 36);
    for (final state in AppPreferences.supportedStates) {
      expect(
        StateDocumentRegistry.configForState(state),
        isNotNull,
        reason: 'Missing registry entry for $state',
      );
    }
    // Samagra Family ID must NOT be in default national core groups
    final defaultCoreNames = [
      for (final g in DocumentCatalog.coreGroups)
        for (final item in g.items) item.name,
    ];
    expect(defaultCoreNames, isNot(contains('Samagra Family ID')));

    // Confirmed official mappings
    expect(
      StateDocumentRegistry.documentsForState('Madhya Pradesh').map((d) => d.displayName),
      containsAll(['Samagra Family ID', 'Samagra Member ID']),
    );
    expect(
      StateDocumentRegistry.documentsForState('Rajasthan').map((d) => d.displayName),
      contains('Jan Aadhaar'),
    );
    expect(
      StateDocumentRegistry.documentsForState('Haryana').map((d) => d.displayName),
      contains('Parivar Pehchan Patra (PPP)'),
    );
    expect(
      StateDocumentRegistry.documentsForState('Uttar Pradesh').map((d) => d.displayName),
      contains('UP Family ID / Ek Parivar Ek Pahchan'),
    );
    expect(
      StateDocumentRegistry.documentsForState('Karnataka').map((d) => d.displayName),
      contains('Kutumba ID'),
    );
    expect(
      StateDocumentRegistry.documentsForState('Himachal Pradesh').map((d) => d.displayName),
      contains('HimParivar ID'),
    );
    expect(
      StateDocumentRegistry.documentsForState('Maharashtra').map((d) => d.displayName),
      contains('Mahasarathi Family ID'),
    );
    // Common-only states have empty state-specific family list
    expect(StateDocumentRegistry.documentsForState('Kerala'), isEmpty);
    expect(StateDocumentRegistry.documentsForState('Delhi (NCT)'), isEmpty);
  });

  testWidgets(
    'Scenarios 1-6 & 11-12: state-specific docs for MP/RJ/HR/KA/MH vs common-only state, plus state & occupation switching preserve docs and clear dependents',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: CitizenProfileSetupPage()),
          );
          await tester.pumpAndSettle();

          // Step 1 -> Step 2
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          Future<void> pickState(String name) async {
            await tester.tap(find.byIcon(Icons.map_outlined).first);
            await tester.pumpAndSettle();
            await tester.enterText(find.byType(TextField).last, name);
            await tester.pumpAndSettle();
            await tester.tap(find.widgetWithText(ListTile, name).first);
            await tester.pumpAndSettle();
          }

          Future<void> goToStepFrom(int current, int target) async {
            while (current < target) {
              await tester.tap(find.text('Proceed to Next Step'));
              await tester.pumpAndSettle();
              current++;
            }
            while (current > target) {
              await tester.tap(find.text('Back'));
              await tester.pumpAndSettle();
              current--;
            }
          }

          // Scenario 1: Madhya Pradesh -> Samagra Family ID & Member ID appear; select Samagra Family ID
          await pickState('Madhya Pradesh');
          await goToStepFrom(2, 3);
          await tester.tap(find.text('Student'));
          await tester.pumpAndSettle();
          // Change occupation to Farmer -> verifies stale Student controls cleared & Farmer card shown
          await tester.ensureVisible(find.text('Farmer'));
          await tester.tap(find.text('Farmer'));
          await tester.pumpAndSettle();
          expect(find.text('Student & Education Details'), findsNothing);
          await goToStepFrom(3, 5);
          await tester.scrollUntilVisible(
            find.text('Samagra Family ID'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Samagra Family ID'), findsOneWidget);
          expect(find.text('Samagra Member ID'), findsOneWidget);
          await tester.tap(find.text('Samagra Family ID'));
          await tester.pumpAndSettle();

          // Scenario 2: Rajasthan -> Jan Aadhaar
          await goToStepFrom(5, 2);
          await pickState('Rajasthan');
          await goToStepFrom(2, 5);
          expect(find.text('Jan Aadhaar'), findsOneWidget);
          // Previously declared MP Samagra Family ID is preserved without silent deletion!
          await tester.scrollUntilVisible(
            find.text('Samagra Family ID').first,
            180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Samagra Family ID'), findsWidgets);

          // Scenario 3: Haryana -> Parivar Pehchan Patra (PPP)
          await goToStepFrom(5, 2);
          await pickState('Haryana');
          await goToStepFrom(2, 5);
          await tester.scrollUntilVisible(
            find.text('Parivar Pehchan Patra (PPP)'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Parivar Pehchan Patra (PPP)'), findsOneWidget);

          // Scenario 4: Karnataka -> Kutumba ID
          await goToStepFrom(5, 2);
          await pickState('Karnataka');
          await goToStepFrom(2, 5);
          await tester.scrollUntilVisible(
            find.text('Kutumba ID'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Kutumba ID'), findsOneWidget);

          // Scenario 5: Maharashtra -> Mahasarathi Family ID
          await goToStepFrom(5, 2);
          await pickState('Maharashtra');
          await goToStepFrom(2, 5);
          await tester.scrollUntilVisible(
            find.text('Mahasarathi Family ID'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Mahasarathi Family ID'), findsOneWidget);

          // Scenario 6: Kerala (no separate family ID) -> common documents note & no invented Family ID group
          await goToStepFrom(5, 2);
          await pickState('Kerala');
          await goToStepFrom(2, 5);
          expect(find.textContaining('Kerala: Uses common national'), findsOneWidget);
          expect(find.text('Jan Aadhaar'), findsNothing);
          expect(find.text('Kutumba ID'), findsNothing);
        },
        () => MockClient((_) async => _json({'documents': <String>[]})),
      );
    },
  );

  testWidgets(
    'Scenarios 7-10 & Bugs 8B/8D/8E/8F/8G: zero docs, Clear All draft persistence, conflict resolution, income brackets, consent withdrawal, and partial submit retry without duplicate POST /submit',
    (tester) async {
      int submitCalls = 0;
      int extraPutCalls = 0;
      bool failExtraPut = true;
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'full_name': 'Arjun Rao',
        'documents': <String>['Aadhaar Card', 'PAN Card'],
        'disability_percentage': 45.0,
        'scheme_answers': <String, dynamic>{},
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Saved Home')),
              },
            ),
          );
          await tester.pumpAndSettle();

          // Step 1 -> Step 3: test Income mutual consistency (Bug 8E)
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          final scroll3 = find.byType(Scrollable).first;
          await tester.scrollUntilVisible(
            find.text('Up to ₹1,00,000'),
            200,
            scrollable: scroll3,
          );
          await tester.tap(find.text('Up to ₹1,00,000'));
          await tester.pumpAndSettle();
          // Entering exact income clears bracket to avoid mixed values
          final exactIncomeField = find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.hintText ==
                    'e.g., 180000 (leave blank if using bracket or unsure)',
          );
          await tester.scrollUntilVisible(exactIncomeField, 150, scrollable: scroll3);
          await tester.enterText(exactIncomeField, '180000');
          await tester.pumpAndSettle();
          // Selecting Prefer Not to Say clears exact income
          await tester.scrollUntilVisible(find.text('Prefer Not to Say'), 150, scrollable: scroll3);
          await tester.tap(find.text('Prefer Not to Say'));
          await tester.pumpAndSettle();
          expect(find.text('180000'), findsNothing);

          // Step 4: verify sensitive consent defaults ON due to prior server disability_percentage, set Income Cert = Application Pending
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Application Pending').last,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Application Pending').last);
          await tester.pumpAndSettle();

          // Step 5: expand 3. Income & Category Proofs & verify Conflict Resolution when Income Certificate is checked while Application Pending (Bug 8D)
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('3. Income & Category Proofs'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('3. Income & Category Proofs'));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Income Certificate'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Income Certificate'));
          await tester.pumpAndSettle();
          expect(
            find.text('Resolve Conflicting Certificate Declarations'),
            findsOneWidget,
          );

          // Resolve conflict by keeping "Application Pending" & unchecking Income Certificate
          await tester.scrollUntilVisible(
            find.textContaining('Keep "Application Pending" & uncheck'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(
            find.textContaining('Keep "Application Pending" & uncheck'),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Resolve Conflicting Certificate Declarations'),
            findsNothing,
          );

          // Bug 8B: Clear All -> Save draft -> Reload preserves empty documents list!
          await tester.scrollUntilVisible(
            find.text('Clear All'),
            -200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Clear All'));
          await tester.pumpAndSettle();
          expect(find.text('Selected Documents: 0'), findsOneWidget);

          await tester.tap(find.text('Save draft'));
          await tester.pumpAndSettle();
          expect(find.text('Draft saved'), findsOneWidget);
          expect((serverProfile['draft'] as Map)['documents'], isEmpty);

          // Reload widget and verify Clear All (0 documents) stayed empty!
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('reloaded-clear-all'),
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Saved Home')),
              },
            ),
          );
          await tester.pumpAndSettle();
          // Navigate to Step 4 -> toggle consent OFF (Bug 8G)
          for (int i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.byType(SwitchListTile));
          await tester.pumpAndSettle();
          expect(
            find.textContaining('previously saved disability percentage'),
            findsOneWidget,
          );

          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          expect(find.text('Selected Documents: 0'), findsOneWidget);

          // Bug 8F: Submit where POST /submit succeeds and secondary PUT /profiles/me fails!
          await tester.tap(find.text('Save and see matches'));
          await tester.pumpAndSettle();
          expect(submitCalls, 1);
          expect(extraPutCalls, 1);
          // Must remain on form with retry banner (never claim full success!)
          expect(find.text('Saved Home'), findsNothing);
          expect(find.textContaining('additional preferences failed to sync'), findsOneWidget);

          // Retry: secondary PUT succeeds without duplicating POST /submit!
          failExtraPut = false;
          await tester.scrollUntilVisible(
            find.text('Retry'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Retry').last);
          await tester.pumpAndSettle();
          expect(submitCalls, 1);
          expect(extraPutCalls, 2);
          expect(find.text('Saved Home'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json(serverProfile);
          }
          if (request.url.path == '/documents/preview') {
            return _json({'documents': <String>[]});
          }
          if (request.url.path == '/submit' && request.method == 'POST') {
            submitCalls++;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            serverProfile = {
              ...serverProfile,
              ...body,
              'draft': <String, dynamic>{},
            };
            return _json({'status': 'success', 'message': 'Saved'});
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            if (body['scheme_answers'] is Map) {
              serverProfile['scheme_answers'] = {
                ...Map<String, dynamic>.from(serverProfile['scheme_answers'] as Map),
                ...Map<String, dynamic>.from(body['scheme_answers'] as Map),
              };
            }
            if (body.containsKey('draft')) {
              serverProfile['draft'] = body['draft'];
              return _json(serverProfile);
            }
            extraPutCalls++;
            if (failExtraPut) {
              return _json({'detail': 'db write failed'}, status: 500);
            }
            return _json(serverProfile);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'Mandatory Document Reuse + Scenario 17 & Bug 8H: declare once -> reused across two schemes -> remove PAN in My Documents -> reflected across schemes even when /documents/checklist fails',
    (tester) async {
      final serverProfile = <String, dynamic>{
        'exists': true,
        'state': 'Madhya Pradesh',
        'documents': <String>['Aadhaar Card', 'PAN Card', 'Income Certificate'],
        'saved_schemes': <String>[],
        'recorded_status': <String, dynamic>{},
        'scheme_answers': <String, dynamic>{},
        'draft': <String, dynamic>{},
      };

      await http.runWithClient(
        () async {
          // 1. Open Scheme A: reuses Aadhaar Card + PAN Card immediately without re-asking
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'check', key: ValueKey('scheme-a'), schemeKey: 'scheme-a')),
          );
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Aadhaar Card'),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.textContaining('You have already declared this document'),
            findsWidgets,
          );
          await tester.scrollUntilVisible(
            find.text('PAN Card'),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.textContaining('You have already declared this document'),
            findsWidgets,
          );

          // 2. Open Scheme B: reuses PAN Card + Income Certificate immediately
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'check', key: ValueKey('scheme-b'), schemeKey: 'scheme-b')),
          );
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Income Certificate'),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.textContaining('You have already declared this document'),
            findsWidgets,
          );

          // 3. Bug 8H: Open My Documents while GET /documents/checklist fails (500):
          // Available declared documents STILL display & allow removal!
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'documents')),
          );
          await tester.pumpAndSettle();
          expect(find.text('My Available Documents (3)'), findsOneWidget);

          // Remove PAN Card (2nd item) before scrolling down to inspect failed checklist retry
          final removeButtons = find.byIcon(Icons.remove_circle_outline_rounded);
          expect(removeButtons, findsNWidgets(3));
          await tester.ensureVisible(removeButtons.at(1));
          await tester.tap(removeButtons.at(1));
          await tester.pumpAndSettle();
          expect(serverProfile['documents'], equals(['Aadhaar Card', 'Income Certificate']));
          await tester.scrollUntilVisible(
            find.text('My Available Documents (2)'),
            -150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('My Available Documents (2)'), findsOneWidget);

          await tester.scrollUntilVisible(
            find.textContaining('Could not load scheme-specific requirements'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.textContaining('Could not load scheme-specific requirements'), findsOneWidget);

          // 4. Reload Scheme A checklist: Aadhaar stays reused, PAN now prompts as missing requirement!
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'check', key: ValueKey('scheme-a-reload'), schemeKey: 'scheme-a')),
          );
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('PAN Card'),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          expect(
            find.textContaining('You have already declared this document'),
            findsOneWidget,
          );
          expect(
            find.textContaining('This document may be required when applying'),
            findsOneWidget,
          );
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json(serverProfile);
          }
          if (request.url.path == '/documents/checklist') {
            return _json({'detail': 'checklist temporarily down'}, status: 500);
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            if (body['documents'] != null) {
              serverProfile['documents'] = List<String>.from(body['documents'] as List);
            }
            return _json(serverProfile);
          }
          if (request.url.path == '/schemes/scheme-a') {
            return _json({'scheme_key': 'scheme-a', 'name': 'Scheme A'});
          }
          if (request.url.path == '/schemes/scheme-b') {
            return _json({'scheme_key': 'scheme-b', 'name': 'Scheme B'});
          }
          if (request.url.path == '/schemes/scheme-a/rules' ||
              request.url.path == '/schemes/scheme-b/rules') {
            return _json({'rule_version': 1});
          }
          if (request.url.path == '/eligibility/check') {
            final req = jsonDecode(request.body) as Map<String, dynamic>;
            final key = req['scheme_key'];
            final checklist = key == 'scheme-a'
                ? [
                    {'name': 'Aadhaar Card', 'required_at_application': true},
                    {'name': 'PAN Card', 'required_at_application': false},
                  ]
                : [
                    {'name': 'PAN Card', 'required_at_application': true},
                    {'name': 'Income Certificate', 'required_at_application': true},
                  ];
            return _json({
              'scheme_key': key,
              'scheme_title': key == 'scheme-a' ? 'Scheme A' : 'Scheme B',
              'status': 'eligible',
              'rule_version': 1,
              'is_application_open': true,
              'passed_conditions': ['Resident eligible'],
              'failed_conditions': <String>[],
              'missing_information': <dynamic>[],
              'criteria': <dynamic>[],
              'checklist': checklist,
              'citations': [
                {
                  'title': 'Official Gazette',
                  'section': 'Sec 1',
                  'quote': 'Verified guidance',
                  'authority': 'Ministry',
                  'reference': 'Ref 1',
                  'url': 'https://myscheme.gov.in',
                  'retrieved_at': '2026-12-18',
                }
              ],
            });
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'Scenarios 15-16 & Bug 8I: guest session isolation and LoginPage Retry guard on /profile error',
    (tester) async {
      bool failProfile = true;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: const LoginPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Returning Home')),
                '/form': (_) => const Scaffold(body: Text('New Form')),
              },
            ),
          );
          await tester.pumpAndSettle();

          // Tap guest continue while /profile fails with 500 -> shows Retry, never misclassifies to New Form
          await tester.tap(find.text('Continue with Private Guest Session'));
          await tester.pumpAndSettle();
          expect(find.text('New Form'), findsNothing);
          expect(find.text('Retry Profile Check'), findsOneWidget);

          // Now /profile confirms exists == true -> goes directly to Returning Home
          failProfile = false;
          await tester.ensureVisible(find.text('Retry Profile Check'));
          await tester.tap(find.text('Retry Profile Check'));
          await tester.pumpAndSettle();
          expect(find.text('Returning Home'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            if (failProfile) return _json({'detail': 'timeout'}, status: 503);
            return _json({'exists': true});
          }
          return _json({});
        }),
      );

      // Session isolation: capture Guest A header, clearSession, verify Guest B receives a distinct X-Guest-Token
      final headersA = await FormService.headers();
      await FormService.clearSession();
      final headersB = await FormService.headers();
      expect(headersA['X-Guest-Token'], isNotEmpty);
      expect(headersB['X-Guest-Token'], isNotEmpty);
      expect(headersA['X-Guest-Token'], isNot(equals(headersB['X-Guest-Token'])));
    },
  );

  testWidgets(
    'Scenarios 21-25: official listing vs closed/evidence-unavailable/local LLM unavailable, milestones, and all 6 UI languages',
    (tester) async {
      await http.runWithClient(
        () async {
          // 1. Official Listing + Closed + Evidence Unavailable + Ask LLM Unavailable
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'check', schemeKey: 'closed-scheme')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Application Closed'), findsOneWidget);
          expect(find.text('Applications are not currently open.'), findsOneWidget);

          // Ask question when LLM / evidence is unavailable
          await tester.scrollUntilVisible(
            find.byIcon(Icons.send_rounded),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.enterText(find.byType(TextField).last, 'What is age limit?');
          await tester.tap(find.byIcon(Icons.send_rounded));
          await tester.pumpAndSettle();
          expect(find.text('Evidence unavailable'), findsOneWidget);

          // 2. Reminders & Milestones displays DOB/age milestone & in-app notice
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'reminders')),
          );
          await tester.pumpAndSettle();
          expect(find.textContaining('In-app reminders only'), findsOneWidget);
          expect(find.text('Atal Pension Age 18 Window'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json({'exists': true, 'reminders_enabled': true});
          }
          if (request.url.path == '/schemes/closed-scheme') {
            return _json({'scheme_key': 'closed-scheme', 'name': 'Closed Scheme'});
          }
          if (request.url.path == '/schemes/closed-scheme/rules') {
            return _json({
              'rule_version': 2,
              'application_start_date': '2026-01-01',
              'application_end_date': '2026-02-01',
            });
          }
          if (request.url.path == '/schemes/closed-scheme/ask') {
            return _json({'mode': 'unavailable', 'answer': null, 'citation': null});
          }
          if (request.url.path == '/eligibility/check') {
            return _json({
              'scheme_key': 'closed-scheme',
              'scheme_title': 'Closed Scheme',
              'status': 'eligible',
              'is_application_open': false,
              'passed_conditions': <String>[],
              'failed_conditions': <String>[],
              'missing_information': <dynamic>[],
              'criteria': <dynamic>[],
              'checklist': <dynamic>[],
              'citations': [
                {
                  'title': 'Notice',
                  'section': 'Sec 2',
                  'quote': 'Applications closed.',
                  'authority': 'Ministry',
                  'reference': 'Ref 2',
                  'url': 'https://india.gov.in',
                  'retrieved_at': '2026-12-18',
                }
              ],
            });
          }
          if (request.url.path == '/upcoming-milestones') {
            return _json({
              'milestones': [
                {
                  'title': 'Atal Pension Age 18 Window',
                  'subtitle': 'Eligible at age 18 based on your DOB',
                  'priority': 'upcoming',
                }
              ],
            });
          }
          return _json({});
        }),
      );

      // 3. Multilingual check across all 6 languages & Home rendering without overflow
      for (final lang in AppPreferences.supportedLanguages) {
        await AppPreferences.instance.setLanguage(lang);
        expect(AppStrings.tr('home'), isNotEmpty);
        expect(AppStrings.tr('documents'), isNotEmpty);
        expect(AppStrings.tr('recommended_for_you'), isNotEmpty);
      }

      await AppPreferences.instance.setLanguage('हिन्दी');
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: SchemeSathiHomePage(userName: 'Kavita')),
          );
          await tester.pumpAndSettle();
          expect(find.text('आपके लिए अनुशंसित'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/schemes/categories') {
            return _json({'categories': ['Education & Learning']});
          }
          if (request.url.path == '/eligibility/recommendations') {
            return _json({
              'eligible': <dynamic>[],
              'needs_more_information': <dynamic>[],
              'application_closed': <dynamic>[],
              'ineligible': <dynamic>[],
            });
          }
          if (request.url.path == '/upcoming-milestones') {
            return _json({'milestones': <dynamic>[]});
          }
          if (request.url.path == '/schemes/latest') {
            return _json({'schemes': <dynamic>[]});
          }
          if (request.url.path == '/notifications') {
            return _json({'notifications': <dynamic>[], 'unread_count': 0});
          }
          return _json({'exists': true, 'documents': <String>[]});
        }),
      );
    },
  );
}
