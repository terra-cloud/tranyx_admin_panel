import '../access/portal_role.dart';

/// Recent dashboard activity derived from existing Firestore records.
///
/// One record can produce several events (requested, then accepted) because
/// the platform stores those times on the same document. Event ids stay
/// stable so the same snapshot is not listed twice.

const String activityServices = 'services';
const String activityProperty = 'property';
const String activityVehicle = 'vehicle';
const String activityPayments = 'payments';

const String activityListingPosted = 'listing_posted';
const String activityBookingRequested = 'booking_requested';
const String activityBookingAccepted = 'booking_accepted';
const String activityBookingDeclined = 'booking_declined';
const String activityBookingCompleted = 'booking_completed';
const String activityBookingCancelled = 'booking_cancelled';
const String activityPaymentInitiated = 'payment_initiated';
const String activityPaymentConfirmed = 'payment_confirmed';
const String activityEscrowFunded = 'escrow_funded';
const String activityEscrowReleased = 'escrow_released';
const String activityEscrowRefunded = 'escrow_refunded';

const int activityFetchDefault = 8;
const int activityFetchCap = 48;

/// Transactions mix marketplace payments with wallet top-ups. Read a wider
/// bounded page and keep the payment rows in the mapper, using the existing
/// single-field `createdAt` index.
int activityTransactionLimit(int limit) {
  final scaled = clampActivityLimit(limit) * 4;
  if (scaled < 32) return 32;
  if (scaled > 80) return 80;
  return scaled;
}

const List<String> activityKindOrder = [
  activityListingPosted,
  activityBookingRequested,
  activityBookingAccepted,
  activityBookingDeclined,
  activityBookingCompleted,
  activityBookingCancelled,
  activityPaymentInitiated,
  activityPaymentConfirmed,
  activityEscrowFunded,
  activityEscrowReleased,
  activityEscrowRefunded,
];

/// Admins only. City partners never see this feed; their desk is area-scoped
/// elsewhere and the main dashboard is not shown to them.
bool activityFeedVisibleForRole(String? role) => portalRoleIsAdmin(role);

int clampActivityLimit(int limit) {
  if (limit < activityFetchDefault) return activityFetchDefault;
  if (limit > activityFetchCap) return activityFetchCap;
  return limit;
}

/// Start of the summary window. Today is local midnight. 7 and 30 days roll back from [now].
int activityWindowStart(String window, DateTime now) {
  if (window == '7d') return now.subtract(const Duration(days: 7)).millisecondsSinceEpoch;
  if (window == '30d') return now.subtract(const Duration(days: 30)).millisecondsSinceEpoch;
  return DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
}

String activityKindLabel(String kind) {
  switch (kind) {
    case activityListingPosted:
      return 'New listing';
    case activityBookingRequested:
      return 'Booking requested';
    case activityBookingAccepted:
      return 'Booking accepted';
    case activityBookingDeclined:
      return 'Booking declined';
    case activityBookingCompleted:
      return 'Booking completed';
    case activityBookingCancelled:
      return 'Booking cancelled';
    case activityPaymentInitiated:
      return 'Payment initiated';
    case activityPaymentConfirmed:
      return 'Payment confirmed';
    case activityEscrowFunded:
      return 'Escrow funded';
    case activityEscrowReleased:
      return 'Escrow released';
    case activityEscrowRefunded:
      return 'Escrow refunded';
    default:
      return kind;
  }
}

String activityFeatureLabel(String feature) {
  switch (feature) {
    case activityServices:
      return 'Services';
    case activityProperty:
      return 'Property Rentals';
    case activityVehicle:
      return 'Vehicle Rentals';
    case activityPayments:
      return 'Payments';
    default:
      return feature;
  }
}

class ActivityEntry {
  final String id;
  final int at;
  final String kind;
  final String feature;
  final String description;
  final String userName;
  final String userId;
  final String category;
  final String listing;
  final String reference;
  final double? amount;
  final String status;
  final String route;
  final String targetId;
  final String tab;

  const ActivityEntry({
    required this.id,
    required this.at,
    required this.kind,
    required this.feature,
    required this.description,
    required this.userName,
    required this.userId,
    required this.category,
    required this.listing,
    required this.reference,
    required this.amount,
    required this.status,
    required this.route,
    required this.targetId,
    required this.tab,
  });
}

