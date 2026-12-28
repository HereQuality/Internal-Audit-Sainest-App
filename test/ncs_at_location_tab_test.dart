import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:internal_audit_app/core/constants/api_constants.dart';
import 'package:internal_audit_app/core/network/dio_client.dart';
import 'package:internal_audit_app/core/network/socket_service.dart';
import 'package:internal_audit_app/core/theme/app_theme.dart';
import 'package:internal_audit_app/models/nc_model.dart';
import 'package:internal_audit_app/models/user_model.dart';
import 'package:internal_audit_app/providers/audits_provider.dart';
import 'package:internal_audit_app/providers/auth_provider.dart';
import 'package:internal_audit_app/providers/dashboard_provider.dart';
import 'package:internal_audit_app/providers/filter_options_provider.dart';
import 'package:internal_audit_app/providers/list_view_memory.dart';
import 'package:internal_audit_app/providers/nc_provider.dart';
import 'package:internal_audit_app/screens/nc/nc_list_screen.dart';
import 'package:internal_audit_app/screens/nc/nc_response_screen.dart';
import 'package:internal_audit_app/screens/nc/nc_review_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/session_fakes.dart';

/// The Auditee's "NCs at My Location" view, and which screen an NC opens on: the response
/// form only for its own auditee while it still waits, answered by a fake server that filters
/// and pages like nc.controller.js#getNCsAtMyLocation.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeAdapter adapter;
  late FakeSockets sockets;
  late List<Map<String, dynamic>> ncs;
  late Map<String, Map<String, dynamic>> newer; // what GET /ncs/:id says instead of the list's row
  late NcProvider provider;

  Map<String, dynamic> nc(int i, {String status = 'Raised', String bucket = 'inProgress', String auditee = 'other'}) => {
    '_id': 'n$i',
    'ncId': 'NC-$i',
    'title': 'Finding $i',
    'status': status,
    'bucket': bucket,
    'severity': 'Minor',
    'placeLabel': 'Zone A',
    'startDate': '2026-01-01T00:00:00.000Z',
    'targetDate': '2036-01-01T00:00:00.000Z',
    'auditId': {'_id': 'a1', 'title': 'GMP Audit'},
    'raisedByEmployeeId': {'_id': 'raiser', 'employeeName': 'Ravi'},
    'auditeeEmployeeId': {'_id': auditee, 'employeeName': auditee == 'me' ? 'Me Myself' : 'Asha'},
  };

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    ncs = [];
    newer = {};
    adapter = FakeAdapter()
      ..handler = (o) async {
        if (o.path == ApiConstants.ncsAtMyLocation) {
          final q = o.queryParameters;
          final found = ncs.where((n) => '${n['title']}'.toLowerCase().contains('${q['search'] ?? ''}'.toLowerCase())).toList();
          final rows = found.where((n) => q['bucket'] == null || n['bucket'] == q['bucket']).toList();
          final page = q['page'] as int, limit = q['limit'] as int;
          int count(String b) => found.where((n) => n['bucket'] == b).length;
          return json(200, {
            'data': {
              'ncs': rows.skip((page - 1) * limit).take(limit).toList(),
              'total': rows.length,
              'page': page,
              'limit': limit,
              'counts': {
                'total': found.length,
                for (final b in ['inProgress', 'overdue', 'pendingApproval', 'delayed', 'onTime']) b: count(b),
              },
            },
          });
        }
        final id = RegExp(r'^/ncs/(n\d+)$').firstMatch(o.path)?.group(1);
        if (id != null) return json(200, {'data': newer[id] ?? ncs.firstWhere((n) => n['_id'] == id)});
        if (o.path == ApiConstants.ncsMine) {
          return json(200, {
            'data': {'ncs': ncs, 'total': ncs.length, 'page': 1, 'limit': 20},
          });
        }
        return json(200, {'data': []});
      };
    DioClient.instance.dio.httpClientAdapter = adapter;
    sockets = FakeSockets();
    SocketService.debugInstance = sockets.service;
  });

  List<Map<String, dynamic>> asked() => [
    for (final r in adapter.where('GET', ApiConstants.ncsAtMyLocation)) r.queryParameters,
  ];

  Future<void> settleUi(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(WidgetTester tester, {bool openTab = true, double width = 800}) async {
    tester.view.physicalSize = Size(width, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    provider = NcProvider()..setSelfEmployeeId('me');
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuditsProvider()),
          ChangeNotifierProvider.value(value: provider),
          ChangeNotifierProvider(create: (_) => DashboardProvider()),
          ChangeNotifierProvider(
            create: (_) => AuthProvider()
              ..user = UserModel.fromJson({'_id': 'me', 'roleType': 'Employee', 'employeeName': 'Me Myself'}),
          ),
          ChangeNotifierProvider(create: (_) => FilterOptionsProvider()),
          ChangeNotifierProvider(create: (_) => ListViewMemory()),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          home: const Scaffold(body: NcListScreen(mode: NcListMode.auditeeOnly)),
        ),
      ),
    );
    await settleUi(tester);
    if (openTab) {
      await tester.tap(find.byKey(const ValueKey('nc-view-2')));
      await settleUi(tester);
    }
  }

  testWidgets('nothing is asked until the view is opened; then 20, and 20 more per Load more', (tester) async {
    ncs = [for (var i = 0; i < 46; i++) nc(i)];
    await pump(tester, openTab: false);
    expect(asked(), isEmpty);
    await tester.tap(find.byKey(const ValueKey('nc-view-2')));
    await settleUi(tester);
    expect(asked().single, {'page': 1, 'limit': 20});
    expect(find.text('Showing 20 of 46 NCs'), findsOneWidget);
    expect(find.text('All (46)'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.textContaining('Show 2'),
      600,
      scrollable: find.descendant(of: find.byKey(const ValueKey('location-nc-list')), matching: find.byType(Scrollable)),
    );
    expect(asked(), hasLength(1), reason: 'scrolling alone loads nothing');
    await tester.tap(find.textContaining('Show 2'));
    await settleUi(tester);
    expect(asked().last['page'], 2);
    expect(find.text('Showing 40 of 46 NCs'), findsOneWidget);
  });

  testWidgets('search and status chip are the server\'s; the chip counts stay', (tester) async {
    ncs = [nc(1), nc(2, bucket: 'overdue'), nc(12, bucket: 'overdue')];
    await pump(tester);
    await tester.tap(find.text('Overdue (2)'));
    await settleUi(tester);
    expect(asked().last['bucket'], 'overdue');
    expect(find.text('Finding 1'), findsNothing);
    expect(find.text('In Progress (1)'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('location-nc-search')), 'finding 12');
    await settleUi(tester);
    expect(asked().last, containsPair('search', 'finding 12'));
    expect(find.text('Finding 12'), findsOneWidget);
    expect(find.text('Finding 2'), findsNothing);

    await tester.tap(find.text('Clear'));
    await settleUi(tester);
    expect(asked().last, {'page': 1, 'limit': 20});
    expect(find.text('3 NCs'), findsOneWidget);
  });

  testWidgets('a colleague\'s waiting NC opens to read, my own opens the form', (tester) async {
    ncs = [nc(1), nc(2, auditee: 'me')];
    await pump(tester);
    expect(find.text('Awaiting response'), findsNWidgets(2));
    expect(find.widgetWithText(FilledButton, 'Respond'), findsOneWidget);

    await tester.tap(find.text('Finding 1'));
    await settleUi(tester);
    expect(find.byType(NcResponseScreen), findsNothing);
    expect(find.byType(NcReviewScreen), findsOneWidget);
    expect(find.text('Waiting for Asha to respond.'), findsOneWidget);
    await tester.pageBack();
    await settleUi(tester);

    await tester.tap(find.widgetWithText(FilledButton, 'Respond'));
    await settleUi(tester);
    expect(find.byType(NcResponseScreen), findsOneWidget);
    expect(find.text('Your response is needed.'), findsOneWidget);
  });

  testWidgets('the NCs view too: under All Members another person\'s NC has no Respond', (tester) async {
    ncs = [nc(1)];
    await pump(tester, openTab: false);
    expect(find.text('Respond'), findsNothing);
    await tester.tap(find.text('Finding 1'));
    await settleUi(tester);
    expect(find.byType(NcReviewScreen), findsOneWidget);
  });

  testWidgets('an NC answered meanwhile shows its thread, not the form again', (tester) async {
    ncs = [nc(1, auditee: 'me')];
    newer['n1'] = nc(1, auditee: 'me', status: 'Response Submitted');
    await pump(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Respond'));
    await settleUi(tester);
    await settleUi(tester);
    expect(find.byType(NcResponseScreen), findsNothing);
    expect(find.byType(NcReviewScreen), findsOneWidget);
    expect(find.text('You have responded. Waiting for Ravi to review it.'), findsOneWidget);
    expect(find.text('Submit Response'), findsNothing);
  });

  testWidgets('what is typed is kept when the fresh copy lands', (tester) async {
    ncs = [nc(1, auditee: 'me')];
    await pump(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Respond'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    final field = find.byType(TextField).hitTestable().first;
    await tester.enterText(field, 'Cleaned the line');
    await settleUi(tester);
    expect(find.text('Cleaned the line'), findsOneWidget);
  });

  Map<String, dynamic> answered(Map<String, dynamic> of, List<String> texts) => {
    ...of,
    'reopenCount': texts.length,
    'responseHistory': [
      for (final (i, t) in texts.indexed)
        {
          'cycle': i + 1,
          for (final f in ['correctionAction', 'rootCause', 'correctiveAction', 'preventiveAction']) f: t,
          'verificationAction': 'Reject',
          'verificationNote': 'More detail',
        },
    ],
  };

  testWidgets('typed text survives finding out that the NC was answered meanwhile', (tester) async {
    ncs = [nc(1, auditee: 'me')];
    await pump(tester);
    final answer = Completer<void>();
    final normal = adapter.handler!;
    adapter.handler = (o) async {
      if (o.path == '/ncs/n1') await answer.future;
      return normal(o);
    };
    newer['n1'] = nc(1, auditee: 'me', status: 'Response Submitted');
    await tester.tap(find.widgetWithText(FilledButton, 'Respond'));
    await settleUi(tester);
    await tester.enterText(find.byType(TextField).hitTestable().first, 'Cleaned the line');
    answer.complete();
    await settleUi(tester);
    expect(find.text('Cleaned the line'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('See the NC'), 300, scrollable: find.byType(Scrollable).hitTestable().first);
    expect(find.text('Submit Response'), findsNothing);
    await tester.tap(find.text('See the NC'));
    await settleUi(tester);
    expect(find.byType(NcReviewScreen), findsOneWidget);
  });

  testWidgets('an NC given to somebody else meanwhile leaves the form', (tester) async {
    ncs = [nc(1, auditee: 'me')];
    newer['n1'] = nc(1);
    await pump(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Respond'));
    await settleUi(tester);
    await settleUi(tester);
    expect(find.byType(NcResponseScreen), findsNothing);
    expect(find.text('Waiting for Asha to respond.'), findsOneWidget);
  });

  testWidgets('an untouched form takes the newest rejected answers', (tester) async {
    ncs = [answered(nc(1, auditee: 'me'), ['first try'])];
    newer['n1'] = answered(nc(1, auditee: 'me'), ['first try', 'second try']);
    await pump(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Respond'));
    await settleUi(tester);
    await settleUi(tester);
    expect(find.text('first try'), findsNothing);
    expect(find.text('second try'), findsWidgets);
  });

  testWidgets('a thread that turns out to be rejected offers Respond', (tester) async {
    ncs = [nc(1, auditee: 'me', status: 'Response Submitted')];
    newer['n1'] = answered(nc(1, auditee: 'me'), ['first try']);
    await pump(tester);
    await tester.tap(find.text('Finding 1'));
    await settleUi(tester);
    await tester.tap(find.byKey(const ValueKey('nc-respond')));
    await settleUi(tester);
    await settleUi(tester);
    expect(find.byType(NcResponseScreen), findsOneWidget);
    expect(find.text('first try'), findsWidgets);
  });

  testWidgets('a live nc_ update re-reads the open view; logout empties it', (tester) async {
    ncs = [nc(1)];
    await pump(tester, width: 390);
    expect(tester.takeException(), isNull);
    provider.locationNcFilters = {'severity': 'Major'};
    provider.resetForLogout();
    expect(provider.locationList.items, isEmpty);
    expect(provider.locationList.counts, isNull);
    expect(provider.locationNcFilters, isEmpty);
  });

  test('statusLabel says it in plain words', () {
    expect(
      [for (final s in ['Raised', 'Response Submitted', 'Verification', 'Closed']) NcModel.fromJson({'status': s}).statusLabel],
      ['Awaiting response', 'Response submitted', 'Under verification', 'Closed'],
    );
  });
}
