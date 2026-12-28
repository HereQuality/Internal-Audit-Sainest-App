import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:internal_audit_app/core/constants/api_constants.dart';
import 'package:internal_audit_app/core/network/dio_client.dart';
import 'package:internal_audit_app/core/network/socket_service.dart';
import 'package:internal_audit_app/core/theme/app_theme.dart';
import 'package:internal_audit_app/models/nc_model.dart';
import 'package:internal_audit_app/providers/nc_provider.dart';
import 'package:internal_audit_app/providers/notifications_provider.dart';
import 'package:internal_audit_app/screens/notifications/notifications_screen.dart';
import 'package:internal_audit_app/widgets/status_badge.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/session_fakes.dart';

/// The notification center: 20 rows at a time with "Load more", a search and a tab
/// the server answers, and an NC row that shows the NC as it is NOW — answered by a
/// fake server that filters and continues from a cursor like the real one
/// (server/controllers/notification.controller.js).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeAdapter adapter;
  late FakeSockets sockets;
  late List<Map<String, dynamic>> rows;
  late bool offline;
  late bool oldServer; // no cursor, no unread count: paged by number

  Map<String, dynamic> row(int n, {String type = 'audit_created', bool read = false, Map<String, dynamic>? nc, String? status}) => {
    '_id': 'n$n',
    'title': 'Title $n',
    'message': 'Please submit your response as soon as possible. $n',
    'type': type,
    'isRead': read,
    'createdAt': DateTime.utc(2026, 1, 1).add(Duration(minutes: n)).toIso8601String(),
    'referenceId': 'ref$n',
    'nc': ?nc,
    if (status != null) 'state': {'status': status},
  };

  const answered = {
    'ncId': 'NC-7',
    'status': 'Response Submitted',
    'statusLabel': 'Response submitted',
    'heading': 'NC overdue',
    'checkpoint': 'Is the board updated?',
    'auditTitle': 'U Bend Process Audit',
    'place': 'U-Bend',
    'note': 'You have already responded. Waiting for the auditor to review it.',
    'action': null,
    'isOverdue': true,
  };

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    offline = false;
    oldServer = false;
    rows = [for (var n = 45; n > 0; n--) row(n)];
    adapter = FakeAdapter()
      ..handler = (o) async {
        if (offline) connectionError(o);
        if (o.path == ApiConstants.notificationsUnreadCount) return json(200, {'unreadCount': 45});
        if (o.path != ApiConstants.notifications) return json(200, {'data': []});
        final q = o.queryParameters;
        final found = rows
            .where((r) => q['status'] == null || r['isRead'] == (q['status'] == 'read'))
            .where((r) => q['q'] == null || '${r['title']}'.toLowerCase().contains('${q['q']}'.toLowerCase()))
            .toList();
        if (oldServer) {
          final skip = (((q['page'] as int?) ?? 1) - 1) * (q['limit'] as int);
          return json(200, {'data': found.skip(skip).take(q['limit'] as int).toList(), 'total': found.length});
        }
        final from = q['cursor'] == null ? 0 : found.indexWhere((r) => r['_id'] == q['cursor']) + 1;
        final page = found.skip(from).take(q['limit'] as int).toList();
        return json(200, {
          'data': page,
          'total': found.length,
          'unreadCount': rows.where((r) => r['isRead'] == false).length,
          'nextCursor': from + page.length < found.length ? page.last['_id'] : null,
        });
      };
    DioClient.instance.dio.httpClientAdapter = adapter;
    sockets = FakeSockets();
    SocketService.debugInstance = sockets.service;
  });

  List<Map<String, dynamic>> asked() => [
    for (final r in adapter.where('GET', ApiConstants.notifications)) r.queryParameters,
  ];

  group('NotificationsProvider', () {
    late NotificationsProvider p;
    setUp(() => p = NotificationsProvider());
    tearDown(() => p.resetForLogout());

    test('reads 20, then 20 more, then the rest, each row once', () async {
      await p.open();
      expect(p.notifications, hasLength(20));
      expect(p.total, 45);
      expect(p.unreadCount, 45, reason: "the badge is the server's count, not the loaded rows'");
      await p.loadMore();
      expect(p.notifications, hasLength(40));
      await p.loadMore();
      expect({for (final n in p.notifications) n.id}, hasLength(45));
      expect(p.hasMore, isFalse);
      expect(asked().map((q) => q['limit']), everyElement(20));

      adapter.requests.clear();
      await p.loadMore();
      expect(adapter.requests, isEmpty);
    });

    test('a double tap on Load more sends one request', () async {
      await p.open();
      adapter.requests.clear();
      await Future.wait([p.loadMore(), p.loadMore()]);
      expect(asked(), hasLength(1));
      expect(p.notifications, hasLength(40));
    });

    test('a failed Load more keeps the rows and can be tried again', () async {
      await p.open();
      offline = true;
      await p.loadMore();
      expect(p.notifications, hasLength(20));
      expect(p.moreError, isNotNull);
      offline = false;
      await p.loadMore();
      expect(p.moreError, isNull);
      expect(p.notifications, hasLength(40));
    });

    test('search and tab go to the server and start from the top', () async {
      await p.open();
      await p.loadMore();
      await p.setNarrowing(query: ' title 4 ');
      expect(asked().last, {'limit': 20, 'q': 'title 4'});
      expect(p.notifications.map((n) => n.id), ['n45', 'n44', 'n43', 'n42', 'n41', 'n40', 'n4']);
      await p.setNarrowing(query: '', filter: 'read');
      expect(asked().last, {'limit': 20, 'status': 'read'});
      expect(p.notifications, isEmpty);
      expect(p.unreadCount, 45);
    });

    test('a server without cursors is paged by number, and still gives the whole unread count', () async {
      oldServer = true;
      await p.open();
      await pumpEventQueue();
      expect(p.hasMore, isTrue);
      expect(p.unreadCount, 45);
      await p.loadMore();
      await p.loadMore();
      expect({for (final n in p.notifications) n.id}, hasLength(45));
      expect(p.hasMore, isFalse);
    });

    test('a tab that could not be loaded does not show the previous tab under its name', () async {
      await p.open();
      await p.setNarrowing(filter: 'unread');
      offline = true;
      await p.setNarrowing(filter: 'all');
      expect(p.notifications, isEmpty);
      expect(p.errorMessage, isNotNull);
      offline = false;
      await p.fetchNotifications();
      offline = true;
      await p.fetchNotifications();
      expect(p.notifications, hasLength(20), reason: 'a failed refresh of the same tab keeps its rows');
    });

    test('a refresh in place keeps every loaded row', () async {
      await p.open();
      await p.loadMore();
      await p.refreshLoaded();
      expect(asked().last['limit'], 40);
      expect(p.notifications, hasLength(40));
      expect(p.hasMore, isTrue);
    });

    test('a live NC event re-reads the loaded list for its status', () async {
      SocketService.instance.connect('jwt');
      p.startListening();
      await p.open();
      rows.insert(0, row(46, type: 'nc_raised', nc: answered));
      sockets.sockets.single.receive('new_notification', row(46, type: 'nc_raised'));
      expect(p.notifications.first.id, 'n46', reason: 'listed at once, its status follows');
      await Future<void>.delayed(const Duration(milliseconds: 100)); // the re-read is a real async round trip
      expect(p.notifications.first.nc?.status, 'Response Submitted');
      expect(p.notifications.where((n) => n.id == 'n46'), hasLength(1));
      expect(p.total, 46);
    });
  });

  group('an NC opened from a notification', () {
    test('replaces the older copy the "against me" list still holds', () async {
      Map<String, dynamic> nc(String status) => {'_id': 'nc1', 'ncId': 'NC-1', 'title': 'T', 'status': status};
      adapter.handler = (o) async => o.path == ApiConstants.ncDetail('nc1')
          ? json(200, {'data': nc('Response Submitted')})
          : json(200, {'data': {'ncs': [nc('Raised')], 'total': 1, 'page': 1}});
      final p = NcProvider()..setSelfEmployeeId('me');
      await p.fetchAgainstMe();
      expect(p.raisedAgainstMe.single.status, 'Raised');
      await p.fetchById('nc1');
      expect(p.raisedAgainstMe.single.status, 'Response Submitted');
    });

    test("only its auditee is asked for a response, and only while it is their turn", () {
      NcModel nc(String status) => NcModel.fromJson({'_id': 'nc1', 'status': status, 'auditeeEmployeeId': {'_id': 'me'}});
      expect(nc('Raised').awaitsResponseFrom('me'), isTrue);
      expect(nc('Raised').awaitsResponseFrom('auditor'), isFalse);
      expect(nc('Raised').awaitsResponseFrom(null), isFalse);
      for (final s in ['Response Submitted', 'Verification', 'Closed']) {
        expect(nc(s).awaitsResponseFrom('me'), isFalse);
      }
    });
  });

  testWidgets('an audit and a ticket row show their status today; a read row keeps it', (tester) async {
    rows = [
      row(3, type: 'ticket_reply', status: 'Confirmation'),
      row(2, type: 'audit_completed', status: 'NC Response Pending'),
      row(1, type: 'morning_summary'),
    ];
    final p = NotificationsProvider();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p,
        child: MaterialApp(theme: AppTheme.light(), home: const NotificationsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Confirmation pending'), findsOneWidget);
    expect(find.text('NC Response Pending'), findsOneWidget);
    expect(find.byType(StatusBadge), findsNWidgets(2));
    expect(p.notifications.first.markRead().recordStatus, 'Confirmation');
    p.resetForLogout();
  });

  testWidgets('the screen shows the NC as it is now, and grows by Load more', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    rows.insert(0, row(46, type: 'nc_overdue', nc: answered));
    final p = NotificationsProvider();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: p,
        child: MaterialApp(theme: AppTheme.light(), home: const NotificationsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Response submitted'), findsOneWidget);
    expect(find.text('Is the board updated?'), findsOneWidget);
    expect(find.textContaining('already responded'), findsOneWidget);
    expect(find.text('Respond now'), findsNothing);
    expect(find.textContaining('as soon as possible. 46'), findsNothing, reason: 'the frozen message is not shown');

    final more = find.byKey(const ValueKey('notifications-load-more'));
    await tester.scrollUntilVisible(more, 600, scrollable: find.byType(Scrollable).last, maxScrolls: 80);
    expect(find.text('Showing 20 of 46'), findsOneWidget);
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(p.notifications, hasLength(40));

    await tester.enterText(find.byType(TextField), 'Title 12');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('Title 12'), findsWidgets);
    expect(find.text('Showing 1 of 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    p.resetForLogout();
  });
}