class ActivityFeedUpdate {
  final List<ActivityEntry> entries;
  final List<String> failedSources;

  const ActivityFeedUpdate(this.entries, this.failedSources);

  static const empty = ActivityFeedUpdate([], []);
}

String activityRecordTitle(Map<String, dynamic> data) {
  final title = _text(data, ['title', 'name']);
  if (title.isNotEmpty) return title;
  final vehicle = '${_text(data, ['brand'])} ${_text(data, ['model'])}'.trim();
  if (vehicle.isNotEmpty) return vehicle;
  return '';
}

List<ActivityEntry> mapActivityRecord(
  String source,
  Map<String, dynamic> data, {
  Map<String, String> jobTitles = const {},
  Map<String, String> requestTitles = const {},
}) {
  switch (source) {
    case 'jobs':
      return _job(data);
    case 'properties':
      return _listing(data, feature: activityProperty, noun: 'property rental', tab: 'properties');
    case 'rentals':
      return _listing(data, feature: activityVehicle, noun: 'vehicle rental', tab: 'vehicles');
    case 'rental_requests':
      return _booking(data, feature: activityVehicle, tab: 'vehicles', noun: 'vehicle');
    case 'property_requests':
      return _booking(data, feature: activityProperty, tab: 'properties', noun: 'property');
    case 'applications':
      return _application(data, jobTitles);
    case 'rental_escrows':
      return _escrow(data, feature: activityVehicle, tab: 'vehicles', requestTitles: requestTitles);
    case 'property_escrows':
      return _escrow(data, feature: activityProperty, tab: 'properties', requestTitles: requestTitles);
    case 'escrow':
      return _escrow(
        data,
        feature: activityServices,
        tab: 'services',
        requestTitles: requestTitles,
        jobTitles: jobTitles,
      );
    case 'transactions':
      return _transaction(data, jobTitles: jobTitles);
    default:
      return const [];
  }
}

List<ActivityEntry> mergeActivities(List<ActivityEntry> entries) {
  final byId = <String, ActivityEntry>{};
  for (final entry in entries) {
    if (entry.id.isEmpty || entry.at <= 0) continue;
    final previous = byId[entry.id];
    byId[entry.id] = previous == null ? entry : _prefer(previous, entry);
  }
  final merged = byId.values.toList()
    ..sort((a, b) {
      final byTime = b.at.compareTo(a.at);
      if (byTime != 0) return byTime;
      return a.id.compareTo(b.id);
    });
  return merged;
}

List<ActivityEntry> filterActivities(
  List<ActivityEntry> entries, {
  String feature = 'all',
  String kind = 'all',
  int? since,
}) {
  return [
    for (final entry in entries)
      if (_featureMatches(entry, feature) &&
          (kind == 'all' || kind.isEmpty || entry.kind == kind) &&
          (since == null || entry.at >= since))
        entry,
  ];
}

bool _featureMatches(ActivityEntry entry, String feature) {
  if (feature == 'all' || feature.isEmpty) return true;
  if (feature == activityPayments) {
    return entry.kind == activityPaymentInitiated ||
        entry.kind == activityPaymentConfirmed ||
        entry.kind == activityEscrowFunded ||
        entry.kind == activityEscrowReleased ||
        entry.kind == activityEscrowRefunded;
  }
  return entry.feature == feature;
}

ActivityEntry _prefer(ActivityEntry a, ActivityEntry b) {
  return ActivityEntry(
    id: a.id,
    at: a.at >= b.at ? a.at : b.at,
    kind: a.kind,
    feature: a.feature,
    description: a.description.length >= b.description.length ? a.description : b.description,
    userName: a.userName.isNotEmpty ? a.userName : b.userName,
    userId: a.userId.isNotEmpty ? a.userId : b.userId,
    category: a.category,
    listing: a.listing.isNotEmpty ? a.listing : b.listing,
    reference: a.reference.isNotEmpty ? a.reference : b.reference,
    amount: a.amount ?? b.amount,
    status: a.status.isNotEmpty ? a.status : b.status,
    route: a.route.isNotEmpty ? a.route : b.route,
    targetId: a.targetId.isNotEmpty ? a.targetId : b.targetId,
    tab: a.tab.isNotEmpty ? a.tab : b.tab,
  );
}

