import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_riverpod/jaspr_riverpod.dart';
import 'package:jaspr_router/jaspr_router.dart';
import 'package:riverpod/legacy.dart';

import '../core/activity/activity_feed.dart';
import '../core/activity/activity_targets.dart';
import '../core/providers/environment_provider.dart';
import 'bookings.dart';
import 'listings.dart';

final activityFetchLimitProvider = StateProvider<int>((ref) => activityFetchDefault);
final activityWindowProvider = StateProvider<String>((ref) => 'today');
final activitySummaryTickProvider = StateProvider<int>((ref) => 0);

class ActivitySummary {
  final int? newListings;
  final int? bookingRequests;
  final int? acceptedBookings;
  final int? completedTransactions;
  final double? totalTransactionValue;
  final List<String> failures;

  const ActivitySummary({
    required this.newListings,
    required this.bookingRequests,
    required this.acceptedBookings,
    required this.completedTransactions,
    required this.totalTransactionValue,
    required this.failures,
  });

  static const empty = ActivitySummary(
    newListings: null,
    bookingRequests: null,
    acceptedBookings: null,
    completedTransactions: null,
    totalTransactionValue: null,
    failures: [],
  );
}

final activityFeedProvider = StreamProvider<ActivityFeedUpdate>((ref) {
  if (ref.watch(activeEnvAuthUserProvider).value == null) {
    return Stream.value(ActivityFeedUpdate.empty);
  }
  final db = ref.watch(firestoreProvider);
  final limit = clampActivityLimit(ref.watch(activityFetchLimitProvider));
  return watchActivityFeed(db, limit);
});

final activitySummaryProvider = FutureProvider<ActivitySummary>((ref) async {
  ref.watch(activitySummaryTickProvider);
  if (ref.watch(activeEnvAuthUserProvider).value == null) return ActivitySummary.empty;
  final db = ref.watch(firestoreProvider);
  final cutoff = activityWindowStart(ref.watch(activityWindowProvider), DateTime.now());
  return loadActivitySummary(db, cutoff);
});

class _Slot {
  _Slot(this.source, this.name, this.query);
  final String source;
  final String name;
  final Query<Map<String, dynamic>> query;
  Map<String, Map<String, dynamic>> docs = {};
  bool failed = false;
}

/// Bounded listeners. Each one is `orderBy` a single time field plus `limit`,
/// so Firestore uses the automatic single-field index (applications already
/// have a collection-group index on createdAt).
Stream<ActivityFeedUpdate> watchActivityFeed(FirebaseFirestore db, int limit) {
  final n = clampActivityLimit(limit);
  final tx = activityTransactionLimit(n);
  final slots = <_Slot>[
    _Slot('jobs', 'services posted', db.collection('jobs').orderBy('createdAt', descending: true).limit(n)),
    _Slot('jobs', 'services hired', db.collection('jobs').orderBy('hiredAt', descending: true).limit(n)),
    _Slot('jobs', 'services updated', db.collection('jobs').orderBy('updatedAt', descending: true).limit(n)),
    _Slot(
      'properties',
      'properties posted',
      db.collection('properties').orderBy('createdAt', descending: true).limit(n),
    ),
    _Slot('rentals', 'vehicles posted', db.collection('rentals').orderBy('createdAt', descending: true).limit(n)),
    for (final field in ['createdAt', 'approvedAt', 'rejectedAt', 'completedAt', 'cancelledAt']) ...[
      _Slot(
        'rental_requests',
        'vehicle $field',
        db.collection('rental_requests').orderBy(field, descending: true).limit(n),
      ),
      _Slot(
        'property_requests',
        'property $field',
        db.collection('property_requests').orderBy(field, descending: true).limit(n),
      ),
    ],
    _Slot(
      'applications',
      'service requests',
      db.collectionGroup('applications').orderBy('createdAt', descending: true).limit(n),
    ),
    for (final field in ['createdAt', 'releasedAt', 'refundClaimedAt'])
      _Slot(
        'rental_escrows',
        'vehicle escrow $field',
        db.collection('rental_escrows').orderBy(field, descending: true).limit(n),
      ),
    for (final field in ['createdAt', 'releasedAt', 'refundClaimedAt'])
      _Slot(
        'property_escrows',
        'property escrow $field',
        db.collection('property_escrows').orderBy(field, descending: true).limit(n),
      ),
    _Slot('escrow', 'service escrow created', db.collection('escrow').orderBy('createdAt', descending: true).limit(n)),
    _Slot(
      'escrow',
      'service escrow released',
      db.collection('escrow').orderBy('releasedAt', descending: true).limit(n),
    ),
    _Slot(
      'escrow',
      'service escrow refunded',
      db.collection('escrow').orderBy('refundedAt', descending: true).limit(n),
    ),
    _Slot('transactions', 'payments', db.collection('transactions').orderBy('createdAt', descending: true).limit(tx)),
  ];

  final controller = StreamController<ActivityFeedUpdate>();
  final subs = <StreamSubscription<QuerySnapshot<Map<String, dynamic>>>>[];
  ActivityFeedUpdate? pending;

  void emit() {
    final update = _assemble(slots);
    if (!controller.hasListener) {
      pending = update;
      return;
    }
    controller.add(update);
  }

  controller.onListen = () {
    final queued = pending;
    if (queued != null) controller.add(queued);
  };

  for (final slot in slots) {
    subs.add(
      slot.query.snapshots().listen(
        (snap) {
          final docs = <String, Map<String, dynamic>>{};
          for (final doc in snap.docs) {
            final data = _plain(doc.data());
            data['id'] = doc.id;
            docs[doc.reference.path] = data;
          }
          slot.docs = docs;
          slot.failed = false;
          emit();
        },
        onError: (Object _) {
          slot.failed = true;
          slot.docs = {};
          emit();
        },
      ),
    );
  }

  controller.onCancel = () {
    for (final sub in subs) {
      sub.cancel();
    }
  };
  return controller.stream;
}

