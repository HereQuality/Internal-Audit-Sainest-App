import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/notifications/notification_navigation.dart';
import '../../core/theme/app_colors.dart';
import '../../core/utils/formatters.dart';
import '../../models/notification_model.dart';
import '../../providers/notifications_provider.dart';
import '../../widgets/app_loading.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/status_badge.dart';
import '../../widgets/status_filter_chip_row.dart';

/// Everything this person was notified about, newest first: the first 20, then
/// "Load more" for the next 20 — with a search and an All / Unread / Read tab that
/// the server answers. A row about an NC shows where that NC stands today.
/// Mirrors the web app's pages/Notifications.jsx.
class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.read<NotificationsProvider>().open();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _toTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _onSearch(String text) {
    setState(() {}); // the clear button
    _debounce?.cancel();
    // An emptied box applies at once.
    _debounce = Timer(Duration(milliseconds: text.trim().isEmpty ? 0 : 350), () {
      if (!mounted) return;
      _toTop();
      context.read<NotificationsProvider>().setNarrowing(query: text);
    });
  }

  Future<void> _open(NotificationModel n) async {
    final provider = context.read<NotificationsProvider>();
    unawaited(provider.markAsRead(n.id));
    await openNotificationTarget(context, type: n.type, referenceId: n.referenceId);
    // Back from the record: its status may have just moved.
    if (mounted && (n.nc != null || n.recordStatus != null)) unawaited(provider.refreshLoaded());
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<NotificationsProvider>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Notifications'),
        actions: [
          if (provider.unreadCount > 0)
            TextButton(
              onPressed: () => context.read<NotificationsProvider>().markAllAsRead(),
              child: const Text('Mark all read'),
            ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              onChanged: _onSearch,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: 'Search checkpoint, audit, NC number...',
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        tooltip: 'Clear search',
                        onPressed: () {
                          _search.clear();
                          _onSearch('');
                        },
                      ),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
          StatusFilterChipRow(
            options: const ['all', 'unread', 'read'],
            selected: provider.filter,
            labelFor: (o) => switch (o) {
              'unread' => provider.unreadCount > 0 ? 'Unread (${provider.unreadCount})' : 'Unread',
              'read' => 'Read',
              _ => 'All',
            },
            onSelected: (o) {
              _toTop();
              context.read<NotificationsProvider>().setNarrowing(filter: o);
            },
          ),
          // A new tab / search is on its way; the rows below still answer the old one.
          SizedBox(
            height: 2,
            child: provider.isLoading && provider.notifications.isNotEmpty ? const LinearProgressIndicator() : null,
          ),
          Expanded(child: _buildBody(provider)),
        ],
      ),
    );
  }

  Widget _buildBody(NotificationsProvider provider) {
    final items = provider.notifications;
    if (items.isEmpty) {
      if (provider.isLoading) return const AppLoading();
      if (provider.errorMessage != null) {
        return ErrorState(message: provider.errorMessage!, onRetry: provider.fetchNotifications);
      }
      final narrowed = provider.query.isNotEmpty || provider.filter != 'all';
      return EmptyState(
        icon: narrowed ? Icons.search_off_rounded : Icons.notifications_none_rounded,
        title: narrowed ? 'No notifications match' : 'No notifications yet',
        subtitle: narrowed ? 'Try another word or tab.' : 'You are all caught up.',
      );
    }
    return RefreshIndicator(
      onRefresh: provider.fetchNotifications,
      child: ListView.builder(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
        itemCount: items.length + 1,
        itemBuilder: (context, index) {
          if (index == items.length) return _LoadMoreFooter(provider: provider);
          final n = items[index];
          final day = _dayLabel(n.createdAt);
          final card = NotificationCard(notification: n, onTap: () => _open(n));
          if (index > 0 && _dayLabel(items[index - 1].createdAt) == day) return card;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
                child: Text(
                  day,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                ),
              ),
              card,
            ],
          );
        },
      ),
    );
  }
}

String _dayLabel(DateTime? at) {
  if (at == null) return 'Earlier';
  final now = DateTime.now();
  final day = at.toLocal();
  // Through UTC so a day is always 24 hours.
  final days = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(day.year, day.month, day.day)).inDays;
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  return Formatters.date(at);
}

class _LoadMoreFooter extends StatelessWidget {
  final NotificationsProvider provider;

  const _LoadMoreFooter({required this.provider});