List<ActivityEntry> _job(Map<String, dynamic> data) {
  final id = _docId(data);
  if (id.isEmpty) return const [];
  final status = _text(data, ['status']);
  final lower = status.toLowerCase();
  final title = activityRecordTitle(data);
  final actor = _person(data, nameKeys: ['creatorName', 'employerName', 'hostName'], idKeys: ['creatorId', 'hostId']);
  final out = <ActivityEntry>[];
  final created = _millis(data['createdAt']);
  if (created > 0) {
    out.add(
      _row(
        id: 'jobs:$id:$activityListingPosted',
        at: created,
        kind: activityListingPosted,
        feature: activityServices,
        description: 'A host published a new service.',
        actor: actor,
        listing: title,
        reference: id,
        amount: _firstMoney(data, ['pricingValue', 'price']),
        status: status.isEmpty ? 'Open' : status,
        route: '/listings',
        targetId: id,
        tab: 'services',
      ),
    );
  }
  final hired = _millis(data['hiredAt']);
  if (hired > 0) {
    final applicant = _text(data, ['acceptedApplicantName']);
    out.add(
      _row(
        id: 'jobs:$id:$activityBookingAccepted',
        at: hired,
        kind: activityBookingAccepted,
        feature: activityServices,
        description: applicant.isEmpty
            ? 'A service provider accepted a request.'
            : 'A service provider accepted $applicant.',
        actor: actor,
        listing: title,
        reference: _text(data, ['acceptedApplicantId']).isEmpty ? id : _text(data, ['acceptedApplicantId']),
        amount: _firstMoney(data, ['pricingValue', 'totalEscrowed']),
        status: status,
        route: _text(data, ['acceptedApplicantId']).isEmpty ? '/listings' : '/bookings',
        targetId: _text(data, ['acceptedApplicantId']).isEmpty ? id : _text(data, ['acceptedApplicantId']),
        tab: 'services',
      ),
    );
  }
  final completed = lower == 'completed';
  final cancelled = lower == 'cancelled' || lower == 'admin_cancelled' || lower == 'abandoned';
  if (completed) {
    final at = _firstMillis(data, ['completedAt', 'updatedAt']);
    if (at > 0) {
      out.add(
        _row(
          id: 'jobs:$id:$activityBookingCompleted',
          at: at,
          kind: activityBookingCompleted,
          feature: activityServices,
          description: 'A service was completed.',
          actor: _person(
            data,
            nameKeys: ['acceptedApplicantName', 'creatorName'],
            idKeys: ['acceptedApplicantId', 'creatorId'],
          ),
          listing: title,
          reference: id,
          amount: _firstMoney(data, ['pricingValue', 'totalEscrowed']),
          status: status,
          route: '/listings',
          targetId: id,
          tab: 'services',
        ),
      );
    }
  } else if (cancelled) {
    final at = _firstMillis(data, ['cancelledAt', 'abandonedAt', 'updatedAt']);
    if (at > 0) {
      out.add(
        _row(
          id: 'jobs:$id:$activityBookingCancelled',
          at: at,
          kind: activityBookingCancelled,
          feature: activityServices,
          description: lower == 'abandoned' ? 'A service was abandoned after inactivity.' : 'A service was cancelled.',
          actor: actor,
          listing: title,
          reference: id,
          amount: _firstMoney(data, ['pricingValue', 'totalEscrowed']),
          status: status,
          route: '/listings',
          targetId: id,
          tab: 'services',
        ),
      );
    }
  }
  return out;
}

List<ActivityEntry> _listing(
  Map<String, dynamic> data, {
  required String feature,
  required String noun,
  required String tab,
}) {
  final id = _docId(data);
  final created = _millis(data['createdAt']);
  if (id.isEmpty || created <= 0) return const [];
  final actor = _person(
    data,
    nameKeys: ['hostName', 'ownerName', 'creatorName'],
    idKeys: ['hostId', 'creatorId', 'ownerId'],
  );
  final status = _text(data, ['status']);
  return [
    _row(
      id: '$tab:$id:$activityListingPosted',
      at: created,
      kind: activityListingPosted,
      feature: feature,
      description: 'A host published a new $noun.',
      actor: actor,
      listing: activityRecordTitle(data),
      reference: id,
      amount: _firstMoney(data, ['priceDaily', 'price', 'monthlyRent', 'rentAmount', 'pricingValue']),
      status: status.isEmpty ? 'Posted' : status,
      route: '/listings',
      targetId: id,
      tab: tab,
    ),
  ];
}

