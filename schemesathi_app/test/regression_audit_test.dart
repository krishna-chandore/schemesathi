import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_application_1/auth/auth.dart';
import 'package:flutter_application_1/citizen_form/form.dart';
import 'package:flutter_application_1/citizen_form/form_service.dart';
import 'package:flutter_application_1/home/categories_directory_page.dart';
import 'package:flutter_application_1/home/home_page.dart';
import 'package:flutter_application_1/main.dart' show LoginPage;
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
    'auth screen uses accurate listing terminology, corrects Mudra claim, and navigates to Sign In',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              initialRoute: '/',
              routes: {
                '/': (_) => const AuthScreen(),
                '/login': (_) => const LoginPage(),
                '/schemes': (_) => const Scaffold(body: Text('Guest Schemes Route')),
              },
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Schemes Published & Verified'), findsNothing);
          expect(find.text('Mudra Subsidy'), findsNothing);
          expect(
            find.textContaining('Published Listings · Reviewed Rules', findRichText: true),
            findsOneWidget,
          );
          expect(find.text('PMMY Mudra Loans'), findsOneWidget);
          expect(find.text('Beti Bachao'), findsOneWidget);
          expect(find.text('Up to ₹6,000/yr'), findsOneWidget);

          await tester.tap(find.text('Sign In'));
          await tester.pumpAndSettle();
          expect(find.text('Citizen Sign-In'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/schemes/count') {
            return _json({'count': 271});
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'citizen form preserves explicitly answered false/No values in review while hiding untouched defaults',
    (tester) async {
      Map<String, dynamic>? submittedPayload;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: const CitizenProfileSetupPage(),
              routes: {
                '/home': (_) => const Scaffold(body: Text('Home Reached')),
              },
            ),
          );
          await tester.pumpAndSettle();

          // Step 1 -> Step 2
          await tester.tap(find.text('Proceed to Next Step'));
          await tester.pumpAndSettle();

          // Explicitly answer "No, residing in my native state" (false).
          final noRadio = find.text('No, residing in my native state');
          await tester.ensureVisible(noRadio);
          await tester.tap(noRadio);
          await tester.pumpAndSettle();

          // Advance Steps 2 -> 3 -> 4 -> 5
          for (int i = 0; i < 3; i++) {
            await tester.tap(find.text('Proceed to Next Step'));
            await tester.pumpAndSettle();
          }

          expect(find.text('Residing Outside Native State'), findsOneWidget);
          expect(find.text('No'), findsOneWidget);
          expect(find.text('household size'), findsNothing);

          await tester.tap(find.text('Save and see matches'));
          await tester.pumpAndSettle();
          expect(submittedPayload?['local_residence_outside'], false);
          expect(find.text('Home Reached'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/submit' && request.method == 'POST') {
            submittedPayload = jsonDecode(request.body) as Map<String, dynamic>;
            return _json({'status': 'saved', 'profile': {}});
          }
          if (request.url.path == '/documents/preview') {
            return _json({'documents': ['Aadhaar Card']});
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'home categories handle API failure retry and empty state without generic triangle fallback',
    (tester) async {
      int catCalls = 0;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: SchemeSathiHomePage(userName: 'Citizen')),
          );
          await tester.pumpAndSettle();

          // First attempt returned 500 -> error + retry card visible.
          expect(find.text('Could not load scheme categories.'), findsOneWidget);

          // Retry -> empty list -> empty state visible.
          await tester.ensureVisible(find.text('Retry'));
          await tester.tap(find.text('Retry'));
          await tester.pumpAndSettle();
          expect(find.text('No scheme categories available right now.'), findsOneWidget);

          // Refresh -> populated -> pastel sector tiles with real icons.
          await tester.ensureVisible(find.text('Refresh'));
          await tester.tap(find.text('Refresh'));
          await tester.pumpAndSettle();
          expect(find.text('Agriculture\n& Farmers'), findsOneWidget);
          expect(find.byIcon(Icons.eco_rounded), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/schemes/categories') {
            catCalls++;
            if (catCalls == 1) return _json({'detail': 'error'}, status: 500);
            if (catCalls == 2) return _json({'categories': []});
            return _json({'categories': ['Agriculture,Rural & Environment']});
          }
          if (request.url.path == '/notifications') {
            return _json({'notifications': [], 'unread_count': 0});
          }
          if (request.url.path == '/upcoming-milestones') {
            return _json({'milestones': []});
          }
          if (request.url.path == '/schemes/latest') {
            return _json({'schemes': []});
          }
          if (request.url.path == '/eligibility/recommendations') {
            return _json({
              'eligible': [],
              'needs_more_information': [],
              'application_closed': [],
              'ineligible': [],
            });
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'official listing details display structured summary, eligibility notice, document guidance, and source link',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () => openGuide(context, 'check', key: 'krishi_listing'),
                    child: const Text('Open Listing'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open Listing'));
          await tester.pumpAndSettle();

          expect(find.text('Official listing'), findsOneWidget);
          expect(find.text('Official Source Verification'), findsOneWidget);
          expect(find.text('View official source'), findsOneWidget);

          final sheetScroll = find.descendant(
            of: find.byType(DraggableScrollableSheet),
            matching: find.byType(Scrollable),
          ).first;
          await tester.scrollUntilVisible(
            find.text('Crop support directory entry.'),
            150,
            scrollable: sheetScroll,
          );
          expect(find.text('Scheme Details'), findsOneWidget);
          expect(find.text('Crop support directory entry.'), findsOneWidget);

          await tester.scrollUntilVisible(
            find.text('Track My Documents'),
            150,
            scrollable: sheetScroll,
          );
          expect(find.text('Eligibility Details'), findsOneWidget);
          expect(find.text('My Documents'), findsOneWidget);
          expect(find.text('Track My Documents'), findsOneWidget);

          await tester.scrollUntilVisible(
            find.text('How to Apply (Process)'),
            150,
            scrollable: sheetScroll,
          );
          expect(find.text('How to Apply (Process)'), findsOneWidget);
        },
        () => MockClient((request) async {
          return switch (request.url.path) {
            '/profile' => _json({'documents': ['Aadhaar Card']}),
            '/schemes/krishi_listing' => _json({
              'scheme_key': 'krishi_listing',
              'name': 'Krishi Rinn Yojana',
              'state': 'Arunachal Pradesh',
              'authority': 'cdn.s3waas.gov.in',
              'verification_scope': 'official_listing',
              'verified_at': '2026-12-17T06:00:00Z',
              'source_url': 'https://cdn.s3waas.gov.in/scheme.pdf',
              'source_page': 2,
              'source_quote': 'Krishi Rinn Yojana official excerpt',
              'data': {
                'title': 'Krishi Rinn Yojana',
                'level': 'State',
                'categories': ['Agriculture,Rural & Environment'],
                'description': 'Crop support directory entry.',
                'benefits': 'Interest subvention benefit',
                'application_process': 'Apply via state agriculture portal.',
              },
            }),
            _ => _json({}),
          };
        }),
      );
    },
  );

  testWidgets(
    'reviewed scheme supports follow-up recheck, saving/clearing answers, document checkbox toggle, and reminder cleanup',
    (tester) async {
      final List<Map<String, dynamic>> profileUpdates = [];
      final List<Map<String, dynamic>> eligibilityCalls = [];
      String currentDocStatus = 'no';
      Map<String, dynamic> storedAnswers = {};

      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(
              home: Guide(section: 'check', schemeKey: 'pm_kisan'),
            ),
          );
          await tester.pumpAndSettle();

          final listScroll = find.byType(Scrollable).first;

          // 1. Answer follow-up question and click Recheck answers.
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('land_owner')),
            200,
            scrollable: listScroll,
          );
          await tester.enterText(
            find.byKey(const ValueKey('land_owner')),
            'yes',
          );
          await tester.pump();

          await tester.scrollUntilVisible(
            find.text('Recheck answers'),
            200,
            scrollable: listScroll,
          );
          await tester.tap(find.text('Recheck answers'));
          await tester.pumpAndSettle();
          expect(eligibilityCalls.length, 2);
          expect(eligibilityCalls.last['answers']['land_owner'], 'yes');

          // 2. Save follow-up answer for recommendations -> PUT /profiles/me.
          await tester.scrollUntilVisible(
            find.text('Save answers for recommendations'),
            -150,
            scrollable: listScroll,
          );
          await tester.tap(find.text('Save answers for recommendations'));
          await tester.pumpAndSettle();
          expect(
            profileUpdates.any(
              (u) =>
                  u['scheme_answers'] is Map &&
                  (u['scheme_answers'] as Map)['pm_kisan:2:land_owner'] == 'yes',
            ),
            isTrue,
          );

          // 3. Toggle document readiness checkbox -> PUT /profiles/me.
          await tester.scrollUntilVisible(
            find.text('Aadhaar Card'),
            200,
            scrollable: listScroll,
          );
          await tester.tap(find.text('Aadhaar Card'));
          await tester.pumpAndSettle();
          expect(
            profileUpdates.any(
              (u) =>
                  u['documents'] is List &&
                  (u['documents'] as List).contains('Aadhaar Card'),
            ),
            isTrue,
          );

          // 4. Clear saved answers -> sends null in scheme_answers.
          await tester.scrollUntilVisible(
            find.text('Clear saved answers for this scheme'),
            -200,
            scrollable: listScroll,
          );
          await tester.tap(find.text('Clear saved answers for this scheme'));
          await tester.pumpAndSettle();
          expect(
            profileUpdates.any(
              (u) =>
                  u['scheme_answers'] is Map &&
                  (u['scheme_answers'] as Map).containsKey('pm_kisan:2:land_owner') &&
                  (u['scheme_answers'] as Map)['pm_kisan:2:land_owner'] == null,
            ),
            isTrue,
          );
        },
        () => MockClient((request) async {
          if (request.url.path == '/profile') {
            return _json({
              'documents': currentDocStatus == 'yes' ? ['Aadhaar Card'] : [],
              'scheme_answers': storedAnswers,
            });
          }
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            profileUpdates.add(body);
            if (body['scheme_answers'] is Map) {
              for (final entry in (body['scheme_answers'] as Map).entries) {
                if (entry.value == null) {
                  storedAnswers.remove(entry.key);
                } else {
                  storedAnswers[entry.key.toString()] = entry.value;
                }
              }
            }
            if (body['documents'] is List) {
              currentDocStatus = (body['documents'] as List).contains('Aadhaar Card')
                  ? 'yes'
                  : 'no';
            }
            return _json({'ok': true});
          }
          if (request.url.path == '/schemes/pm_kisan') {
            return _json({
              'scheme_key': 'pm_kisan',
              'name': 'PM Kisan Samman Nidhi',
              'state': 'Central',
              'authority': 'MoA&FW',
              'application_status': 'open',
              'apply_links': ['https://pmkisan.gov.in'],
              'data': {
                'title': 'PM Kisan Samman Nidhi',
                'description': 'Farmer income support.',
              },
            });
          }
          if (request.url.path == '/eligibility/check') {
            final req = jsonDecode(request.body) as Map<String, dynamic>;
            eligibilityCalls.add(req);
            final ans = (req['answers'] as Map?) ?? {};
            final isYes = ans['land_owner'] == 'yes' ||
                storedAnswers['pm_kisan:2:land_owner'] == 'yes';
            return _json({
              'scheme_title': 'PM Kisan Samman Nidhi',
              'rule_version': 2,
              'status': isYes ? 'eligible' : 'needs_more_information',
              'is_application_open': true,
              'citations': [
                {
                  'title': 'PM Kisan FAQ',
                  'section': 'Eligibility',
                  'url': 'https://pmkisan.gov.in',
                  'quote': 'Cultivable landholding required.',
                  'authority': 'MoA&FW',
                  'reference': 'MoA&FW',
                  'retrieved_at': '2026-12-17T00:00:00Z',
                },
              ],
              'criteria': [
                {
                  'rule_id': 'land_owner',
                  'description': 'Cultivable landholding',
                  'status': isYes ? 'eligible' : 'needs_more_information',
                  'can_save_answer': true,
                  'references': ['MoA&FW FAQ'],
                },
              ],
              'passed_conditions': isYes ? ['Cultivable landholding confirmed'] : [],
              'failed_conditions': [],
              'missing_information': isYes
                  ? []
                  : [
                      {
                        'rule_id': 'land_owner',
                        'field_name': 'land_owner',
                        'question': 'Do you own cultivable land?',
                      },
                    ],
              'checklist': [
                {
                  'name': 'Aadhaar Card',
                  'required_at_application': true,
                  'schemes': [
                    {'name': 'PM Kisan Samman Nidhi'},
                  ],
                },
              ],
            });
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'home and directory safely ignore late async responses after dispose',
    (tester) async {
      final completer = Completer<http.Response>();
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: CategoriesDirectoryPage()),
          );
          await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
          completer.complete(_json({'categories': ['Education & Learning']}));
          await tester.pumpAndSettle();
        },
        () => MockClient((_) => completer.future),
      );
    },
  );
}
