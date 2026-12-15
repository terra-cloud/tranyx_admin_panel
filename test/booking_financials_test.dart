import 'package:tranyx_admin_portal/core/services/booking_financials.dart';

/// `dart run test/booking_financials_test.dart`
///
/// Display figures for a rental booking. No Firebase, Firestore, or network.
void main() {
  var failed = 0;
  void check(String name, bool ok) {
    print('${ok ? 'PASS' : 'FAIL'}  $name');
    if (!ok) failed++;
  }

  String? valueStarting(BookingFinancialView view, String label) {
    for (final row in view.rows) {
      if (row.label.startsWith(label)) return row.value;
    }
    return null;
  }

  bool noInventedTenPercent(BookingFinancialView view) {
    for (final row in view.rows) {
      if (row.label.contains('10%')) return false;
      if (row.value == '₱1000.00' || row.value == '₱9000.00') return false;
    }
    return true;
  }

  // The reported booking: ₱10,000 rental, 3% fee recorded on the booking.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.vehicle,
      booking: {
        'totalCost': 10000,
        'originalCost': 10000,
        'rentalAmount': 10000,
        'bookingFee': 300,
        'customerFeeGross': 300,
        'customerFeeRate': 0.03,
        'customerPaid': 10300,
        'hostCommissionRate': 0.03,
        'hostDeduction': 300,
        'hostNet': 9700,
      },
    ));
    check('recorded vehicle fee percent is 3%', valueStarting(view, 'Customer booking fee') == '₱300.00' && view.rows.any((row) => row.label == 'Customer booking fee (3%)'));
    check('recorded vehicle host deduction is ₱300', valueStarting(view, 'Host deduction') == '₱300.00' && view.rows.any((row) => row.label == 'Host deduction (3%)'));
    check('recorded vehicle host net is ₱9700', valueStarting(view, 'Host net') == '₱9700.00');
    check('recorded vehicle customer paid is ₱10300', valueStarting(view, 'Customer paid') == '₱10300.00');
    check('recorded vehicle rental is ₱10000', valueStarting(view, 'Rental amount') == '₱10000.00');
    check('recorded vehicle does not invent a 10% deduction', noInventedTenPercent(view));
    check('recorded vehicle footnote keeps the stored fee', view.footnote.contains('recorded on this booking'));
  }

  // Same booking as stored today: fee amount on the request, rates on the escrow.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.vehicle,
      booking: {
        'totalCost': 10000,
        'originalCost': 10000,
        'bookingFee': 300,
      },
      escrow: {
        'amount': 10000,
        'baseAmount': 10000,
        'bookingFee': 300,
        'totalPaid': 10300,
        'customerPlatformFeeRate': 0.03,
        'hostCommissionRate': 0.03,
      },
    ));
    check('legacy vehicle with escrow shows 3% and ₱300', view.rows.any((row) => row.label == 'Customer booking fee (3%)' && row.value == '₱300.00'));
    check('legacy vehicle host net is ₱9700 from the recorded rate', valueStarting(view, 'Host net') == '₱9700.00');
    check('legacy vehicle customer paid is the escrow total', valueStarting(view, 'Customer paid') == '₱10300.00');
    check('legacy vehicle with escrow does not invent 10%', noInventedTenPercent(view));
    check('legacy vehicle says the host rate was recorded', view.footnote.contains('commission rate recorded on this booking'));
  }

  // No rate and no escrow. Derive the customer percent from the stored amounts.
  // Do not invent a host percent.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.vehicle,
      booking: {
        'totalCost': 10000,
        'originalCost': 10000,
        'bookingFee': 300,
      },
    ));
    check(
      'legacy vehicle without a rate derives 3% from stored amounts',
      view.rows.any((row) => row.label.contains('3%') && row.label.contains('derived from stored amounts') && row.value == '₱300.00'),
    );
    check('legacy vehicle without a host rate leaves host deduction blank', valueStarting(view, 'Host deduction') == 'Not recorded');
    check('legacy vehicle without a host rate leaves host net blank', valueStarting(view, 'Host net') == 'Not recorded');
    check('legacy vehicle without escrow does not invent 10%', noInventedTenPercent(view));
    check('blank host deduction is labeled', view.footnote.contains('no host percentage is shown'));
  }

  // A bare total used to become total * 10%. It must not.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.vehicle,
      booking: {'totalCost': 10000},
    ));
    check('bare vehicle total does not invent a fee', valueStarting(view, 'Customer booking fee') == 'Not recorded');
    check('bare vehicle total does not invent a host net', valueStarting(view, 'Host net') == 'Not recorded');
    check('bare vehicle total does not invent 10%', noInventedTenPercent(view));
  }

  // Property host commission is whatever was stored (7% here), not the vehicle 3%.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.property,
      booking: {
        'originalCost': 10000,
        'baseRentAmount': 10000,
        'bookingFee': 300,
        'customerPlatformFeeRate': 0.03,
        'hostCommissionRate': 0.07,
        'totalCustomerPaid': 10300,
        'totalCost': 10300,
      },
    ));
    check('property customer fee stays 3%', view.rows.any((row) => row.label == 'Customer booking fee (3%)' && row.value == '₱300.00'));
    check('property host deduction uses the stored 7%', view.rows.any((row) => row.label == 'Host deduction (7%)' && row.value == '₱700.00'));
    check('property host net is ₱9300', valueStarting(view, 'Host net') == '₱9300.00');
    check('property customer paid is ₱10300', valueStarting(view, 'Customer paid') == '₱10300.00');
    check('property does not invent 10%', noInventedTenPercent(view));
  }

  // A promotion reduces the customer fee only. The host deduction stays on the rental.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.vehicle,
      booking: {
        'rentalAmount': 10000,
        'customerFeeRate': 0.03,
        'customerFeeGross': 300,
        'bookingFee': 260,
        'discountAmount': 40,
        'promoCode': 'SAVE',
        'customerPaid': 10260,
        'hostCommissionRate': 0.03,
        'hostDeduction': 300,
        'hostNet': 9700,
      },
    ));
    check('promo shows the ₱40 waiver', view.rows.any((row) => row.label == 'Promotion (SAVE)' && row.value == '−₱40.00'));
    check('promo fee collected is ₱260', valueStarting(view, 'Fee collected') == '₱260.00');
    check('promo does not reduce the host net', valueStarting(view, 'Host net') == '₱9700.00');
    check('promo customer paid is ₱10260', valueStarting(view, 'Customer paid') == '₱10260.00');
  }

  // Completion settles the extended rental. The original rental stays ₱10,000.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.vehicle,
      booking: {
        'originalCost': 10000,
        'bookingFee': 300,
        'customerFeeRate': 0.03,
        'hostCommissionRate': 0.03,
        'hostDeduction': 300,
        'hostNet': 9700,
      },
      escrow: {
        'amount': 11000,
        'totalPaid': 11300,
        'customerPlatformFeeRate': 0.03,
        'hostCommissionRate': 0.03,
        'hostCommissionDeducted': 330,
        'hostPayout': 10670,
      },
    ));
    check('completed extension keeps the original rental', valueStarting(view, 'Rental amount') == '₱10000.00');
    check('completed extension shows the payout base', valueStarting(view, 'Rental amount at payout') == '₱11000.00');
    check('completed extension host net is the settled payout', valueStarting(view, 'Host net') == '₱10670.00');
    check('completed extension host deduction is ₱330', valueStarting(view, 'Host deduction') == '₱330.00');
    check('completed extension footnote says the payout was settled', view.footnote.contains('settled when this booking was completed'));
  }

  // A job application is not a rental and does not get a rental fee.
  {
    final view = presentBookingFinancials(BookingFinancials.resolve(
      kind: BookingKind.service,
      booking: {'proposalRate': 10000, 'totalCost': 10000},
    ));
    check('service bid is the proposal', valueStarting(view, 'Bid amount') == '₱10000.00');
    check('service has no rental fee rows', view.rows.length == 1);
    check('service does not invent 10%', noInventedTenPercent(view));
  }

  // Listing prices come from the listing. A listing does not invent a fee.
  {
    final rates = listedRates({
      'priceDaily': 10000,
      'priceWeekly': 60000,
      'dailyRate': 1,
    });
    check('listing daily rate is the stored daily price', rates.any((rate) => rate.label == 'Daily' && rate.amount == 10000));
    check('listing weekly rate is stored', rates.any((rate) => rate.label == 'Weekly' && rate.amount == 60000));
    check('listing has no fee line', rates.every((rate) => !rate.label.toLowerCase().contains('fee')));
  }

  if (failed > 0) {
    print('$failed check(s) failed');
    throw StateError('$failed booking financial check(s) failed');
  }
  print('All booking financial checks passed');
}