ActivityFeedUpdate _assemble(List<_Slot> slots) {
  final bySource = <String, Map<String, Map<String, dynamic>>>{};
  final failed = <String>[];
  for (final slot in slots) {
    bySource.putIfAbsent(slot.source, () => {}).addAll(slot.docs);
    if (slot.failed) failed.add(slot.name);
  }
  final jobTitles = <String, String>{};
  final requestTitles = <String, String>{};
  for (final row in bySource['jobs']?.values ?? const <Map<String, dynamic>>[]) {
    final id = '${row['id'] ?? ''}';
    final title = activityRecordTitle(row);
    if (id.isNotEmpty && title.isNotEmpty) jobTitles[id] = title;
  }
  for (final source in ['rental_requests', 'property_requests']) {
    for (final row in bySource[source]?.values ?? const <Map<String, dynamic>>[]) {
      final id = '${row['id'] ?? ''}';
      final title = activityRecordTitle(row);
      if (id.isNotEmpty && title.isNotEmpty) requestTitles[id] = title;
    }
  }
  final entries = <ActivityEntry>[];
  bySource.forEach((bucket, docs) {
    for (final row in docs.values) {
      entries.addAll(mapActivityRecord(bucket, row, jobTitles: jobTitles, requestTitles: requestTitles));
    }
  });
  failed.sort();
  return ActivityFeedUpdate(mergeActivities(entries), failed);
}

Map<String, dynamic> _plain(Map<String, dynamic> raw) {
  final out = <String, dynamic>{};
  raw.forEach((key, value) {
    out[key] = value is Timestamp ? value.millisecondsSinceEpoch : value;
  });
  return out;
}

