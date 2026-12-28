import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_colors.dart';
import '../../core/utils/formatters.dart';
import '../../models/nc_model.dart';
import '../../models/nc_report_model.dart';
import '../../providers/auth_provider.dart';
import '../../providers/list_view_memory.dart';
import '../../providers/nc_paged_list.dart';
import '../../providers/nc_provider.dart';
import '../../widgets/app_loading.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_sheet.dart' show AuditFilterSelection, FilterButton, showAuditFilterSheet;
import '../../widgets/max_width_scroll.dart';
import '../../widgets/nc_page_footer.dart';
import '../../widgets/report_tiles.dart' show ncBucketColor;
import '../../widgets/status_badge.dart';
import '../../widgets/status_filter_chip_row.dart';
import 'nc_open.dart';

/// screens/nc/ncs_at_location_tab.dart
/// ───────────────────────────────────
/// The Auditee's "NCs at My Location" view: every NC raised at the places the signed-in
/// person belongs to or leads, whoever raised it and whoever answers for it. The phone twin
/// of the web's Components/Common/NCsAtMyLocationSection.jsx, over GET /ncs/at-my-location.
///
/// 20 at a time with a "Load more" button; the search, the status chips (with the server's
/// counts) and the filters are this view's own and answered by the server. Reading only,
/// except that the person's own waiting NCs open on the response form (see [openNc]).
class NcsAtLocationTab extends StatefulWidget {
  /// Whether this view is the one showing: only then do live updates refresh it.
  final bool active;

  const NcsAtLocationTab({super.key, this.active = true});

  @override
  State<NcsAtLocationTab> createState() => _NcsAtLocationTabState();
}

class _NcsAtLocationTabState extends State<NcsAtLocationTab> {
  static const _memoryId = 'nc-location-ncs';
  static const _searchDelay = Duration(milliseconds: 400);
  static final _day = DateFormat('yyyy-MM-dd');

  late final NcProvider _provider;
  late final ListScreenMemory _saved;
  late final TextEditingController _search;
  late final ScrollController _scroll;
  late AuditFilterSelection _filters;
  Timer? _debounce;

  NcPagedList get _list => _provider.locationList;