  @override
  Widget build(BuildContext context) {
    final failed = provider.moreError != null;
    final shown = provider.notifications.length;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        children: [
          Text(
            failed ? provider.moreError! : 'Showing $shown of ${provider.total ?? shown}',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
          ),
          if (provider.hasMore) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              key: const ValueKey('notifications-load-more'),
              onPressed: provider.isLoadingMore || provider.isLoading ? null : provider.loadMore,
              child: provider.isLoadingMore
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(failed ? 'Try again' : 'Load more'),
            ),
          ],
        ],
      ),
    );
  }
}

(IconData, Color) _lookOf(String type) => switch (type) {
  'nc_raised' || 'nc_overdue' => (Icons.warning_amber_rounded, AppColors.red),
  'nc_responded' => (Icons.mark_chat_unread_outlined, AppColors.amber),
  'nc_approved' => (Icons.check_circle_outline, AppColors.green),
  'nc_rejected' => (Icons.replay_rounded, AppColors.red),
  'audit_overdue' => (Icons.assignment_late_outlined, AppColors.red),
  'audit_completed' => (Icons.assignment_turned_in_outlined, AppColors.green),
  'morning_summary' => (Icons.wb_sunny_outlined, AppColors.amber),
  'evening_summary' => (Icons.nightlight_outlined, AppColors.primary),
  _ when type.startsWith('audit_') => (Icons.assignment_outlined, AppColors.blue),
  _ when type.startsWith('ticket_') => (Icons.support_agent_outlined, AppColors.blue),
  _ => (Icons.notifications_outlined, AppColors.slate),
};

/// One notification. About an NC, it shows the NC as it is now (status, whether
/// it is overdue, what is left to do); anything else shows its own text.
class NotificationCard extends StatelessWidget {
  final NotificationModel notification;
  final VoidCallback onTap;

  const NotificationCard({super.key, required this.notification, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final n = notification;
    final nc = n.nc;
    final (icon, rawColor) = _lookOf(n.type);
    final color = AppColors.readable(context, rawColor);
    final faint = TextStyle(fontSize: 12, color: scheme.outline);
    final facts = nc == null
        ? const <String>[]
        : [
            nc.ncId,
            nc.auditTitle,
            nc.place,
            if (nc.status == 'Closed')
              nc.completionDate == null ? '' : 'Closed ${Formatters.date(nc.completionDate)}'
            else
              nc.targetDate == null ? '' : 'Due ${Formatters.date(nc.targetDate)}',
          ].where((f) => f.isNotEmpty).toList();
    final action = switch (nc?.action) {
      'respond' => 'Respond now',
      'review' => 'Review response',
      _ => null,
    };

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: n.isRead ? scheme.surface : Color.alphaBlend(scheme.primary.withValues(alpha: 0.07), scheme.surface),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: n.isRead ? scheme.outlineVariant.withValues(alpha: 0.5) : scheme.primary.withValues(alpha: 0.35)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(color: rawColor.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            nc != null && nc.heading.isNotEmpty ? nc.heading : n.title,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 14.5, fontWeight: n.isRead ? FontWeight.w600 : FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(Formatters.relative(n.createdAt), style: faint.copyWith(fontSize: 11.5)),
                        if (!n.isRead) ...[
                          const SizedBox(width: 6),
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Semantics(
                              label: 'Unread',
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (nc != null) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          StatusBadge(label: nc.statusLabel, color: AppColors.forNcStatus(nc.status)),
                          if (nc.isOverdue) const StatusBadge(label: 'Overdue', color: AppColors.red),
                        ],
                      ),
                    ],
                    if (n.recordStatus case final status?) ...[
                      const SizedBox(height: 6),
                      StatusBadge(
                        label: status == 'Confirmation' ? 'Confirmation pending' : status,
                        color: n.type.startsWith('ticket_')
                            ? AppColors.forTicketStatus(status)
                            : AppColors.forAuditStatus(status),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Text(
                      nc != null && nc.checkpoint.isNotEmpty ? nc.checkpoint : n.message,
                      maxLines: nc != null ? 3 : 6,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, height: 1.35),
                    ),
                    if (facts.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(facts.join('  ·  '), style: faint),
                    ],
                    if (nc != null && nc.note.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(nc.note, style: faint),
                    ],
                    if (action != null) ...[
                      const SizedBox(height: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(action, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: scheme.primary)),
                          Icon(Icons.chevron_right, size: 18, color: scheme.primary),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