Future<ActivitySummary> loadActivitySummary(FirebaseFirestore db, int cutoff) async {
  final failures = <String>[];

  Future<int?> count(String label, Query<Map<String, dynamic>> query) async {
    try {
      final snap = await query.count().get().timeout(const Duration(seconds: 10));
      return snap.count ?? 0;
    } catch (_) {
      failures.add(label);
      return null;
    }
  }

  Future<double?> total(String label, Query<Map<String, dynamic>> query, String field) async {
    try {
      final snap = await query.aggregate(sum(field)).get().timeout(const Duration(seconds: 10));
      return snap.getSum(field) ?? 0;
    } catch (_) {
      failures.add(label);
      return null;
    }
  }

  Query<Map<String, dynamic>> recent(Query<Map<String, dynamic>> query, String field) {
    return query.where(field, isGreaterThanOrEqualTo: cutoff);
  }

  final results = await Future.wait<Object?>([
    count('new services', recent(db.collection('jobs'), 'createdAt')),
    count('new properties', recent(db.collection('properties'), 'createdAt')),
    count('new vehicles', recent(db.collection('rentals'), 'createdAt')),
    count('vehicle requests', recent(db.collection('rental_requests'), 'createdAt')),
    count('property requests', recent(db.collection('property_requests'), 'createdAt')),
    count(
      'service requests',
      db
          .collectionGroup('applications')
          .where('createdAt', isGreaterThanOrEqualTo: cutoff)
          .orderBy('createdAt', descending: true),
    ),
    count('vehicle accepted', recent(db.collection('rental_requests'), 'approvedAt')),
    count('property accepted', recent(db.collection('property_requests'), 'approvedAt')),
    count('services accepted', recent(db.collection('jobs'), 'hiredAt')),
    count('vehicle completed', recent(db.collection('rental_requests'), 'completedAt')),
    count('property completed', recent(db.collection('property_requests'), 'completedAt')),
    count('services completed', recent(db.collection('escrow'), 'releasedAt')),
    total('vehicle value', recent(db.collection('rental_escrows'), 'createdAt'), 'totalPaid'),
    total('property value', recent(db.collection('property_escrows'), 'createdAt'), 'totalPaid'),
    total('service value', recent(db.collection('escrow'), 'createdAt'), 'totalEscrowed'),
  ]);

  int? fold(List<int> indexes) {
    var sum = 0;
    for (final index in indexes) {
      final value = results[index];
      if (value is! int) return null;
      sum += value;
    }
    return sum;
  }

  double? foldMoney(List<int> indexes) {
    var sum = 0.0;
    for (final index in indexes) {
      final value = results[index];
      if (value is! double) return null;
      sum += value;
    }
    return sum;
  }

  return ActivitySummary(
    newListings: fold([0, 1, 2]),
    bookingRequests: fold([3, 4, 5]),
    acceptedBookings: fold([6, 7, 8]),
    completedTransactions: fold([9, 10, 11]),
    totalTransactionValue: foldMoney([12, 13, 14]),
    failures: failures,
  );
}

class DashboardActivitySection extends StatefulComponent {
  const DashboardActivitySection({super.key});

  @override
  State<DashboardActivitySection> createState() => _DashboardActivitySectionState();
}

class _DashboardActivitySectionState extends State<DashboardActivitySection> {
  String _feature = 'all';
  String _kind = 'all';
  int _shown = 8;
  int _lastSummary = 0;
  String _summaryWindow = 'today';
  final Map<String, String> _names = {};
  final Set<String> _pendingNames = {};

  @override
  void initState() {
    super.initState();
    _lastSummary = DateTime.now().millisecondsSinceEpoch;
  }