List<ActivityEntry> _booking(
  Map<String, dynamic> data, {
  required String feature,
  required String tab,
  required String noun,
}) {
  final id = _docId(data);
  if (id.isEmpty) return const [];
  final source = tab == 'vehicles' ? 'rental_requests' : 'property_requests';
  final status = _text(data, ['status']);
  final listing = activityRecordTitle(data);
  final amount = _firstMoney(data, ['totalCost', 'totalCustomerPaid', 'totalPaid', 'amount']);
  final renter = _person(data, nameKeys: ['renteeName', 'renterName', 'clientName'], idKeys: ['renteeId', 'renterId']);
  final host = _person(data, nameKeys: ['hostName', 'ownerName'], idKeys: ['hostId']);
  final out = <ActivityEntry>[];

  void add(String kind, int at, String description, _Actor actor) {
    if (at <= 0) return;
    out.add(
      _row(
        id: '$source:$id:$kind',
        at: at,
        kind: kind,
        feature: feature,
        description: description,
        actor: actor,
        listing: listing,
        reference: id,
        amount: amount,
        status: status,
        route: '/bookings',
        targetId: id,
        tab: tab,
      ),
    );
  }

  add(activityBookingRequested, _millis(data['createdAt']), 'A user submitted a $noun booking request.', renter);
  add(
    activityBookingAccepted,
    _millis(data['approvedAt']),
    'A $noun owner accepted a booking.',
    host.userId.isEmpty && host.name.isEmpty ? renter : host,
  );
  if (_declined(status)) {
    add(
      activityBookingDeclined,
      _firstMillis(data, ['rejectedAt', 'declinedAt']),
      'A $noun booking request was declined.',
      host.userId.isEmpty && host.name.isEmpty ? renter : host,
    );
  }
  add(activityBookingCompleted, _millis(data['completedAt']), 'A $noun booking was completed.', renter);
  add(activityBookingCancelled, _millis(data['cancelledAt']), 'A $noun booking was cancelled.', renter);
  return out;
}

List<ActivityEntry> _application(Map<String, dynamic> data, Map<String, String> jobTitles) {
  final id = _docId(data);
  final jobId = _text(data, ['jobId']);
  if (id.isEmpty) return const [];
  final status = _text(data, ['status']);
  final listing = jobTitles[jobId] ?? (jobId.isEmpty ? '' : jobId);
  final actor = _person(data, nameKeys: ['applicantName'], idKeys: ['applicantUid', 'applicantId']);
  final amount = _firstMoney(data, ['proposalRate']);
  final out = <ActivityEntry>[];
  final created = _millis(data['createdAt']);
  if (created > 0) {
    out.add(
      _row(
        id: 'applications:$jobId:$id:$activityBookingRequested',
        at: created,
        kind: activityBookingRequested,
        feature: activityServices,
        description: 'A user submitted a service request.',
        actor: actor,
        listing: listing,
        reference: id,
        amount: amount,
        status: status.isEmpty ? 'Pending' : status,
        route: '/bookings',
        targetId: id,
        tab: 'services',
      ),
    );
  }
  if (_declined(status)) {
    final at = _firstMillis(data, ['rejectedAt', 'declinedAt', 'updatedAt']);
    if (at > 0) {
      out.add(
        _row(
          id: 'applications:$jobId:$id:$activityBookingDeclined',
          at: at,
          kind: activityBookingDeclined,
          feature: activityServices,
          description: 'A service request was declined.',
          actor: actor,
          listing: listing,
          reference: id,
          amount: amount,
          status: status,
          route: '/bookings',
          targetId: id,
          tab: 'services',
        ),
      );
    }
  }
  return out;
}

