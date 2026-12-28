import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;

import '../core/constants/api_constants.dart';
import '../core/network/dio_client.dart';
import '../core/network/socket_service.dart';
import '../core/notifications/fcm_service.dart';
import '../core/notifications/local_notifications.dart';
import '../core/notifications/notification_prefs.dart';
import '../models/notification_model.dart';

class NotificationsProvider extends ChangeNotifier with WidgetsBindingObserver {
  final Dio _dio = DioClient.instance.dio;

  /// How many are read at a time: the first page, and each "Load more".
  static const pageSize = 20;
  // The most rows the server hands out in one answer (notification.controller.js).
  static const _maxReread = 100;

  bool isLoading = false;
  String? errorMessage;
  bool isLoadingMore = false;
  String? moreError;
  List<NotificationModel> notifications = [];

  /// How many match the tab and the search, whatever has been loaded so far.
  int? total;
  int unreadCount = 0;

  /// The tab (all | unread | read) and the search text — both the server's to
  /// answer, over every notification and not just the loaded ones.
  String filter = 'all';
  String query = '';
  String? _nextCursor;
  // A server that does not hand out cursors yet is paged by number instead.
  bool _pagedByNumber = false;
  bool get hasMore => _pagedByNumber ? notifications.length < (total ?? 0) : _nextCursor != null;
  // The tab + search the rows on screen answer.
  String? _shownFor;
  String get _asking => '$filter|$query';
  // Every read of the list takes a number; only the newest may land.
  int _seq = 0;
  bool _listening = false;
  // Stored so stopListening can remove exactly these two closures — Audits-
  // Provider and NcProvider also register their own 'new_notification'
  // handler (see their startListening), and socket_io_client's off(event)
  // with no handler removes EVERY listener for that event, not just the
  // caller's own. Passing the same closure reference back to off() is what
  // makes stopListening scoped to this provider instead of silently
  // deafening the other two.
  void Function(dynamic data)? _onNewNotification;
  void Function(dynamic data)? _onRefreshUnreadCount;
  void Function(dynamic data)? _onSocketConnect;
  // Bumped when the account signs out. A request that was already on the
  // wire for the previous account finds the number changed when it lands
  // and drops its answer, instead of putting that account's list or count
  // back into the provider the next account is looking at.
  int _epoch = 0;

  /// Wires socket listeners once, after login. Safe to call repeatedly.
  void startListening() {
    if (_listening) return;
    _listening = true;
    _onNewNotification = (data) {
      if (data is Map) {
        final map = Map<String, dynamic>.from(data);
        final incoming = NotificationModel.fromJson(map);
        // The same event can reach this list twice — a socket that reconnected
        // and re-delivered it, or a refetch that already carries it by the
        // time the live event lands. It is listed, counted and announced once.
        final known = incoming.id.isNotEmpty && notifications.any((n) => n.id == incoming.id);
        if (known) return;
        final listLoaded = notifications.isNotEmpty;
        // Under a search or the "Read" tab it does not belong on top.
        if (query.isEmpty && (filter == 'all' || filter == (incoming.isRead ? 'read' : 'unread'))) {
          notifications = [incoming, ...notifications];
          if (total != null) total = total! + 1;
        }
        if (!incoming.isRead) unreadCount += 1;
        notifyListeners();
        // The event carries only its own text; the re-read adds the NC's status,
        // here and on the older rows about the same NC.
        if (listLoaded && incoming.type.startsWith('nc_')) unawaited(refreshLoaded());
        unawaited(_showLiveBanner(map));
      }
    };
    _onRefreshUnreadCount = (_) => fetchUnreadCount();
    // An event emitted while this phone's socket was down is gone for good
    // (socket.io doesn't replay a room emit), and the FCM banner for it
    // never touches this provider — so on every (re)connect, and when the
    // app comes back to the foreground, what the badge and a loaded list
    // hold may be behind the server.
    _onSocketConnect = (_) => _catchUp();
    SocketService.instance.on('new_notification', _onNewNotification!);
    SocketService.instance.on('refresh_unread_count', _onRefreshUnreadCount!);
    SocketService.instance.on('connect', _onSocketConnect!);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _catchUp();
  }

  void _catchUp() {
    unawaited(fetchUnreadCount());
    // Only a list somebody already loaded: it is what would show stale rows.
    if (notifications.isNotEmpty) unawaited(refreshLoaded());
  }