  @override
  Component build(BuildContext context) {
    final window = context.watch(activityWindowProvider);
    final feedAsync = context.watch(activityFeedProvider);
    final summaryAsync = context.watch(activitySummaryProvider);
    final limit = context.watch(activityFetchLimitProvider);
    final entries = feedAsync.value?.entries ?? const <ActivityEntry>[];
    final failed = feedAsync.value?.failedSources ?? const <String>[];
    final since = activityWindowStart(window, DateTime.now());
    final filtered = filterActivities(entries, feature: _feature, kind: _kind, since: since);
    final visible = filtered.take(_shown).toList();

    if (_summaryWindow != window) {
      _summaryWindow = window;
      _lastSummary = DateTime.now().millisecondsSinceEpoch;
    } else if (feedAsync.hasValue && DateTime.now().millisecondsSinceEpoch - _lastSummary > 20000) {
      _lastSummary = DateTime.now().millisecondsSinceEpoch;
      Future.microtask(() {
        if (mounted) context.read(activitySummaryTickProvider.notifier).state++;
      });
    }
    _resolveNames(visible);

    final summary = summaryAsync.value;
    final summaryLoading = summaryAsync.isLoading && summary == null;

    return div(classes: 'flex flex-col gap-4', [
      div(classes: 'flex flex-col md:flex-row md:items-end justify-between gap-3', [
        div(classes: 'flex flex-col gap-1', [
          div(classes: 'flex items-center gap-2', [
            h2(classes: 'text-lg font-black text-zinc-900 tracking-tight', [
              Component.text('Recent Transactions & Activities'),
            ]),
            span(classes: 'inline-flex items-center gap-1 text-[10px] font-black uppercase text-emerald-600', [
              span(classes: 'w-1.5 h-1.5 rounded-full bg-emerald-500', []),
              Component.text('Live'),
            ]),
          ]),
          p(classes: 'text-xs text-zinc-400 font-bold', [
            Component.text('Services, property rentals, vehicle rentals, and escrow from live records'),
          ]),
        ]),
        div(classes: 'flex items-center gap-1 bg-white border border-zinc-200/70 rounded-full p-1 self-start', [
          _windowButton(context, 'today', 'Today', window),
          _windowButton(context, '7d', 'Last 7 Days', window),
          _windowButton(context, '30d', 'Last 30 Days', window),
        ]),
      ]),
      div(classes: 'grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-3', [
        _card('New Listings', _countText(summary?.newListings, summaryLoading), 'Posts created in this window'),
        _card(
          'Booking Requests',
          _countText(summary?.bookingRequests, summaryLoading),
          'Service, property, and vehicle requests',
        ),
        _card('Accepted Bookings', _countText(summary?.acceptedBookings, summaryLoading), 'Accepted in this window'),
        _card(
          'Completed Transactions',
          _countText(summary?.completedTransactions, summaryLoading),
          'Completed bookings in this window',
        ),
        _card(
          'Total Transaction Value',
          _moneyText(summary?.totalTransactionValue, summaryLoading),
          'Escrow funded in this window',
        ),
      ]),
      if (summary != null && summary.failures.isNotEmpty)
        p(classes: 'text-[11px] text-amber-700 font-semibold', [
          Component.text('Some totals are waiting on a Firestore index or permission: ${summary.failures.join(', ')}.'),
        ]),
      div(classes: 'flex flex-col sm:flex-row gap-2', [
        _select(
          _feature,
          (value) => setState(() {
            _feature = value;
            _shown = 8;
          }),
          [
            _opt('all', 'All features', _feature),
            _opt(activityServices, 'Services', _feature),
            _opt(activityProperty, 'Property Rentals', _feature),
            _opt(activityVehicle, 'Vehicle Rentals', _feature),
            _opt(activityPayments, 'Payments', _feature),
          ],
        ),
        _select(
          _kind,
          (value) => setState(() {
            _kind = value;
            _shown = 8;
          }),
          [
            _opt('all', 'All activity', _kind),
            for (final kind in activityKindOrder) _opt(kind, activityKindLabel(kind), _kind),
          ],
        ),
      ]),
      div(
        classes:
            'bg-white rounded-[22px] border border-zinc-200/60 shadow-[0_4px_20px_rgba(0,0,0,0.02)] overflow-hidden',
        [
          if (feedAsync.isLoading && !feedAsync.hasValue)
            div(classes: 'p-8 flex justify-center', [
              div(classes: 'animate-spin h-6 w-6 border-2 border-zinc-200 border-t-black rounded-full', []),
            ])
          else if (visible.isEmpty)
            div(classes: 'p-8 text-center', [
              p(classes: 'text-sm font-black text-zinc-800', [Component.text('No activity in this window')]),
              p(classes: 'text-xs text-zinc-400 mt-1', [
                Component.text('New listings, bookings, and escrow will show up here as they are written.'),
              ]),
            ])
          else
            div(classes: 'flex flex-col divide-y divide-zinc-100', [
              for (final entry in visible) _row(context, entry),
            ]),
          div(
            classes:
                'px-4 py-3 border-t border-zinc-100 flex flex-col sm:flex-row sm:items-center justify-between gap-2',
            [
              p(classes: 'text-[11px] text-zinc-400 font-semibold', [
                Component.text(
                  visible.isEmpty ? 'Showing 0' : 'Showing ${visible.length} of ${filtered.length} in this window',
                ),
              ]),
              div(classes: 'flex items-center gap-2', [
                if (_shown < filtered.length)
                  button(
                    onClick: () => setState(() => _shown = filtered.length),
                    classes: 'px-3 py-1.5 rounded-xl bg-black text-white text-[10px] font-black uppercase tracking-wider cursor-pointer border-0',
                    [Component.text('View all')],
                  ),
                if (limit < activityFetchCap)
                  button(
                    onClick: () {
                      context.read(activityFetchLimitProvider.notifier).state = clampActivityLimit(limit + 16);
                      setState(() => _shown = filtered.length + 64);
                    },
                    classes: 'px-3 py-1.5 rounded-xl bg-zinc-100 hover:bg-zinc-200 text-zinc-800 text-[10px] font-black uppercase tracking-wider cursor-pointer border-0',
                    [Component.text('Load older')],
                  )
                else
                  span(classes: 'text-[10px] text-zinc-400 font-semibold', [
                    Component.text('Latest $activityFetchCap records from each source'),
                  ]),
              ]),
            ],
          ),
        ],
      ),
      if (failed.isNotEmpty)
        p(classes: 'text-[11px] text-amber-700 font-semibold', [
          Component.text('These sources did not load: ${failed.join(', ')}.'),
        ]),
    ]);
  }