List<ActivityEntry> _escrow(
  Map<String, dynamic> data, {
  required String feature,
  required String tab,
  required Map<String, String> requestTitles,
  Map<String, String> jobTitles = const {},
}) {
  final docId = _docId(data);
  final logical = _text(data, ['requestId', 'jobId']);
  final ref = logical.isEmpty ? docId : logical;
  if (ref.isEmpty) return const [];
  final status = _text(data, ['status']);
  final lower = status.toLowerCase();
  final listing = requestTitles[ref] ?? jobTitles[ref] ?? jobTitles[docId] ?? activityRecordTitle(data);
  final amount = _firstMoney(data, ['totalPaid', 'totalEscrowed', 'amount', 'baseAmount']);
  final payer = _person(
    data,
    nameKeys: ['renteeName', 'employerName'],
    idKeys: ['renteeId', 'renterId', 'employerId', 'creatorId'],
  );
  final route = feature == activityServices ? '/listings' : '/bookings';
  final target = feature == activityServices ? (docId.isEmpty ? ref : docId) : ref;
  final out = <ActivityEntry>[];
  final created = _millis(data['createdAt']);
  if (created > 0) {
    out.add(
      _row(
        id: 'funded:$feature:$ref',
        at: created,
        kind: activityEscrowFunded,
        feature: feature,
        description: 'Escrow was funded.',
        actor: payer,
        listing: listing,
        reference: ref,
        amount: amount,
        status: status.isEmpty ? 'Held' : status,
        route: route,
        targetId: target,
        tab: tab,
      ),
    );
  }
  if (lower == 'released') {
    final at = _firstMillis(data, ['releasedAt', 'updatedAt']);
    if (at > 0) {
      out.add(
        _row(
          id: 'released:$feature:$ref',
          at: at,
          kind: activityEscrowReleased,
          feature: feature,
          description: 'Escrow was released.',
          actor: _person(data, nameKeys: ['hostName'], idKeys: ['releasedTo', 'hostId', 'workerId']),
          listing: listing,
          reference: ref,
          amount: _firstMoney(data, ['hostPayout', 'payout', 'amount']) ?? amount,
          status: status,
          route: route,
          targetId: target,
          tab: tab,
        ),
      );
    }
  } else if (lower == 'refunded') {
    final at = _firstMillis(data, ['refundedAt', 'refundClaimedAt', 'updatedAt']);
    if (at > 0) {
      out.add(
        _row(
          id: 'refunded:$feature:$ref',
          at: at,
          kind: activityEscrowRefunded,
          feature: feature,
          description: 'Escrow was refunded.',
          actor: payer,
          listing: listing,
          reference: ref,
          amount: _firstMoney(data, ['refundAmount', 'amount']) ?? amount,
          status: status,
          route: route,
          targetId: target,
          tab: tab,
        ),
      );
    }
  }
  return out;
}

List<ActivityEntry> _transaction(Map<String, dynamic> data, {required Map<String, String> jobTitles}) {
  final id = _docId(data);
  if (id.isEmpty) return const [];
  final type = _text(data, ['type']).toLowerCase();
  final category = _text(data, ['category']).toLowerCase();
  final status = _text(data, ['status']);
  final lowerStatus = status.toLowerCase();
  final title = _text(data, ['title', 'desc', 'description']);
  if (_skippedTransaction(type, category, title)) return const [];
  final kind = _pendingPayment(lowerStatus)
      ? activityPaymentInitiated
      : (_confirmedPayment(lowerStatus) ? activityPaymentConfirmed : '');
  if (kind.isEmpty) return const [];
  final at = kind == activityPaymentConfirmed
      ? _firstMillis(data, ['verifiedAt', 'updatedAt', 'createdAt'])
      : _millis(data['createdAt']);
  if (at <= 0) return const [];
  final jobId = _text(data, ['jobId']);
  final refId = _text(data, ['refId', 'requestId']);
  final feature = _transactionFeature(title, jobId, category);
  final listing = jobTitles[jobId] ?? (jobId.isNotEmpty ? jobId : title);
  final link = _transactionLink(id: id, jobId: jobId, refId: refId, title: title, feature: feature);
  return [
    _row(
      id: 'transactions:$id:$kind',
      at: at,
      kind: kind,
      feature: feature,
      description: title.isEmpty
          ? (kind == activityPaymentInitiated ? 'A payment was initiated.' : 'A payment was confirmed.')
          : title,
      actor: _person(data, nameKeys: ['userName', 'name'], idKeys: ['uid', 'userId']),
      listing: listing == title ? '' : listing,
      reference: refId.isEmpty ? id : refId,
      amount: _firstMoney(data, ['amount', 'totalPaid']),
      status: status,
      route: link.route,
      targetId: link.targetId,
      tab: link.tab,
    ),
  ];
}

