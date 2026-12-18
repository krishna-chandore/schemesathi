import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_application_1/auth/auth.dart';
import 'package:flutter_application_1/citizen_form/app_preferences.dart';
import 'package:flutter_application_1/citizen_form/app_strings.dart';
import 'package:flutter_application_1/citizen_form/form.dart';
import 'package:flutter_application_1/citizen_form/form_service.dart';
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
    ClerkAuthService.instance.setSessionForTest(
      signedIn: false,
      userId: null,
      email: null,
      name: null,
    );
    await FormService.clearSession();
    AppPreferences.instance.resetSessionState();
    await AppPreferences.instance.setLanguage('English');
  });

  tearDown(() async {
    ClerkAuthService.instance.setSessionForTest(
      signedIn: false,
      userId: null,
      email: null,
      name: null,
    );
    await FormService.clearSession();
  });

  testWidgets(
    '1. Submitted Aadhaar, draft-only PAN, then adding Voter ID through My Documents preserves draft-only PAN, custom docs, and state docs without promoting PAN',
    (tester) async {
      final putPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'state': 'Madhya Pradesh',
        'occupation': 'Farmer',
        'documents': ['Aadhaar Card', 'Samagra Family ID', 'Legacy Passbook'],
        'draft': {
          'full_name': 'Meera Patel',
          'documents': [
            'Aadhaar Card',
            'PAN Card',
            'Samagra Family ID',
            'Legacy Passbook',
          ],
        },
        'scheme_answers': <String, dynamic>{},
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'documents')),
          );
          await tester.pumpAndSettle();

          // Open Identity group under Documents Not Yet Declared & declare Voter ID Card.
          await tester.scrollUntilVisible(
            find.text('1. Identity & Personal IDs'),
            220,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('1. Identity & Personal IDs'));
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.text('Voter ID Card'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          final voterRow = find.ancestor(
            of: find.text('Voter ID Card'),
            matching: find.byType(ListTile),
          );
          await tester.tap(
            find.descendant(
              of: voterRow,
              matching: find.byType(OutlinedButton),
            ),
          );
          await tester.pumpAndSettle();

          expect(putPayloads.length, 1);
          final payload = putPayloads.single;
          expect(
            List<String>.from(payload['documents'] as List),
            equals([
              'Aadhaar Card',
              'Samagra Family ID',
              'Legacy Passbook',
              'Voter ID Card',
            ]),
          );
          // PAN Card must NEVER leak into submitted documents!
          expect(payload['documents'], isNot(contains('PAN Card')));

          final draftDocs = List<String>.from(
            (payload['draft'] as Map)['documents'] as List,
          );
          expect(
            draftDocs,
            equals([
              'Aadhaar Card',
              'PAN Card',
              'Samagra Family ID',
              'Legacy Passbook',
              'Voter ID Card',
            ]),
          );
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') return _json(serverProfile);
          if (request.url.path == '/documents/checklist') {
            return _json({'documents': <dynamic>[]});
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            putPayloads.add(body);
            serverProfile = {
              ...serverProfile,
              if (body.containsKey('documents')) 'documents': body['documents'],
              if (body.containsKey('draft')) 'draft': body['draft'],
            };
            return _json(serverProfile);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    '2. Draft-only Clear All / removals followed by My Documents & Scheme Details updates never resurrect removed draft docs',
    (tester) async {
      final putPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'documents': ['Aadhaar Card', 'PAN Card'],
        // User intentionally cleared Aadhaar & PAN in their active draft
        'draft': {'full_name': 'Suman Verma', 'documents': <String>[]},
        'scheme_answers': <String, dynamic>{},
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(
              home: Guide(section: 'check', schemeKey: 'pmsby'),
            ),
          );
          await tester.pumpAndSettle();

          // Check Voter ID Card inside Scheme Details checklist
          await tester.scrollUntilVisible(
            find.text('Voter ID Card'),
            240,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Voter ID Card'));
          await tester.pumpAndSettle();

          expect(putPayloads.length, 1);
          expect(
            List<String>.from(putPayloads.last['documents'] as List),
            equals(['Aadhaar Card', 'PAN Card', 'Voter ID Card']),
          );
          // Draft started empty -> only Voter ID Card added; Aadhaar & PAN stay removed!
          expect(
            List<String>.from(
              (putPayloads.last['draft'] as Map)['documents'] as List,
            ),
            equals(['Voter ID Card']),
          );

          // Now uncheck Aadhaar Card in Scheme Details
          await tester.drag(find.byType(ListView).first, const Offset(0, 240));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Aadhaar Card'));
          await tester.tap(find.text('Aadhaar Card'));
          await tester.pumpAndSettle();

          expect(
            List<String>.from(putPayloads.last['documents'] as List),
            equals(['PAN Card', 'Voter ID Card']),
          );
          expect(
            List<String>.from(
              (putPayloads.last['draft'] as Map)['documents'] as List,
            ),
            equals(['Voter ID Card']),
          );
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') return _json(serverProfile);
          if (request.url.path == '/schemes/pmsby') {
            return _json({
              'scheme_key': 'pmsby',
              'name': 'PM Suraksha Bima Yojana',
              'data': {'description': 'Accident insurance'},
            });
          }
          if (request.url.path == '/schemes/pmsby/rules') {
            return _json({'rule_version': 1});
          }
          if (request.url.path == '/eligibility/check') {
            return _json({
              'scheme_key': 'pmsby',
              'scheme_title': 'PM Suraksha Bima Yojana',
              'status': 'eligible',
              'is_application_open': true,
              'passed_conditions': ['Age 18-70'],
              'failed_conditions': <String>[],
              'missing_information': <dynamic>[],
              'criteria': <dynamic>[],
              'checklist': [
                {'name': 'Aadhaar Card'},
                {'name': 'Voter ID Card'},
              ],
              'citations': [
                {
                  'title': 'PMSBY',
                  'section': 'Rules',
                  'quote': 'Aadhaar or Voter ID acceptable.',
                  'authority': 'MoF',
                  'reference': 'PMSBY-1',
                  'url': 'https://financialservices.gov.in',
                  'retrieved_at': '2026-12-18',
                }
              ],
            });
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            putPayloads.add(body);
            serverProfile = {
              ...serverProfile,
              if (body.containsKey('documents')) 'documents': body['documents'],
              if (body.containsKey('draft')) 'draft': body['draft'],
            };
            return _json(serverProfile);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    '3. Sensitive consent withdrawal persists across reload even when server retains disability_percentage',
    (tester) async {
      final putPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'full_name': 'Kiran Rao',
        'pwd_status': 'Yes',
        'disability_percentage': 60.0,
        'documents': <String>[],
        'scheme_answers': <String, dynamic>{'profile:sensitive_consent': true},
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Home Screen')),
              },
            ),
          );
          await tester.pumpAndSettle();

          // Navigate to Step 4 -> toggle consent OFF and Submit
          for (int i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }
          expect(find.text('Social Category'), findsOneWidget);
          await tester.tap(find.byType(SwitchListTile));
          await tester.pumpAndSettle();
          expect(find.text('Social Category'), findsNothing);
          expect(
            find.textContaining('backend field deletion is not supported'),
            findsOneWidget,
          );

          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Save and see matches'));
          await tester.pumpAndSettle();
          expect(find.text('Home Screen'), findsOneWidget);

          // Server STILL retains disability_percentage: 60.0, plus profile:sensitive_consent: false
          expect(serverProfile['disability_percentage'], 60.0);
          expect(
            (putPayloads.last['scheme_answers'] as Map)['profile:sensitive_consent'],
            isFalse,
          );

          // Reload application -> consent MUST stay OFF!
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('reload-after-withdraw'),
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Home Screen')),
              },
            ),
          );
          await tester.pumpAndSettle();
          for (int i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }
          expect(find.text('Social Category'), findsNothing);
          expect(
            find.textContaining('backend field deletion is not supported'),
            findsOneWidget,
          );
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') return _json(serverProfile);
          if (request.url.path == '/documents/preview') {
            return _json({'documents': <String>[]});
          }
          if (request.url.path == '/submit' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            serverProfile = {
              ...serverProfile,
              ...body,
              'draft': <String, dynamic>{},
            };
            return _json({'status': 'success'});
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            putPayloads.add(body);
            // Simulate backend ignoring null / unable to delete disability_percentage
            if (body['scheme_answers'] is Map) {
              serverProfile['scheme_answers'] = {
                ...Map<String, dynamic>.from(
                  serverProfile['scheme_answers'] as Map,
                ),
                ...Map<String, dynamic>.from(body['scheme_answers'] as Map),
              };
            }
            return _json(serverProfile);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    '4. Draft changes without final submission send only `draft` (never mutating submitted occupation, documents, scheme_answers, or disability_percentage)',
    (tester) async {
      final putPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'full_name': 'Rohit Kulkarni',
        'occupation': 'Salaried Employee',
        'pwd_status': 'Yes',
        'disability_percentage': 50.0,
        'documents': ['Aadhaar Card'],
        'scheme_answers': <String, dynamic>{
          'profile:employment_sector': 'Private Sector',
          'profile:sensitive_consent': true,
        },
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: CitizenProfileSetupPage()),
          );
          await tester.pumpAndSettle();

          // Step 1 -> Step 3: switch occupation in draft to Farmer and withdraw consent in Step 4
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.text('Farmer'));
          await tester.tap(find.text('Farmer'));
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.text('Own agricultural land'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Own agricultural land'));
          await tester.pumpAndSettle();

          // Withdraw consent in draft on Step 4
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.tap(find.byType(SwitchListTile));
          await tester.pumpAndSettle();

          // Step 5: add draft-only PAN Card and tap Save draft
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('PAN Card'));
          await tester.tap(find.text('PAN Card'));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Save draft'));
          await tester.pumpAndSettle();
          expect(find.text('Draft saved'), findsOneWidget);

          // Verify actual PUT /profiles/me payload isolated ONLY inside 'draft'!
          expect(putPayloads.length, 1);
          final body = putPayloads.single;
          expect(body.keys.toList(), equals(['draft']));
          expect(body.containsKey('scheme_answers'), isFalse);
          expect(body.containsKey('disability_percentage'), isFalse);
          expect(body.containsKey('documents'), isFalse);

          // Server submitted fields & recommendation inputs stayed completely untouched!
          expect(serverProfile['occupation'], 'Salaried Employee');
          expect(serverProfile['documents'], equals(['Aadhaar Card']));
          expect(
            (serverProfile['scheme_answers'] as Map)['profile:employment_sector'],
            'Private Sector',
          );
          expect(serverProfile['disability_percentage'], 50.0);

          // Reload app without final submit -> restores Farmer draft + Owned land + Consent OFF + draft PAN!
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey('reload-draft-only'),
              home: const CitizenProfileSetupPage(),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          expect(
            find.text('Agricultural Activity & Land Status (Optional)'),
            findsOneWidget,
          );
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          expect(find.text('Social Category'), findsNothing);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') return _json(serverProfile);
          if (request.url.path == '/documents/preview') {
            return _json({'documents': <String>[]});
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            putPayloads.add(body);
            serverProfile = {
              ...serverProfile,
              if (body.containsKey('draft')) 'draft': body['draft'],
            };
            return _json(serverProfile);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    '5. Conflicting certificate status & possession handled consistently across My Documents & Scheme Details',
    (tester) async {
      final putPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'income_certificate_status': 'Application Pending',
        'domicile_status': 'in_progress',
        'documents': ['Domicile Certificate'],
        'draft': {'full_name': 'Neha', 'domicile_status': 'in_progress'},
        'scheme_answers': <String, dynamic>{'profile:sensitive_consent': true},
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: Guide(section: 'documents')),
          );
          await tester.pumpAndSettle();

          // Inline conflict card appears on My Documents for Domicile Certificate
          expect(
            find.text('Resolve Conflicting Certificate Declarations'),
            findsOneWidget,
          );
          expect(find.textContaining('Domicile Certificate'), findsWidgets);

          // Try declaring Income Certificate (while status = Application Pending) -> conflict dialog!
          await tester.scrollUntilVisible(
            find.text('3. Income & Category Proofs'),
            240,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('3. Income & Category Proofs'));
          await tester.pumpAndSettle();

          await tester.scrollUntilVisible(
            find.text('Income Certificate'),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.widgetWithText(OutlinedButton, 'Declare').first);
          await tester.pumpAndSettle();

          expect(find.text('Resolve Certificate Conflict'), findsOneWidget);
          await tester.tap(find.text('Declare & Update Status'));
          await tester.pumpAndSettle();

          expect(putPayloads.length, 1);
          expect(
            List<String>.from(putPayloads.single['documents'] as List),
            containsAll(['Domicile Certificate', 'Income Certificate']),
          );
          expect(
            putPayloads.single['income_certificate_status'],
            'Yes (Available & Valid)',
          );
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') return _json(serverProfile);
          if (request.url.path == '/documents/checklist') {
            return _json({'documents': <dynamic>[]});
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            putPayloads.add(body);
            serverProfile = {
              ...serverProfile,
              if (body.containsKey('documents')) 'documents': body['documents'],
              if (body.containsKey('income_certificate_status'))
                'income_certificate_status': body['income_certificate_status'],
              if (body.containsKey('draft')) 'draft': body['draft'],
            };
            return _json(serverProfile);
          }
          return _json({});
        }),
      );
    },
  );

  test(
    '6. Two separate guest and authenticated accounts keep isolated headers, account keys, and draft extras',
    () async {
      // Guest A vs Guest B
      final guestHeadersA = await FormService.headers();
      final guestKeyA = await FormService.currentAccountKey();
      await FormService.saveDraftExtras({'farmer_land_status': 'Owned by Guest A'});
      await FormService.clearSession();

      final guestHeadersB = await FormService.headers();
      final guestKeyB = await FormService.currentAccountKey();
      expect(guestKeyA, isNot(equals(guestKeyB)));
      expect(guestHeadersA['X-Guest-Token'], isNot(equals(guestHeadersB['X-Guest-Token'])));
      expect(await FormService.loadDraftExtras(), isNull);

      // Authenticated Account 1 vs Authenticated Account 2
      ClerkAuthService.instance.setSessionForTest(
        signedIn: true,
        userId: 'user_auth_1',
        email: 'user1@example.com',
        name: 'User One',
        token: 'jwt_account_1',
      );
      final authHeaders1 = await FormService.headers();
      final authKey1 = await FormService.currentAccountKey();
      await FormService.saveDraftExtras({'income_bracket': 'Up to ₹1,00,000'});

      ClerkAuthService.instance.setSessionForTest(
        signedIn: true,
        userId: 'user_auth_2',
        email: 'user2@example.com',
        name: 'User Two',
        token: 'jwt_account_2',
      );
      final authHeaders2 = await FormService.headers();
      final authKey2 = await FormService.currentAccountKey();
      expect(authKey1, isNot(equals(authKey2)));
      expect(authHeaders1['Authorization'], 'Bearer jwt_account_1');
      expect(authHeaders2['Authorization'], 'Bearer jwt_account_2');
      expect(authHeaders2.containsKey('X-Guest-Token'), isFalse);
      expect(await FormService.loadDraftExtras(), isNull);
    },
  );

  testWidgets(
    '7 & 8. Recommendation refresh after document changes & failed update safe recovery',
    (tester) async {
      int recommendationCalls = 0;
      bool failNextPut = true;
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'documents': <String>[],
        'scheme_answers': <String, dynamic>{},
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: SchemeSathiHomePage(userName: 'Asha')),
          );
          await tester.pumpAndSettle();
          expect(recommendationCalls, 1);

          // Open Documents -> try declaring Aadhaar Card -> simulated 500 failure keeps state intact!
          await tester.scrollUntilVisible(
            find.text('Track My\nDocuments'),
            260,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Track My\nDocuments'));
          await tester.pumpAndSettle();
          final sheetScroll = find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Scrollable),
          ).first;
          await tester.scrollUntilVisible(
            find.text('1. Identity & Personal IDs'),
            220,
            scrollable: sheetScroll,
          );
          await tester.tap(find.text('1. Identity & Personal IDs'));
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            find.text('Aadhaar Card'),
            180,
            scrollable: sheetScroll,
          );
          final aadhaarRow = find.ancestor(
            of: find.text('Aadhaar Card'),
            matching: find.byType(ListTile),
          );
          await tester.tap(
            find.descendant(
              of: aadhaarRow,
              matching: find.byType(OutlinedButton),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Changes could not be saved.'), findsOneWidget);
          expect(serverProfile['documents'], isEmpty);

          // Retry succeeds -> updates declared count & closing sheet refreshes Home recommendations!
          failNextPut = false;
          await tester.tap(
            find.descendant(
              of: aadhaarRow,
              matching: find.byType(OutlinedButton),
            ),
          );
          await tester.pumpAndSettle();
          expect(serverProfile['documents'], equals(['Aadhaar Card']));
          await tester.scrollUntilVisible(
            find.text('My Available Documents (1)'),
            -260,
            scrollable: sheetScroll,
          );
          expect(find.text('My Available Documents (1)'), findsOneWidget);

          await tester.tap(find.byIcon(Icons.close_rounded));
          await tester.pumpAndSettle();
          expect(recommendationCalls, greaterThanOrEqualTo(2));
          expect(find.text('PMSBY Refreshed Match'), findsWidgets);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') return _json(serverProfile);
          if (request.url.path == '/documents/checklist') {
            return _json({'documents': <dynamic>[]});
          }
          if (request.url.path == '/schemes/categories') {
            return _json({'categories': ['Education & Learning']});
          }
          if (request.url.path == '/schemes/latest') {
            return _json({'schemes': <dynamic>[]});
          }
          if (request.url.path == '/upcoming-milestones') {
            return _json({'milestones': <dynamic>[]});
          }
          if (request.url.path == '/notifications') {
            return _json({'notifications': <dynamic>[], 'unread_count': 0});
          }
          if (request.url.path == '/eligibility/recommendations') {
            recommendationCalls++;
            final hasAadhaar =
                (serverProfile['documents'] as List).contains('Aadhaar Card');
            return _json({
              'eligible': hasAadhaar
                  ? [
                      {
                        'scheme_key': 'pmsby',
                        'scheme_title': 'PMSBY Refreshed Match',
                        'category': 'Banking',
                        'status': 'eligible',
                      }
                    ]
                  : <dynamic>[],
              'needs_more_information': <dynamic>[],
              'application_closed': <dynamic>[],
              'ineligible': <dynamic>[],
            });
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            if (failNextPut) return _json({'detail': 'server error'}, status: 500);
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            serverProfile = {
              ...serverProfile,
              if (body.containsKey('documents')) 'documents': body['documents'],
            };
            return _json(serverProfile);
          }
          return _json({});
        }),
      );
    },
  );

  test('AppStrings translates key interactive controls across all 6 languages', () async {
    await http.runWithClient(
      () async {
        for (final lang in AppPreferences.supportedLanguages) {
          await AppPreferences.instance.setLanguage(lang);
          for (final key in [
            'search_hint',
            'check_my_eligibility',
            'explore_schemes',
            'filter_schemes',
            'apply_filters',
            'view_edit_profile',
            'profile_completion',
            'logout',
            'declare',
            'edit_in_my_docs',
            'my_profile',
            'select_state',
            'select_language',
            'confirm_logout',
            'cancel',
            'saved_subtitle',
            'eligibility_subtitle',
            'submissions_subtitle',
            'hero_tagline',
          ]) {
            expect(AppStrings.tr(key), isNotEmpty);
            if (lang != 'English') {
              expect(
                AppStrings.tr(key),
                isNot(equals(key)),
                reason: 'Missing translation for $key in $lang',
              );
            }
          }
        }
        await AppPreferences.instance.setLanguage('English');
      },
      () => MockClient((_) async => _json({})),
    );
  });

  testWidgets(
    '9. Failed Save Draft leaves previously saved local draft extras untouched (zero local/server version skew)',
    (tester) async {
      await FormService.saveDraftExtras({
        'sensitive_consent': true,
        'farmer_land_status': 'Own agricultural land',
      });
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: CitizenProfileSetupPage()),
          );
          await tester.pumpAndSettle();

          // Navigate to Step 3 and pick Salaried Employee -> Private Sector, then fail Save draft
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Salaried Employee'));
          await tester.tap(find.text('Salaried Employee'));
          await tester.pumpAndSettle();

          await tester.ensureVisible(find.text('Save draft'));
          await tester.tap(find.text('Save draft'));
          await tester.pumpAndSettle();

          expect(find.text('Draft could not be saved'), findsOneWidget);
          final stored = await FormService.loadDraftExtras();
          expect(stored?['farmer_land_status'], equals('Own agricultural land'));
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json({
              'exists': true,
              'full_name': 'Meena',
              'occupation': 'Farmer',
              'draft': {'full_name': 'Meena', 'occupation': 'Farmer'},
            });
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            return _json({'detail': 'server error'}, status: 500);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    '10. Interrupted withdrawal between POST /submit and PUT /profiles/me clears payload nulls and keeps consent withdrawn on reload',
    (tester) async {
      final putPayloads = <Map<String, dynamic>>[];
      Map<String, dynamic> serverProfile = {
        'exists': true,
        'submitted': true,
        'full_name': 'Asha Verma',
        'dob': '1998-05-10',
        'state': 'Madhya Pradesh',
        'district': 'Bhopal',
        'occupation': 'Student',
        'social_category': 'SC',
        'pwd_status': 'Yes',
        'disability_percentage': 55.0,
        'documents': <String>['Aadhaar Card'],
        'scheme_answers': <String, dynamic>{'profile:sensitive_consent': true},
      };

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: CitizenProfileSetupPage()),
          );
          await tester.pumpAndSettle();

          // Navigate Step 1 -> Step 4 and withdraw consent, then submit while PUT /profiles/me fails
          for (var i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }
          await tester.tap(find.byType(SwitchListTile));
          await tester.pumpAndSettle();

          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Save and see matches'));
          await tester.tap(find.text('Save and see matches'));
          await tester.pumpAndSettle();

          expect(putPayloads.length, 1);
          expect(putPayloads.single['disability_percentage'], isNull);
          expect(putPayloads.single['social_category'], isNull);

          // Reload form BEFORE Retry finishes -> withdrawn consent must stay false & 55.0 must stay hidden!
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pumpWidget(
            const MaterialApp(home: CitizenProfileSetupPage()),
          );
          await tester.pumpAndSettle();
          for (var i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }
          final consentSwitch = tester.widget<SwitchListTile>(
            find.byType(SwitchListTile),
          );
          expect(consentSwitch.value, isFalse);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') return _json(serverProfile);
          if (request.url.path == '/documents/preview') {
            return _json({'documents': <String>[]});
          }
          if (request.url.path == '/submit' && request.method == 'POST') {
            serverProfile = {...serverProfile, 'draft': <String, dynamic>{}};
            return _json({'status': 'success'});
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            putPayloads.add(jsonDecode(request.body) as Map<String, dynamic>);
            return _json({'detail': 'interrupted'}, status: 500);
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'Test 11: Direct /documents route renders single AppBar and new profile keys localize across all 6 languages',
    (tester) async {
      await AppPreferences.instance.setLanguage('English');
      addTearDown(() async {
        await AppPreferences.instance.setLanguage('English');
      });

      final keys = <String>[
        'missing_for_full_matches',
        'declared_word',
        'self_reported_readiness',
        'track_self_reported',
        'check_badge',
        'upcoming_docs_milestones',
      ];
      for (final lang in AppPreferences.supportedLanguages) {
        await AppPreferences.instance.setLanguage(lang);
        for (final key in keys) {
          final translated = AppStrings.tr(key);
          expect(translated, isNot(equals(key)), reason: '$key missing for $lang');
          expect(translated.trim(), isNotEmpty);
        }
      }
      await AppPreferences.instance.setLanguage('English');

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Builder(
                builder: (ctx) {
                  final app = const SchemeSathiApp().build(ctx) as MaterialApp;
                  return app.routes!['/documents']!(ctx);
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(AppBar), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json({'state': 'Madhya Pradesh', 'documents': <String>[]});
          }
          if (request.url.path == '/documents/checklist') {
            return _json({'documents': <dynamic>[], 'available': <String>[]});
          }
          return _json({});
        }),
      );
    },
  );
}