  Component _windowButton(BuildContext context, String value, String label, String selected) {
    final on = selected == value;
    return button(
      onClick: () {
        context.read(activityWindowProvider.notifier).state = value;
        setState(() => _shown = 8);
      },
      classes:
          'px-3 py-1.5 rounded-full text-[10px] font-black uppercase tracking-wider border-0 cursor-pointer ${on ? 'bg-black text-white' : 'bg-transparent text-zinc-500'}',
      [Component.text(label)],
    );
  }

  Component _card(String title, String value, String caption) {
    return div(
      classes: 'bg-white rounded-[22px] border border-zinc-200/50 p-4 flex flex-col gap-2 shadow-[0_4px_20px_rgba(0,0,0,0.02)]',
      [
        span(classes: 'text-[9px] font-extrabold text-zinc-400 uppercase tracking-wider', [Component.text(title)]),
        h3(classes: 'text-xl font-black text-zinc-950 tracking-tight truncate', [Component.text(value)]),
        span(classes: 'text-[10px] text-zinc-400 font-semibold', [Component.text(caption)]),
      ],
    );
  }

  Component _select(String selected, void Function(String value) onChanged, List<Component> options) {
    return select(
      classes:
          'bg-white border border-zinc-200 rounded-xl px-3 py-2 text-[11px] font-bold text-zinc-700 focus:outline-none',
      onChange: (values) => onChanged(values.isNotEmpty ? values.first : selected),
      options,
    );
  }

  Component _opt(String value, String label, String selected) {
    return option(value: value, selected: selected == value, [Component.text(label)]);
  }

  Component _row(BuildContext context, ActivityEntry entry) {
    final when = _formatTime(entry.at);
    final who = _who(entry);
    final amount = entry.amount == null ? '' : '₱${entry.amount!.toStringAsFixed(2)}';
    return button(
      onClick: () => _open(context, entry),
      classes: 'w-full text-left px-4 py-3 bg-white hover:bg-zinc-50 transition-colors cursor-pointer border-0',
      [
        div(classes: 'flex flex-col sm:flex-row sm:items-start justify-between gap-2', [
          div(classes: 'flex flex-col gap-1 min-w-0', [
            div(classes: 'flex flex-wrap items-center gap-2', [
              span(classes: 'text-[10px] font-mono text-zinc-400', [Component.text(when)]),
              span(
                classes:
                    'text-[9px] font-black uppercase tracking-wider px-1.5 py-0.5 rounded bg-zinc-100 text-zinc-500',
                [
                  Component.text(entry.category),
                ],
              ),
            ]),
            span(classes: 'text-xs font-black text-zinc-900', [Component.text(entry.description)]),
            p(classes: 'text-[11px] text-zinc-500 font-semibold truncate', [
              Component.text(_meta(who, entry.listing, entry.reference, amount)),
            ]),
          ]),
          span(
            classes:
                'text-[9px] font-black uppercase tracking-wider px-2 py-1 rounded-full ${_statusClass(entry.status)} w-fit',
            [
              Component.text(entry.status.isEmpty ? activityKindLabel(entry.kind) : entry.status),
            ],
          ),
        ]),
      ],
    );
  }