  @override
  void initState() {
    super.initState();
    _provider = context.read<NcProvider>();
    _saved = context.read<ListViewMemory>().screen(_memoryId);
    _search = TextEditingController(text: _saved.search);
    _scroll = ScrollController(initialScrollOffset: _saved.scroll)
      ..addListener(() => _saved.scroll = _scroll.offset);
    _filters = _saved.extra['filters'] as AuditFilterSelection? ?? const AuditFilterSelection();
    _provider.locationNcFilters = _params(_filters);
    _list.setNarrowing(chip: _saved.chip, search: _saved.search);
    _provider.locationNcsInUse = widget.active;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _list.refreshLoaded();
    });
  }

  @override
  void didUpdateWidget(NcsAtLocationTab old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    _provider.locationNcsInUse = widget.active;
    // What moved while another view was showing is read when this one comes back.
    if (widget.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active) _list.refreshLoaded();
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _provider.locationNcsInUse = false;
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  static Map<String, dynamic> _params(AuditFilterSelection f) => {
    if (f.locations.isNotEmpty) 'locationIds': f.locations.join(','),
    if (f.departments.isNotEmpty) 'departmentIds': f.departments.join(','),
    if (f.auditTypes.isNotEmpty) 'auditType': f.auditTypes.join(','),
    if (f.flags.isNotEmpty) 'severity': f.flags.join(','),
    if (f.dateFrom != null) 'fromDate': _day.format(f.dateFrom!),
    if (f.dateTo != null) 'toDate': _day.format(f.dateTo!),
  };

  int get _activeCount => [
    _filters.locations.isNotEmpty || _filters.departments.isNotEmpty,
    _filters.auditTypes.isNotEmpty,
    _filters.flags.isNotEmpty,
    _filters.dateFrom != null || _filters.dateTo != null,
  ].where((on) => on).length;

  bool get _narrowed => _activeCount > 0 || _list.search.isNotEmpty || _list.chip != 'All';

  // Another question starts again from its first 20, at the top.
  Future<void> _reload() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    return _list.loadFirst();
  }

  void _onSearch(String text) {
    _saved.search = text;
    setState(() {}); // the clear button
    _debounce?.cancel();
    _debounce = Timer(text.trim().isEmpty ? Duration.zero : _searchDelay, () {
      if (mounted && _list.setNarrowing(search: text)) _reload();
    });
  }

  void _onChip(String chip) {
    _saved.chip = chip;
    if (_list.setNarrowing(chip: chip)) _reload();
  }

  void _setFilters(AuditFilterSelection next) {
    _filters = next;
    _saved.extra['filters'] = next;
    _provider.locationNcFilters = _params(next);
  }

  Future<void> _openFilters() async {
    final picked = await showAuditFilterSheet(context, initial: _filters, showFlag: true, showPeople: false);
    if (picked == null || !mounted) return;
    setState(() => _setFilters(picked));
    _reload();
  }

  void _clearAll() {
    _debounce?.cancel();
    _search.clear();
    _saved
      ..search = ''
      ..chip = 'All';
    setState(() => _setFilters(const AuditFilterSelection()));
    _list.setNarrowing(chip: 'All', search: '');
    _reload();
  }

  Future<void> _open(NcModel nc) async {
    await openNc(context, nc);
    // It may just have been answered or approved there.
    if (mounted) unawaited(_list.refreshLoaded());
  }

  @override
  Widget build(BuildContext context) {
    context.watch<NcProvider>(); // the list reports through it
    final myId = context.read<AuthProvider>().user?.id;
    final list = _list;
    final counts = list.counts;
    final items = list.items;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: TextField(
            key: const ValueKey('location-nc-search'),
            controller: _search,
            textInputAction: TextInputAction.search,
            onChanged: _onSearch,
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search, size: 20),
              hintText: 'Search NC, audit or person...',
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
          options: ['All', ...ncChipBuckets.keys],
          selected: list.chip,
          onSelected: _onChip,
          dotColorFor: (chip) => chip == 'All' ? null : ncBucketColor(ncBucketOfChip(chip)),
          labelFor: (chip) {
            final bucket = ncBucketOfChip(chip);
            if (counts == null) return chip;
            return '$chip (${bucket == null ? counts.total : counts.countFor(bucket)})';
          },
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: items.isEmpty
                    ? const SizedBox.shrink()
                    : NcCountLine(loaded: items.length, total: list.total, hasMore: list.hasMore),
              ),
              if (_narrowed) TextButton(onPressed: _clearAll, child: const Text('Clear')),
              FilterButton(activeCount: _activeCount, onTap: _openFilters, minHeight: 44),
            ],
          ),
        ),
        Expanded(child: MaxWidthScroll(child: _body(list, myId))),
      ],
    );
  }

  Widget _body(NcPagedList list, String? myId) {
    final items = list.items;
    if (items.isEmpty) {
      if (list.error != null) return ErrorState(message: list.error!, onRetry: _reload);
      if (list.isLoading || !list.hasLoaded) return const AppLoading();
    }
    return RefreshIndicator(
      onRefresh: _list.loadFirst,
      child: ListView.separated(
        key: const ValueKey('location-nc-list'),
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(16, 0, 16, 24 + MediaQuery.paddingOf(context).bottom),
        itemCount: items.length + 1,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          if (i < items.length) {
            return LocationNcCard(key: ValueKey('location-nc-${items[i].id}'), nc: items[i], myId: myId, onTap: () => _open(items[i]));
          }
          if (items.isEmpty) {
            return Padding(
              padding: const EdgeInsets.only(top: 48),
              child: EmptyState(
                icon: Icons.location_on_outlined,
                title: _narrowed ? 'No NCs match' : 'No NCs at your location',
                subtitle: _narrowed ? 'Try another word, status or filter.' : 'NCs raised at the places you belong to show here.',
              ),
            );
          }
          return NcPageFooter(
            hasMore: list.hasMore,
            isLoadingMore: list.isLoadingMore,
            error: list.moreError ?? list.error,
            onRetry: () => list.moreError != null ? list.loadMore(retry: true) : _reload(),
            onLoadMore: list.loadMore,
            remaining: list.total == null ? null : list.total! - items.length,
          );
        },
      ),
    );
  }
}

/// One NC at one of my places: where it stands (in colour), what it is about, where, and who
/// answers for it. "You" marks the signed-in person.
class LocationNcCard extends StatelessWidget {
  final NcModel nc;
  final String? myId;
  final VoidCallback onTap;

  const LocationNcCard({super.key, required this.nc, required this.myId, required this.onTap});

  String _person(NcPersonRef p) => myId != null && p.id == myId ? 'You' : p.name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final statusColor = AppColors.forNcStatus(nc.status);
    final overdue = nc.bucket == NcBucket.overdue;
    final faint = Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.outline);

    Widget fact(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: scheme.outline),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall)),
        ],
      ),
    );

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(border: Border(left: BorderSide(color: statusColor, width: 4))),
          padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  StatusBadge(label: nc.statusLabel, color: statusColor),
                  if (overdue) const StatusBadge(label: 'Overdue', color: AppColors.red),
                  StatusBadge(label: nc.severity, color: nc.severity == 'Major' ? AppColors.red : AppColors.amber),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                nc.title.replaceAll(RegExp(r'\s+'), ' '),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              Text(nc.auditTitle.isEmpty ? nc.ncId : '${nc.ncId}  ·  ${nc.auditTitle}', style: faint),
              const SizedBox(height: 3),
              if ((nc.placeLabel ?? '').isNotEmpty) fact(Icons.place_outlined, nc.placeLabel!),
              fact(Icons.person_outline, 'Auditee: ${_person(nc.auditee)}  ·  Raised by: ${_person(nc.raisedBy)}'),
              fact(
                Icons.event_outlined,
                nc.completionDate != null
                    ? 'Closed ${Formatters.date(nc.completionDate)}'
                    : 'Due ${Formatters.date(nc.targetDate)}',
              ),
              if (nc.awaitsResponseFrom(myId))
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(onPressed: onTap, child: const Text('Respond')),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
