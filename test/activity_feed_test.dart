import 'package:tranyx_admin_portal/core/activity/activity_feed.dart';

/// `dart run test/activity_feed_test.dart`
void main() {
  var failed = 0;
  void check(String name, bool ok) {
    print('${ok ? 'PASS' : 'FAIL'}  $name');
    if (!ok) failed++;
  }

  final vehicle = mapActivityRecord('rental_requests', {
    'id': 'req_1',
    'status': 'Completed',
    'renteeName': 'Maya Cruz',
    'renteeId': 'user_maya',
    'hostId': 'user_host',
    'brand': 'Toyota',
    'model': 'Vios',
    'totalCost': 2500,
    'createdAt': 1000,
    'approvedAt': 2000,
    'completedAt': 4000,
  });
  final kinds = vehicle.map((entry) => entry.kind).toList();
  check(
    'a vehicle request keeps requested, accepted, and completed in time order',
    kinds.contains(activityBookingRequested) &&
        kinds.contains(activityBookingAccepted) &&
        kinds.contains(activityBookingCompleted) &&
        !kinds.contains(activityBookingDeclined) &&
        vehicle.every(
          (entry) =>
              entry.listing == 'Toyota Vios' && entry.amount == 2500 && entry.userName == 'Maya Cruz' ||
              entry.kind == activityBookingAccepted,
        ),
  );
  final accepted = vehicle.firstWhere((entry) => entry.kind == activityBookingAccepted);
  check(
    'acceptance opens the vehicle booking and names the host id for lookup',
    accepted.route == '/bookings' &&
        accepted.tab == 'vehicles' &&
        accepted.targetId == 'req_1' &&
        accepted.userId == 'user_host' &&
        accepted.status == 'Completed',
  );

  final declinedOnly = mapActivityRecord('property_requests', {
    'id': 'req_2',
    'status': 'Rejected',
    'title': 'Studio near the port',
    'renteeName': 'Luis',
    'createdAt': 500,
  });
  check(
    'a decline without rejectedAt stays on the request row instead of inventing a time',
    declinedOnly.length == 1 &&
        declinedOnly.single.kind == activityBookingRequested &&
        declinedOnly.single.status == 'Rejected',
  );

  final job = mapActivityRecord('jobs', {
    'id': 'jb1',
    'title': 'Fix the gate',
    'creatorName': 'Ana Reyes',
    'creatorId': 'emp_1',
    'status': 'Completed',
    'pricingValue': 800,
    'createdAt': 10,
    'hiredAt': 20,
    'updatedAt': 30,
    'acceptedApplicantId': 'app_9',
    'acceptedApplicantName': 'Jon',
  });
  check(
    'a completed service emits posted, accepted, and completed once each',
    job.map((entry) => entry.kind).toSet().length == 3 &&
        job.any((entry) => entry.kind == activityBookingCompleted && entry.at == 30 && entry.route == '/listings') &&
        job.any(
          (entry) => entry.kind == activityBookingAccepted && entry.route == '/bookings' && entry.targetId == 'app_9',
        ) &&
        !job.any((entry) => entry.kind == activityBookingCancelled),
  );

  final app = mapActivityRecord(
    'applications',
    {
      'id': 'nyx_1',
      'jobId': 'jb1',
      'applicantName': 'Jon',
      'proposalRate': 900,
      'createdAt': 15,
      'status': 'REJECTED_JOB_CANCELLED',
    },
    jobTitles: {'jb1': 'Fix the gate'},
  );
  check(
    'a cancelled gig does not also count each application as a decline',
    app.length == 1 &&
        app.single.kind == activityBookingRequested &&
        app.single.listing == 'Fix the gate' &&
        app.single.amount == 900,
  );

  final datedDecline = mapActivityRecord('applications', {
    'id': 'nyx_2',
    'jobId': 'jb1',
    'applicantName': 'Ria',
    'createdAt': 15,
    'status': 'rejected',
    'rejectedAt': 18,
  });
  check(
    'a rejected application with rejectedAt is its own decline',
    datedDecline.any((entry) => entry.kind == activityBookingDeclined && entry.at == 18),
  );

  final deposit = mapActivityRecord('transactions', {
    'id': 'p2p_dep_1',
    'type': 'deposit',
    'status': 'Successful',
    'amount': 100,
    'createdAt': 50,
  });
  final fundedTx = mapActivityRecord('transactions', {
    'id': 'job_escrow_jb1',
    'type': 'payment',
    'category': 'escrow_funding',
    'status': 'Successful',
    'amount': 800,
    'createdAt': 10,
    'jobId': 'jb1',
  });
  final confirmed = mapActivityRecord('transactions', {
    'id': 'bk_vehicle_req_1_hold',
    'type': 'payment',
    'category': 'rental',
    'status': 'Successful',
    'title': 'Vehicle Booking Request',
    'amount': 2500,
    'createdAt': 1000,
    'refId': 'req_1',
    'uid': 'user_maya',
  });
  final pending = mapActivityRecord('transactions', {
    'id': 'pay_pending',
    'type': 'payment',
    'status': 'Pending',
    'title': 'Property Booking Request',
    'amount': 4000,
    'createdAt': 70,
    'refId': 'req_9',
    'uid': 'user_luis',
  });
  final payout = mapActivityRecord('transactions', {
    'id': 'bk_vehicle_req_1_payout',
    'type': 'payment',
    'status': 'Completed',
    'title': 'Rental Earnings Payout',
    'amount': 2400,
    'createdAt': 4000,
    'refId': 'req_1',
  });
  check('wallet top-ups and host payouts stay out of the payment rows', deposit.isEmpty && payout.isEmpty);
  check(
    'gig escrow funding is the confirmed payment, not a second escrow-funded row',
    fundedTx.length == 1 &&
        fundedTx.single.kind == activityPaymentConfirmed &&
        fundedTx.single.feature == activityServices &&
        fundedTx.single.route == '/listings',
  );
  check(
    'a successful booking payment is confirmed and a pending one is initiated',
    confirmed.length == 1 &&
        confirmed.single.kind == activityPaymentConfirmed &&
        confirmed.single.feature == activityVehicle &&
        confirmed.single.route == '/bookings' &&
        confirmed.single.targetId == 'req_1' &&
        confirmed.single.userId == 'user_maya' &&
        pending.single.kind == activityPaymentInitiated &&
        pending.single.route == '/bookings' &&
        pending.single.tab == 'properties',
  );

  final held = mapActivityRecord('rental_escrows', {
    'id': 'req_1',
    'requestId': 'req_1',
    'status': 'Released',
    'createdAt': 1000,
    'releasedAt': 4000,
    'totalPaid': 2575,
    'hostPayout': 2400,
    'securityDepositStatus': 'Refunded',
    'renteeId': 'user_maya',
  });
  final mirror = mapActivityRecord('rental_escrows', {
    'id': 'listing_9',
    'requestId': 'req_1',
    'status': 'Released',
    'createdAt': 1000,
    'releasedAt': 4000,
    'totalPaid': 2575,
    'hostPayout': 2400,
  });
  final mergedEscrow = mergeActivities([...held, ...mirror]);
  check(
    'released escrow is funded and released once, and a deposit refund flag is not an escrow refund',
    mergedEscrow.length == 2 &&
        mergedEscrow.every((entry) => entry.reference == 'req_1') &&
        mergedEscrow.any((entry) => entry.kind == activityEscrowFunded && entry.amount == 2575) &&
        mergedEscrow.any((entry) => entry.kind == activityEscrowReleased && entry.amount == 2400) &&
        mergedEscrow.every((entry) => entry.kind != activityEscrowRefunded),
  );

  final refunded = mapActivityRecord(
    'escrow',
    {
      'id': 'jb1',
      'status': 'refunded',
      'createdAt': 10,
      'refundedAt': 40,
      'totalEscrowed': 880,
      'refundAmount': 880,
      'employerId': 'emp_1',
    },
    jobTitles: {'jb1': 'Fix the gate'},
  );
  check(
    'a refunded service escrow links back to the gig',
    refunded.any(
      (entry) =>
          entry.kind == activityEscrowRefunded &&
          entry.listing == 'Fix the gate' &&
          entry.route == '/listings' &&
          entry.amount == 880,
    ),
  );

  final feed = mergeActivities([...vehicle, ...job, ...confirmed, ...held]);
  check(
    'merged rows are newest first and unique',
    feed.map((entry) => entry.id).toSet().length == feed.length && feed.first.at >= feed.last.at,
  );
  final today = filterActivities(feed, since: 3000, feature: activityVehicle);
  check(
    'filters keep the vehicle window and drop older posts',
    today.isNotEmpty &&
        today.every((entry) => entry.feature == activityVehicle && entry.at >= 3000) &&
        today.any((entry) => entry.kind == activityBookingCompleted),
  );
  final payments = filterActivities(feed, feature: activityPayments);
  check(
    'the payments filter keeps escrow and confirmed payments for every feature',
    payments.any((entry) => entry.kind == activityEscrowReleased) &&
        payments.any((entry) => entry.kind == activityPaymentConfirmed),
  );

  final now = DateTime(2026, 12, 8, 15, 30);
  check(
    'today starts at local midnight and the other windows roll back',
    activityWindowStart('today', now) == DateTime(2026, 12, 8).millisecondsSinceEpoch &&
        activityWindowStart('7d', now) == now.subtract(const Duration(days: 7)).millisecondsSinceEpoch &&
        activityWindowStart('30d', now) == now.subtract(const Duration(days: 30)).millisecondsSinceEpoch,
  );
  check(
    'fetch limits stay inside the bounded window',
    clampActivityLimit(1) == activityFetchDefault &&
        clampActivityLimit(99) == activityFetchCap &&
        clampActivityLimit(16) == 16 &&
        activityTransactionLimit(8) == 32 &&
        activityTransactionLimit(48) == 80,
  );
  check(
    'only administrators see the feed',
    activityFeedVisibleForRole('admin') &&
        activityFeedVisibleForRole('super_admin') &&
        activityFeedVisibleForRole('SuperAdmin') &&
        !activityFeedVisibleForRole('partner') &&
        !activityFeedVisibleForRole('staff') &&
        !activityFeedVisibleForRole('agent') &&
        !activityFeedVisibleForRole(null),
  );

  if (failed > 0) {
    print('$failed check(s) failed');
    throw StateError('$failed check(s) failed');
  }
  print('activity feed checks passed');
}