  // Real-time heads-up, on top of the badge, for the moments FCM can't cover
  // on its own: it is what draws an event while the app is open on a phone
  // the server can't push to, and the fast path on Android (the data push
  // follows a second or two later and finds the ledger already claimed).
  // Quiet when the account's Push switch is off or this notification's own
  // topic is (server: preferences.pushNotifications /
  // pushNotificationTypes[type], mirrored into SharedPreferences — a type
  // outside the catalog answers to the master alone).
  //
  // iOS draws the server's alert push itself, also while the app is open, so
  // a second banner from here would double it. It does NOT assume that
  // happens just because a token is registered: it waits for FCM's own
  // foreground callback to say the OS drew this one
  // ([FcmService.awaitNativeAlert]) and only when none arrives draws its own
  // — a phone whose APNs setup is broken still gets a banner while the app is
  // open instead of nothing. With the app in the background iOS draws it
  // natively and no Dart code runs for it, so there is nothing to add and
  // this stays quiet (a banner from a socket that outlived the foreground
  // would repeat the OS's).
  Future<void> _showLiveBanner(Map<String, dynamic> map) async {
    final epoch = _epoch;
    try {
      final type = map['type']?.toString() ?? '';
      if (!await NotificationPrefs.readPushAllowed(type)) return;
      final notificationId = map['_id']?.toString();
      if (defaultTargetPlatform == TargetPlatform.iOS && await NotificationPrefs.readFcmPushReady()) {
        if (!_inForeground) return;
        if (await FcmService.awaitNativeAlert(notificationId)) return;
        if (!_inForeground) return;
      }
      // Signed out while the checks above were waiting (the native-alert wait
      // alone can take seconds): the banner belongs to the account that left.
      if (epoch != _epoch) return;
      await LocalNotifications.showServerBanner(
        notificationId: notificationId,
        type: type,
        referenceId: map['referenceId']?.toString(),
        title: map['title']?.toString() ?? 'Notification',
        body: map['message']?.toString() ?? '',
      );
    } catch (e, st) {
      debugPrint('NotificationsProvider: live banner failed: $e\n$st');
    }
  }