bool _skippedTransaction(String type, String category, String title) {
  const skip = {
    'deposit',
    'withdraw',
    'withdrawal',
    'subscription',
    'fee_deduction',
    'rebate',
    'payout',
    'refund',
    'transfer',
  };
  if (skip.contains(type)) return true;
  if (category == 'subscription' || category == 'refund' || category == 'payout') return true;
  final lowerTitle = title.toLowerCase();
  if (lowerTitle.contains('payout') || lowerTitle.contains('escrow refund')) return true;
  return type.isNotEmpty && type != 'payment';
}

bool _pendingPayment(String status) {
  const pending = {
    'pending',
    'initiated',
    'pending_confirmation',
    'pending_verification',
    'waiting',
    'waiting_for_agent',
    'processing',
    'held',
  };
  return pending.contains(status);
}

bool _confirmedPayment(String status) {
  const done = {'successful', 'completed', 'approved', 'paid', 'confirmed', 'done'};
  return done.contains(status);
}

String _transactionFeature(String title, String jobId, String category) {
  final lower = title.toLowerCase();
  if (jobId.isNotEmpty || lower.contains('gig') || lower.contains('service') || lower.contains('job')) {
    return activityServices;
  }
  if (lower.contains('property')) return activityProperty;
  if (lower.contains('vehicle') || lower.contains('rental')) return activityVehicle;
  if (category == 'rental') return activityVehicle;
  return activityPayments;
}

({String route, String targetId, String tab}) _transactionLink({
  required String id,
  required String jobId,
  required String refId,
  required String title,
  required String feature,
}) {
  if (jobId.isNotEmpty) return (route: '/listings', targetId: jobId, tab: 'services');
  if (refId.isNotEmpty && feature == activityProperty) return (route: '/bookings', targetId: refId, tab: 'properties');
  if (refId.isNotEmpty && feature == activityVehicle) return (route: '/bookings', targetId: refId, tab: 'vehicles');
  if (refId.isNotEmpty && feature == activityServices) return (route: '/listings', targetId: refId, tab: 'services');
  return (route: '/withdrawals', targetId: id, tab: '');
}

bool _declined(String status) {
  final lower = status.toLowerCase();
  if (lower.contains('cancel')) return false;
  return lower.contains('reject') || lower.contains('declin');
}

class _Actor {
  final String name;
  final String userId;
  const _Actor(this.name, this.userId);
}

_Actor _person(Map<String, dynamic> data, {required List<String> nameKeys, required List<String> idKeys}) {
  final name = _text(data, nameKeys);
  final userId = _text(data, idKeys);
  if (name.isNotEmpty && name != userId) return _Actor(name, userId);
  return _Actor('', userId.isNotEmpty ? userId : name);
}

ActivityEntry _row({
  required String id,
  required int at,
  required String kind,
  required String feature,
  required String description,
  required _Actor actor,
  required String listing,
  required String reference,
  required double? amount,
  required String status,
  required String route,
  required String targetId,
  required String tab,
}) {
  return ActivityEntry(
    id: id,
    at: at,
    kind: kind,
    feature: feature,
    description: description,
    userName: actor.name,
    userId: actor.userId,
    category: activityFeatureLabel(feature),
    listing: listing,
    reference: reference,
    amount: amount,
    status: status,
    route: route,
    targetId: targetId,
    tab: tab,
  );
}

String _docId(Map<String, dynamic> data) => _text(data, ['id']);

String _text(Map<String, dynamic> data, List<String> keys) {
  for (final key in keys) {
    final value = data[key];
    if (value == null) continue;
    final text = value.toString().trim();
    if (text.isNotEmpty && text != 'null') return text;
  }
  return '';
}

int _millis(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

int _firstMillis(Map<String, dynamic> data, List<String> keys) {
  for (final key in keys) {
    final value = _millis(data[key]);
    if (value > 0) return value;
  }
  return 0;
}

double? _money(dynamic value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.replaceAll(RegExp(r'[^\d.-]'), ''));
  return null;
}

double? _firstMoney(Map<String, dynamic> data, List<String> keys) {
  for (final key in keys) {
    final value = _money(data[key]);
    if (value != null && value > 0) return value;
  }
  return null;
}
