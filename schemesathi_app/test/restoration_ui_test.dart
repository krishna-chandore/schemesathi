import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_application_1/citizen_form/form.dart';
import 'package:flutter_application_1/citizen_form/form_service.dart';
import 'package:flutter_application_1/home/categories_directory_page.dart';
import 'package:flutter_application_1/home/home_page.dart';
import 'package:flutter_application_1/profile/profile_page.dart';
import 'package:flutter_application_1/schemes/guidance.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

http.Response _json(Object body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await FormService.clearSession();
  });

  testWidgets(
    'category directory restores sector metadata and passes exact API query',
    (tester) async {
      String? selectedQuery;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: CategoriesDirectoryPage(
                onSelectCategory: (q) => selectedQuery = q,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Agriculture, Rural & Environment'),
            findsOneWidget,
          );
          expect(
            find.text('Social Welfare & Empowerment'),
            findsOneWidget,
          );
          expect(find.byIcon(Icons.eco_outlined), findsOneWidget);
          expect(
            find.textContaining('irrigation, livestock'),
            findsOneWidget,
          );

          await tester.tap(find.text('Agriculture, Rural & Environment'));
          await tester.pumpAndSettle();
          expect(selectedQuery, 'Agriculture,Rural & Environment');
        },
        () => MockClient((request) async {
          if (request.url.path == '/schemes/categories') {
            return _json({
              'categories': [
                'Agriculture,Rural & Environment',
                'Social welfare & Empowerment',
              ],
            });
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'citizen form step 5 restores styled checklist and hides untouched null/false fields',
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
          expect(find.text('Available Documents & Records'), findsOneWidget);
          expect(find.text('Selected Documents: 0'), findsOneWidget);
          expect(find.text('1. Identity & Personal IDs'), findsOneWidget);
          expect(find.text('Aadhaar Card'), findsOneWidget);
          expect(find.text('local residence outside'), findsNothing);
          expect(find.text('household size'), findsNothing);
          expect(find.text('null'), findsNothing);
          expect(find.text('false'), findsNothing);

          await tester.tap(find.text('Select All'));
          await tester.pumpAndSettle();
          expect(find.text('Selected Documents: 20'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/documents/preview') {
            return _json({
              'documents': ['Aadhaar Card'],
            });
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'home dashboard restores pastel category tiles and Documents bottom nav label',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: SchemeSathiHomePage(userName: 'Citizen')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Agriculture\n& Farmers'), findsOneWidget);
          expect(find.text('Students &\nEducation'), findsOneWidget);
          expect(find.byIcon(Icons.eco_rounded), findsOneWidget);
          expect(find.text('Documents'), findsOneWidget);
          expect(find.text('My documents'), findsNothing);
        },
        () => MockClient((request) async {
          return switch (request.url.path) {
            '/schemes/categories' => _json({
              'categories': [
                'Agriculture,Rural & Environment',
                'Education & Learning',
              ],
            }),
            '/schemes/latest' => _json({'schemes': []}),
            '/eligibility/recommendations' => _json({
              'eligible': [],
              'needs_more_information': [],
              'application_closed': [],
              'ineligible': [],
            }),
            '/upcoming-milestones' => _json({'milestones': []}),
            '/notifications' => _json({
              'notifications': [],
              'unread_count': 0,
            }),
            _ => _json({}),
          };
        }),
      );
    },
  );

  testWidgets(
    'openGuide opens styled modal bottom sheet for scheme details',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => ElevatedButton(
                    onPressed: () => openGuide(context, 'check', key: 'apy'),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          expect(find.byType(DraggableScrollableSheet), findsOneWidget);
          expect(find.text('Atal Pension Yojana'), findsOneWidget);
          expect(find.text('Save scheme'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Ask about these sources'),
            300,
            scrollable: find.byType(Scrollable).last,
          );
          expect(find.text('Ask about these sources'), findsOneWidget);
        },
        () => MockClient((request) async {
          return switch (request.url.path) {
            '/profile' => _json({}),
            '/schemes/apy' => _json({
              'scheme_key': 'apy',
              'name': 'Atal Pension Yojana',
              'state': 'Central',
              'authority': 'DFS',
              'application_status': 'open',
              'apply_links': ['https://npscra.nsdl.co.in'],
              'data': {
                'title': 'Atal Pension Yojana',
                'level': 'Central',
                'description': 'Contributory pension.',
                'benefits': 'Fixed pension ₹1,000 to ₹5,000.',
              },
            }),
            '/eligibility/check' => _json({
              'scheme_title': 'Atal Pension Yojana',
              'status': 'eligible',
              'is_application_open': true,
              'citations': [
                {
                  'title': 'APY FAQ',
                  'section': 'Eligibility',
                  'url': 'https://financialservices.gov.in/apy',
                  'quote': 'Age 18-39',
                  'authority': 'DFS',
                  'reference': 'DFS',
                  'retrieved_at': '2026-12-17T00:00:00Z',
                },
              ],
              'criteria': [],
              'passed_conditions': ['Entry age 18–39'],
              'failed_conditions': [],
              'checklist': [],
              'missing_information': [],
            }),
            _ => _json({}),
          };
        }),
      );
    },
  );

  testWidgets(
    'home dashboard supports bookmark toggle, hero carousel, and Home AI modal',
    (tester) async {
      List<String> updatedSaved = [];
      String? askedQuestion;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: SchemeSathiHomePage(userName: 'Citizen')),
          );
          await tester.pumpAndSettle();

          // Hero carousel swipe / dot shows slide 2 CTA
          await tester.drag(find.byType(PageView), const Offset(-400, 0));
          await tester.pumpAndSettle();
          expect(find.text('Open Document Checklist'), findsOneWidget);

          // Bookmark toggle on recommended card persists via PUT /profiles/me
          await tester.scrollUntilVisible(
            find.byTooltip('Save scheme').first,
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.byTooltip('Save scheme').first);
          await tester.pumpAndSettle();
          expect(updatedSaved, contains('apy'));

          // Quick Action "Ask AI Assistant" opens interactive Sathi Q&A modal
          await tester.scrollUntilVisible(
            find.text('Ask AI\nAssistant'),
            250,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.tap(find.text('Ask AI\nAssistant'));
          await tester.pumpAndSettle();
          expect(find.text('Sathi Official-Source Q&A'), findsOneWidget);

          await tester.tap(find.text('Who is eligible?'));
          await tester.pumpAndSettle();
          expect(askedQuestion, 'Who is eligible?');
          expect(find.text('Indian citizens aged 18-40.'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/profiles/me' && request.method == 'PUT') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            updatedSaved = List<String>.from(body['saved_schemes'] ?? const []);
            return _json({'saved_schemes': updatedSaved});
          }
          if (request.url.path == '/schemes/apy/ask' && request.method == 'POST') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            askedQuestion = body['question']?.toString();
            return _json({
              'mode': 'extractive_excerpt',
              'highlight': 'Eligibility criteria',
              'answer': 'Indian citizens aged 18-40.',
            });
          }
          return switch (request.url.path) {
            '/profiles/me' => _json({
              'profile_completion_percentage': 85,
              'missing_core_fields': ['annual_income'],
              'saved_schemes': <String>[],
            }),
            '/schemes/categories' => _json({'categories': ['Social welfare & Empowerment']}),
            '/schemes/latest' => _json({'schemes': []}),
            '/eligibility/recommendations' => _json({
              'eligible': [
                {
                  'scheme_key': 'apy',
                  'scheme_name': 'Atal Pension Yojana',
                  'category': 'Social welfare & Empowerment',
                  'level': 'Central',
                  'status': 'eligible',
                  'benefit': 'Fixed monthly pension',
                  'passed_conditions': ['Age eligible'],
                },
              ],
              'needs_more_information': [],
              'application_closed': [],
              'ineligible': [],
            }),
            '/upcoming-milestones' => _json({'milestones': []}),
            '/notifications' => _json({'notifications': [], 'unread_count': 0}),
            _ => _json({}),
          };
        }),
      );
    },
  );

  testWidgets(
    'category directory shows error retry on failure and reloads cleanly',
    (tester) async {
      int attempts = 0;
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: CategoriesDirectoryPage()),
          );
          await tester.pumpAndSettle();
          expect(find.text('Could not load scheme sectors.'), findsOneWidget);

          await tester.tap(find.text('Retry'));
          await tester.pumpAndSettle();
          expect(find.text('Education & Learning'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/schemes/categories') {
            attempts++;
            if (attempts == 1) {
              return http.Response('error', 500);
            }
            return _json({'categories': ['Education & Learning']});
          }
          return _json({});
        }),
      );
    },
  );

  testWidgets(
    'openGuide displays scheme rules metadata, secondary Portal Link, and submissions history',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => Column(
                    children: [
                      ElevatedButton(
                        onPressed: () => openGuide(context, 'check', key: 'pm_kisan'),
                        child: const Text('Scheme'),
                      ),
                      ElevatedButton(
                        onPressed: () => openGuide(context, 'submissions'),
                        child: const Text('History'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('Scheme'));
          await tester.pumpAndSettle();
          expect(find.text('Rule v3'), findsOneWidget);
          expect(find.text('Window: 2026-01-01 – 2026-12-31'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Portal Link'),
            300,
            scrollable: find.descendant(
              of: find.byType(DraggableScrollableSheet),
              matching: find.byType(Scrollable),
            ).first,
          );
          expect(find.text('Official portal'), findsOneWidget);
          expect(find.text('Portal Link'), findsOneWidget);

          Navigator.of(tester.element(find.byType(Guide))).pop();
          await tester.pumpAndSettle();

          await tester.tap(find.text('History'));
          await tester.pumpAndSettle();
          expect(find.text('Submission History'), findsOneWidget);
          expect(find.text('Asha Devi'), findsOneWidget);
          expect(find.text('90% Complete'), findsOneWidget);
        },
        () => MockClient((request) async {
          if (request.url.path == '/submissions') {
            return http.Response.bytes(
              utf8.encode(
                jsonEncode([
                  {
                    'full_name': 'Asha Devi',
                    'state': 'Maharashtra',
                    'district': 'Pune',
                    'occupation': 'Farmer',
                    'profile_completion_percentage': 90,
                    'submitted_at': '2026-12-10T10:00:00Z',
                    'documents': ['Aadhaar Card', 'Land Record'],
                  },
                ]),
              ),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          if (request.url.path == '/schemes/pm_kisan/rules') {
            return _json({
              'scheme_key': 'pm_kisan',
              'rule_version': 3,
              'application_start_date': '2026-01-01',
              'application_end_date': '2026-12-31',
              'official_expiry_date': '2027-03-31',
            });
          }
          return switch (request.url.path) {
            '/profile' => _json({}),
            '/schemes/pm_kisan' => _json({
              'scheme_key': 'pm_kisan',
              'name': 'PM Kisan Samman Nidhi',
              'state': 'Central',
              'authority': 'MoA&FW',
              'application_status': 'open',
              'apply_links': ['https://pmkisan.gov.in'],
              'source_url': 'https://agricoop.gov.in/pmkisan.pdf',
              'data': {'title': 'PM Kisan Samman Nidhi', 'description': 'Farmer income support.'},
            }),
            '/eligibility/check' => _json({
              'scheme_title': 'PM Kisan Samman Nidhi',
              'status': 'eligible',
              'is_application_open': true,
              'citations': [
                {
                  'title': 'PM Kisan Guidelines',
                  'section': 'Eligibility',
                  'url': 'https://pmkisan.gov.in',
                  'quote': 'Landholding farmer families.',
                  'authority': 'MoA&FW',
                  'reference': 'MoA&FW',
                  'retrieved_at': '2026-12-17T00:00:00Z',
                },
              ],
              'criteria': [],
              'passed_conditions': [],
              'failed_conditions': [],
              'checklist': [],
              'missing_information': [],
            }),
            _ => _json({}),
          };
        }),
      );
    },
  );

  testWidgets(
    'profile page displays missing_core_fields and Submission History action',
    (tester) async {
      await http.runWithClient(
        () async {
          await tester.pumpWidget(
            const MaterialApp(home: SchemeSathiProfilePage(userName: 'Citizen')),
          );
          await tester.pumpAndSettle();
          expect(find.text('Missing for full matches (2):'), findsOneWidget);
          expect(find.text('Annual Income'), findsOneWidget);
          expect(find.text('Submission History'), findsOneWidget);
        },
        () => MockClient((request) async {
          return switch (request.url.path) {
            '/profiles/me' => _json({
              'full_name': 'Citizen',
              'state': 'Maharashtra',
              'profile_completion_percentage': 80,
              'missing_core_fields': ['annual_income', 'social_category'],
            }),
            '/schemes/states' => _json({'states': ['Maharashtra']}),
            '/upcoming-milestones' => _json({'milestones': []}),
            _ => _json({}),
          };
        }),
      );
    },
  );
}