  bool get _inForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  }

  void stopListening() {
    _listening = false;
    WidgetsBinding.instance.removeObserver(this);
    if (_onSocketConnect != null) {
      SocketService.instance.off('connect', _onSocketConnect);
      _onSocketConnect = null;
    }
    if (_onNewNotification != null) {
      SocketService.instance.off('new_notification', _onNewNotification);
      _onNewNotification = null;
    }
    if (_onRefreshUnreadCount != null) {
      SocketService.instance.off('refresh_unread_count', _onRefreshUnreadCount);
      _onRefreshUnreadCount = null;
    }
  }

  /// Back to empty — call on logout. This provider is a single, process-
  /// lifetime instance (main.dart's root MultiProvider), so without this the
  /// NEXT person to sign in on the same phone would see the previous
  /// account's notification titles and unread count until their own first
  /// fetch lands (and, if that fails, for good: the screen only shows a
  /// loader or an error when the list is empty). Also stops listening, so
  /// the next sign-in's AppShell attaches to ITS socket.
  void resetForLogout() {
    stopListening();
    _epoch++;
    notifications = [];
    total = null;
    _nextCursor = null;
    _pagedByNumber = false;
    _shownFor = null;
    filter = 'all';
    query = '';
    unreadCount = 0;
    errorMessage = null;
    moreError = null;
    isLoading = false;
    isLoadingMore = false;
    notifyListeners();
  }

  Future<void> fetchUnreadCount() async {
    final epoch = _epoch;
    try {
      final res = await _dio.get(ApiConstants.notificationsUnreadCount);
      if (epoch != _epoch) return;
      // Unlike almost every other endpoint in this app, this one is NOT
      // wrapped in {isOk, data: ...} — server:
      // notification.controller.js#getUnreadNotificationCount responds
      // with {isOk, unreadCount} directly (same shape the web app's own
      // NotificationBell.jsx reads via res.data.unreadCount). Reading
      // res.data['data'] here (the old code) was always null, so the app
      // bar bell's badge count was silently stuck at 0 no matter how many
      // unread notifications actually existed.
      unreadCount = (res.data['unreadCount'] as num?)?.toInt() ?? 0;
      notifyListeners();
    } catch (_) {
      // Non-critical — badge just won't update this cycle.
    }
  }

  /// The screen was opened: everything, newest first, without the search and tab
  /// it was last left with.
  Future<void> open() {
    filter = 'all';
    query = '';
    return fetchNotifications();
  }

  /// Another tab and/or search text, from its first page.
  Future<void> setNarrowing({String? filter, String? query}) async {
    final nextFilter = filter ?? this.filter;
    final nextQuery = (query ?? this.query).trim();
    if (nextFilter == this.filter && nextQuery == this.query) return;
    this.filter = nextFilter;
    this.query = nextQuery;
    await fetchNotifications();
  }

  Future<Map<String, dynamic>> _read({required int limit, String? cursor, int? page}) async {
    final res = await _dio.get(
      ApiConstants.notifications,
      queryParameters: {
        'limit': limit,
        if (filter != 'all') 'status': filter,
        if (query.isNotEmpty) 'q': query,
        'cursor': ?cursor,
        'page': ?page,
      },
    );
    return Map<String, dynamic>.from(res.data as Map);
  }

  List<NotificationModel> _rowsOf(Map<String, dynamic> body) => (body['data'] as List? ?? [])
      .whereType<Map>()
      .map((e) => NotificationModel.fromJson(Map<String, dynamic>.from(e)))
      .toList();

  /// The first [pageSize]. Rows already on screen stay until the answer lands.
  Future<void> fetchNotifications() async {
    final epoch = _epoch;
    final seq = ++_seq;
    bool stale() => epoch != _epoch || seq != _seq;
    isLoading = true;
    isLoadingMore = false;
    errorMessage = null;
    moreError = null;
    notifyListeners();
    try {
      final body = await _read(limit: pageSize);
      if (stale()) return;
      _show(body, _rowsOf(body));
    } catch (e, st) {
      if (stale()) return;
      debugPrint('NotificationsProvider.fetchNotifications failed: $e\n$st');
      const fallback = 'Could not load notifications.';
      errorMessage = e is DioException ? extractErrorMessage(e, fallback: fallback) : fallback;
      // What is on screen answers the previous tab / search, not this one.
      if (_shownFor != _asking) notifications = [];
    } finally {
      if (!stale()) {
        isLoading = false;
        notifyListeners();
      }
    }
  }

  void _show(Map<String, dynamic> body, List<NotificationModel> rows, {bool keepCursor = false}) {
    notifications = rows;
    total = (body['total'] as num?)?.toInt() ?? rows.length;
    _shownFor = _asking;
    _pagedByNumber = !body.containsKey('nextCursor');
    if (!keepCursor) _nextCursor = body['nextCursor']?.toString();
    final unread = (body['unreadCount'] as num?)?.toInt();
    if (unread != null) {
      unreadCount = unread;
    } else if (hasMore) {
      unawaited(fetchUnreadCount()); // an older server, and these rows are not all of them
    } else if (filter == 'all' && query.isEmpty) {
      unreadCount = rows.where((n) => !n.isRead).length;
    }
  }

  /// The next [pageSize] under what is on screen — "Load more". The server
  /// continues from the last row, so what arrived or was read meanwhile repeats
  /// and skips nothing.
  Future<void> loadMore() async {
    final cursor = _nextCursor;
    if (!hasMore || isLoading || isLoadingMore) return;
    final epoch = _epoch;
    final seq = ++_seq;
    bool stale() => epoch != _epoch || seq != _seq;
    isLoadingMore = true;
    moreError = null;
    notifyListeners();
    try {
      final body = await _read(
        limit: pageSize,
        cursor: cursor,
        page: _pagedByNumber ? notifications.length ~/ pageSize + 1 : null,
      );
      if (stale()) return;
      final have = {for (final n in notifications) n.id};
      _show(body, [...notifications, ..._rowsOf(body).where((n) => !have.contains(n.id))]);
    } catch (e) {
      if (!stale()) moreError = 'Could not load more notifications.';
    } finally {
      if (!stale()) {
        isLoadingMore = false;
        notifyListeners();
      }
    }
  }

  /// The rows on screen read again in place — after an NC was opened, on a live
  /// event, on coming back to the app: no spinner, the scroll position stays, and
  /// a failure keeps what is shown.
  Future<void> refreshLoaded() async {
    if (isLoading) return; // a first page is on its way already
    final epoch = _epoch;
    final seq = ++_seq;
    if (isLoadingMore) {
      isLoadingMore = false; // superseded; its button comes back
      notifyListeners();
    }
    try {
      final body = await _read(limit: notifications.length.clamp(pageSize, _maxReread));
      if (epoch != _epoch || seq != _seq) return;
      final fresh = _rowsOf(body);
      final end = fresh.isEmpty ? null : fresh.last.createdAt;
      if (notifications.length > _maxReread && body['nextCursor'] != null && end != null) {
        // Only the top was read again: the older rows, and the cursor under them, stay.
        final have = {for (final n in fresh) n.id};
        final tail = notifications.where((n) => !have.contains(n.id) && !(n.createdAt?.isAfter(end) ?? true));
        _show(body, [...fresh, ...tail], keepCursor: true);
      } else {
        _show(body, fresh);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('NotificationsProvider.refreshLoaded failed: $e');
    }
  }

  Future<void> markAsRead(String id) async {
    final index = notifications.indexWhere((n) => n.id == id);
    if (index == -1 || notifications[index].isRead) return;
    notifications[index] = notifications[index].markRead();
    unreadCount = (unreadCount - 1).clamp(0, 1 << 30);
    notifyListeners();
    try {
      await _dio.patch(ApiConstants.notificationRead(id));
    } catch (_) {
      // Best effort — a stale unread flag will self-correct on next fetch.
    }
  }

  Future<void> markAllAsRead() async {
    notifications = notifications.map((n) => n.markRead()).toList();
    unreadCount = 0;
    notifyListeners();
    try {
      await _dio.patch(ApiConstants.notificationsReadAll);
    } catch (_) {
      // Best effort.
    }
  }
}