  void _open(BuildContext context, ActivityEntry entry) {
    if (entry.route == '/listings') {
      context.read(listingsTabProvider.notifier).state = entry.tab.isEmpty ? 'services' : entry.tab;
      context.read(listingsPageProvider.notifier).state = 1;
      context.read(listingsCursorsProvider.notifier).state = [null];
      context.read(selectedListingIdProvider.notifier).state = entry.targetId;
    } else if (entry.route == '/bookings') {
      context.read(bookingsTabProvider.notifier).state = entry.tab.isEmpty ? 'services' : entry.tab;
      context.read(bookingsPageProvider.notifier).state = 1;
      context.read(bookingsCursorsProvider.notifier).state = [null];
      context.read(selectedBookingIdProvider.notifier).state = entry.targetId;
    } else if (entry.route == '/withdrawals') {
      context.read(selectedPlatformTransactionIdProvider.notifier).state = entry.targetId;
    }
    if (entry.route.isNotEmpty) Router.of(context).push(entry.route);
  }

  void _resolveNames(List<ActivityEntry> rows) {
    final ids = <String>[];
    for (final row in rows) {
      if (row.userId.isEmpty ||
          row.userName.isNotEmpty ||
          _names.containsKey(row.userId) ||
          _pendingNames.contains(row.userId)) {
        continue;
      }
      ids.add(row.userId);
      if (ids.length == 10) break;
    }
    if (ids.isEmpty) return;
    _pendingNames.addAll(ids);
    final db = context.read(firestoreProvider);
    db
        .collection('users')
        .where(FieldPath.documentId, whereIn: ids)
        .get()
        .then((snap) {
          if (!mounted) return;
          final found = <String, String>{};
          for (final doc in snap.docs) {
            final data = doc.data();
            final name = '${data['name'] ?? data['username'] ?? data['displayName'] ?? ''}'.trim();
            if (name.isNotEmpty) found[doc.id] = name;
          }
          setState(() {
            _names.addAll(found);
            for (final id in ids) {
              _names.putIfAbsent(id, () => '');
              _pendingNames.remove(id);
            }
          });
        })
        .catchError((Object _) {
          if (!mounted) return;
          setState(() {
            for (final id in ids) {
              _names.putIfAbsent(id, () => '');
              _pendingNames.remove(id);
            }
          });
        });
  }

  String _who(ActivityEntry entry) {
    if (entry.userName.isNotEmpty) return entry.userName;
    final resolved = _names[entry.userId] ?? '';
    if (resolved.isNotEmpty) return resolved;
    return entry.userId;
  }

  String _meta(String who, String listing, String reference, String amount) {
    final parts = <String>[
      if (who.isNotEmpty) who,
      if (listing.isNotEmpty) listing,
      if (reference.isNotEmpty) reference,
      if (amount.isNotEmpty) amount,
    ];
    return parts.join(' · ');
  }
}

String _countText(int? value, bool loading) {
  if (value != null) return '$value';
  return loading ? '…' : '—';
}

String _moneyText(double? value, bool loading) {
  if (value != null) return '₱${value.toStringAsFixed(2)}';
  return loading ? '…' : '—';
}

String _formatTime(int millis) {
  if (millis <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(millis);
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final ampm = dt.hour >= 12 ? 'PM' : 'AM';
  final min = dt.minute.toString().padLeft(2, '0');
  return '${months[dt.month - 1]} ${dt.day}, ${dt.year} $hour:$min $ampm';
}

String _statusClass(String status) {
  final lower = status.toLowerCase();
  if (lower.contains('complete') ||
      lower.contains('release') ||
      lower.contains('accept') ||
      lower.contains('approv') ||
      lower.contains('success') ||
      lower.contains('fund') ||
      lower.contains('held') ||
      lower.contains('open') ||
      lower.contains('available')) {
    return 'bg-emerald-50 text-emerald-700';
  }
  if (lower.contains('pend') || lower.contains('await') || lower.contains('initiat')) {
    return 'bg-amber-50 text-amber-700';
  }
  if (lower.contains('reject') || lower.contains('declin') || lower.contains('cancel') || lower.contains('refund')) {
    return 'bg-rose-50 text-rose-700';
  }
  return 'bg-zinc-100 text-zinc-600';
}
