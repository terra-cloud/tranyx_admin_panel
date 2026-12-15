// Booking and listing amounts shown in admin.
//
// The rental transaction is the source of truth. Vehicle and property bookings
// store the fee that was applied when the booking was created (`bookingFee`,
// and on the escrow the customer and host rates). This view reads those
// fields. It never substitutes a platform-wide percentage.
//
// Legacy bookings that predate the snapshot still have the fee amount
// (`bookingFee`) and, for function-created bookings, the rates on the escrow.
// A percent is shown only when a rate was stored, or when it can be divided
// out of two stored amounts. That derived percent is labeled. A missing host
// rate stays blank.

enum BookingKind { vehicle, property, service }

enum FigureSource { recorded, derived, missing }

class BookingFinancialRow {
  final String label;
  final String value;

  const BookingFinancialRow(this.label, this.value);
}

class BookingFinancialView {
  final List<BookingFinancialRow> rows;
  final String footnote;

  const BookingFinancialView({required this.rows, required this.footnote});
}

class BookingFinancials {
  final BookingKind kind;
  final double? rentalAmount;
  final double? customerFeeRate;
  final FigureSource customerFeeRateSource;
  final double? customerFeeGross;
  final double? customerFeeNet;
  final FigureSource customerFeeSource;
  final double? discountAmount;
  final String? promoCode;
  final double? securityDeposit;
  final double? customerPaid;
  final FigureSource customerPaidSource;
  final double? hostRate;
  final FigureSource hostRateSource;
  final double? hostBase;
  final double? hostDeduction;
  final FigureSource hostDeductionSource;
  final double? hostNet;
  final FigureSource hostNetSource;
  final bool hostSettled;
  final bool hostExtended;

  const BookingFinancials({
    required this.kind,
    this.rentalAmount,
    this.customerFeeRate,
    this.customerFeeRateSource = FigureSource.missing,
    this.customerFeeGross,
    this.customerFeeNet,
    this.customerFeeSource = FigureSource.missing,
    this.discountAmount,
    this.promoCode,
    this.securityDeposit,
    this.customerPaid,
    this.customerPaidSource = FigureSource.missing,
    this.hostRate,
    this.hostRateSource = FigureSource.missing,
    this.hostBase,
    this.hostDeduction,
    this.hostDeductionSource = FigureSource.missing,
    this.hostNet,
    this.hostNetSource = FigureSource.missing,
    this.hostSettled = false,
    this.hostExtended = false,
  });

  /// [booking] is the request document. [escrow] is the matching escrow, when
  /// admin can read it. Escrow holds the rates for bookings created before
  /// those rates were copied onto the request.
  static BookingFinancials resolve({
    required Map<String, dynamic> booking,
    Map<String, dynamic>? escrow,
    required BookingKind kind,
  }) {
    if (kind == BookingKind.service) {
      return BookingFinancials(
        kind: kind,
        rentalAmount: _readNum(booking, 'proposalRate'),
      );
    }

    final rental = _first([
      _readNum(booking, 'rentalAmount'),
      _readNum(booking, 'originalCost'),
      _readNum(booking, 'baseRentAmount'),
      _readNum(escrow, 'rentalAmount'),
      _readNum(escrow, 'baseAmount'),
      if (kind == BookingKind.vehicle) _readNum(booking, 'totalCost'),
    ]);

    final netFee = _first([
      _readNum(booking, 'bookingFee'),
      _readNum(booking, 'customerPlatformFeeAmount'),
      _readNum(booking, 'customerFeeAmount'),
      _readNum(escrow, 'bookingFee'),
      _readNum(escrow, 'customerPlatformFeeAmount'),
    ]);

    final discountStored = _first([
      _readNum(booking, 'discountAmount'),
      _readNum(booking, 'promoDiscount'),
      _readNum(escrow, 'discountAmount'),
    ]);
    final grossStored = _first([
      _readNum(booking, 'customerFeeGross'),
      _readNum(escrow, 'customerFeeGross'),
    ]);
    final gross = grossStored ??
        (netFee == null ? null : roundMoney(netFee + (discountStored ?? 0)));

    final storedCustomerRate = _asRate(_first([
      _readNum(booking, 'customerFeeRate'),
      _readNum(booking, 'customerPlatformFeeRate'),
      _readNum(escrow, 'customerFeeRate'),
      _readNum(escrow, 'customerPlatformFeeRate'),
    ]));
    double? customerRate = storedCustomerRate;
    var customerRateSource = storedCustomerRate == null ? FigureSource.missing : FigureSource.recorded;
    if (customerRate == null && rental != null && rental > 0 && gross != null) {
      customerRate = gross / rental;
      customerRateSource = FigureSource.derived;
    }

    final deposit = _first([
          _readNum(booking, 'securityDepositAmount'),
          _readNum(escrow, 'securityDepositAmount'),
        ]) ??
        0;

    final paidStored = _first([
      _readNum(booking, 'customerPaid'),
      _readNum(booking, 'totalCustomerPaid'),
      _readNum(escrow, 'customerPaid'),
      _readNum(escrow, 'totalPaid'),
      if (kind == BookingKind.property) _readNum(booking, 'totalCost'),
    ]);
    double? paid = paidStored;
    var paidSource = paidStored == null ? FigureSource.missing : FigureSource.recorded;
    if (paid == null && rental != null && netFee != null) {
      paid = roundMoney(rental + netFee + deposit);
      paidSource = FigureSource.derived;
    }

    final storedHostRate = _asRate(_first([
      _readNum(booking, 'hostCommissionRate'),
      _readNum(escrow, 'hostCommissionRate'),
    ]));

    final settledDeduction = _first([
      _readNum(escrow, 'hostCommissionDeducted'),
      _readNum(booking, 'hostCommissionDeducted'),
    ]);
    final settledNet = _first([
      _readNum(escrow, 'hostPayout'),
      _readNum(booking, 'hostPayout'),
    ]);
    final settled = settledDeduction != null || settledNet != null;

    final double? hostBase;
    if (kind == BookingKind.vehicle) {
      hostBase = _first([
        _readNum(escrow, 'amount'),
        rental,
      ]);
    } else {
      hostBase = _first([
        _readNum(booking, 'baseRentAmount'),
        _readNum(escrow, 'baseRentAmount'),
        _readNum(escrow, 'baseAmount'),
        _readNum(booking, 'rentalAmount'),
        _readNum(booking, 'originalCost'),
      ]);
    }
    final extended = kind == BookingKind.vehicle &&
        rental != null &&
        hostBase != null &&
        (hostBase - rental).abs() > 0.009;

    final storedDeduction = _first([
      _readNum(booking, 'hostDeduction'),
      _readNum(escrow, 'hostDeduction'),
    ]);
    final storedNet = _first([
      _readNum(booking, 'hostNet'),
      _readNum(escrow, 'hostNet'),
    ]);

    double? hostDeduction;
    double? hostNet;
    var hostDeductionSource = FigureSource.missing;
    var hostNetSource = FigureSource.missing;

    if (settled) {
      if (settledDeduction != null) {
        hostDeduction = settledDeduction;
        hostDeductionSource = FigureSource.recorded;
      } else if (settledNet != null && hostBase != null) {
        hostDeduction = roundMoney(hostBase - settledNet);
        hostDeductionSource = FigureSource.derived;
      }
      if (settledNet != null) {
        hostNet = settledNet;
        hostNetSource = FigureSource.recorded;
      } else if (hostDeduction != null && hostBase != null) {
        hostNet = roundMoney(hostBase - hostDeduction);
        hostNetSource = FigureSource.derived;
      }
    } else if (storedHostRate != null && hostBase != null) {
      hostDeduction = roundMoney(hostBase * storedHostRate);
      hostNet = roundMoney(hostBase - hostDeduction);
      final matchesStored = storedDeduction != null &&
          (storedDeduction - hostDeduction).abs() < 0.009 &&
          (storedNet == null || (storedNet - hostNet).abs() < 0.009);
      final source = matchesStored ? FigureSource.recorded : FigureSource.derived;
      hostDeductionSource = source;
      hostNetSource = source;
    } else if (storedDeduction != null || storedNet != null) {
      hostDeduction = storedDeduction;
      hostNet = storedNet;
      hostDeductionSource = storedDeduction == null ? FigureSource.missing : FigureSource.recorded;
      hostNetSource = storedNet == null ? FigureSource.missing : FigureSource.recorded;
      if (hostDeduction != null && hostNet == null && hostBase != null) {
        hostNet = roundMoney(hostBase - hostDeduction);
        hostNetSource = FigureSource.derived;
      } else if (hostNet != null && hostDeduction == null && hostBase != null) {
        hostDeduction = roundMoney(hostBase - hostNet);
        hostDeductionSource = FigureSource.derived;
      }
    }

    double? hostRate = storedHostRate;
    var hostRateSource = storedHostRate == null ? FigureSource.missing : FigureSource.recorded;
    if (hostRate == null && hostDeduction != null && hostBase != null && hostBase > 0) {
      hostRate = hostDeduction / hostBase;
      hostRateSource = FigureSource.derived;
    }

    final promo = _readString(booking, 'promoCode') ?? _readString(booking, 'promotion') ?? _readString(escrow, 'promoCode');

    return BookingFinancials(
      kind: kind,
      rentalAmount: rental,
      customerFeeRate: customerRate,
      customerFeeRateSource: customerRateSource,
      customerFeeGross: gross,
      customerFeeNet: netFee,
      customerFeeSource: netFee == null ? FigureSource.missing : FigureSource.recorded,
      discountAmount: discountStored ?? 0,
      promoCode: promo,
      securityDeposit: deposit,
      customerPaid: paid,
      customerPaidSource: paidSource,
      hostRate: hostRate,
      hostRateSource: hostRateSource,
      hostBase: hostBase,
      hostDeduction: hostDeduction,
      hostDeductionSource: hostDeductionSource,
      hostNet: hostNet,
      hostNetSource: hostNetSource,
      hostSettled: settled,
      hostExtended: extended,
    );
  }
}

double roundMoney(double n) => (n * 100).roundToDouble() / 100.0;

String formatFeePercent(double rate) {
  final pct = rate * 100;
  if ((pct - pct.round()).abs() < 1e-6) return '${pct.round()}%';
  final tenths = (pct * 10).round() / 10;
  if ((pct - tenths).abs() < 1e-6) {
    if ((tenths - tenths.round()).abs() < 1e-6) return '${tenths.round()}%';
    return '${tenths.toStringAsFixed(1)}%';
  }
  return '${pct.toStringAsFixed(2)}%';
}

String formatPeso(double amount) {
  final negative = amount < 0;
  final text = '₱${(negative ? -amount : amount).toStringAsFixed(2)}';
  return negative ? '−$text' : text;
}

BookingFinancialView presentBookingFinancials(BookingFinancials figures) {
  if (figures.kind == BookingKind.service) {
    final amount = figures.rentalAmount;
    return BookingFinancialView(
      rows: [
        BookingFinancialRow('Bid amount', amount == null ? 'Not recorded' : formatPeso(amount)),
      ],
      footnote: 'This is a job application. Rental platform fees are not applied here.',
    );
  }

  final rows = <BookingFinancialRow>[];
  rows.add(BookingFinancialRow(
    'Rental amount',
    figures.rentalAmount == null ? 'Not recorded' : formatPeso(figures.rentalAmount!),
  ));

  final hasPromo = (figures.promoCode != null && figures.promoCode!.isNotEmpty) ||
      (figures.discountAmount != null && figures.discountAmount! > 0);
  final gross = figures.customerFeeGross;
  final net = figures.customerFeeNet;
  if (net == null && gross == null) {
    rows.add(const BookingFinancialRow('Customer booking fee', 'Not recorded'));
  } else if (hasPromo && gross != null && net != null && (gross - net).abs() > 0.009) {
    rows.add(BookingFinancialRow(
      'Customer booking fee${_rateSuffix(figures.customerFeeRate, figures.customerFeeRateSource)}',
      formatPeso(gross),
    ));
    final code = figures.promoCode;
    rows.add(BookingFinancialRow(
      code == null || code.isEmpty ? 'Promotion' : 'Promotion ($code)',
      formatPeso(-(figures.discountAmount ?? (gross - net))),
    ));
    rows.add(BookingFinancialRow('Fee collected', formatPeso(net)));
  } else {
    rows.add(BookingFinancialRow(
      'Customer booking fee${_rateSuffix(figures.customerFeeRate, figures.customerFeeRateSource)}',
      formatPeso(net ?? gross!),
    ));
  }

  if (figures.securityDeposit != null && figures.securityDeposit! > 0) {
    rows.add(BookingFinancialRow('Security deposit', formatPeso(figures.securityDeposit!)));
  }

  rows.add(BookingFinancialRow(
    'Customer paid',
    figures.customerPaid == null ? 'Not recorded' : formatPeso(figures.customerPaid!),
  ));

  if (figures.hostExtended && figures.hostBase != null) {
    rows.add(BookingFinancialRow('Rental amount at payout', formatPeso(figures.hostBase!)));
  }

  rows.add(BookingFinancialRow(
    'Host deduction${_rateSuffix(figures.hostRate, figures.hostRateSource)}',
    figures.hostDeduction == null ? 'Not recorded' : formatPeso(figures.hostDeduction!),
  ));
  rows.add(BookingFinancialRow(
    'Host net',
    figures.hostNet == null ? 'Not recorded' : formatPeso(figures.hostNet!),
  ));

  return BookingFinancialView(rows: rows, footnote: _footnote(figures));
}

/// Prices stored on the listing document. Listings do not carry a platform fee;
/// that fee is recorded on each booking.
class ListedRate {
  final String label;
  final double amount;

  const ListedRate(this.label, this.amount);
}

List<ListedRate> listedRates(Map<String, dynamic> listing) {
  final rows = <ListedRate>[];
  void add(String label, List<String> keys) {
    for (final key in keys) {
      final value = _readNum(listing, key);
      if (value != null && value > 0) {
        rows.add(ListedRate(label, value));
        return;
      }
    }
  }

  add('12-hour', ['price12h', 'halfDayRate']);
  add('Daily', ['priceDaily', 'dailyRate']);
  add('Weekly', ['priceWeekly', 'weeklyRate']);
  add('Monthly', ['priceMonthly', 'monthlyRate']);
  return rows;
}

String? listedDepositLabel(Map<String, dynamic> listing) {
  final policy = listing['securityDepositPolicy'];
  if (policy is Map) {
    final type = (policy['type'] ?? 'none').toString().toLowerCase();
    final value = policy['value'];
    if (value is num && value > 0 && type == 'fixed') {
      return 'Fixed ${formatPeso(value.toDouble())}';
    }
    if (value is num && value > 0 && type == 'percentage') {
      return '${formatFeePercent(value.toDouble() / 100)} of rent';
    }
  }
  final amount = _readNum(listing, 'securityDepositAmount');
  if (amount != null && amount > 0) return formatPeso(amount);
  return null;
}

String _rateSuffix(double? rate, FigureSource source) {
  if (rate == null || source == FigureSource.missing) return '';
  final pct = formatFeePercent(rate);
  if (source == FigureSource.derived) return ' ($pct, derived from stored amounts)';
  return ' ($pct)';
}

String _footnote(BookingFinancials figures) {
  final notes = <String>[];
  if (figures.customerFeeRateSource == FigureSource.derived) {
    notes.add(
      'The customer fee percent was calculated from the rental and fee amounts stored on this booking.',
    );
  }
  if (figures.hostDeduction == null) {
    notes.add('The host deduction was not recorded on this booking, so no host percentage is shown.');
  } else if (figures.hostSettled) {
    notes.add('The host payout is the amount settled when this booking was completed.');
  } else if (figures.hostDeductionSource == FigureSource.derived &&
      figures.hostRateSource == FigureSource.recorded) {
    notes.add(
      'The host deduction applies the commission rate recorded on this booking to the rental amount.',
    );
  } else if (figures.hostRateSource == FigureSource.derived) {
    notes.add('The host fee percent was calculated from amounts stored on this booking.');
  }
  if (figures.customerPaidSource == FigureSource.derived) {
    notes.add('Customer paid was added up from the rental, fee, and deposit stored on this booking.');
  }
  if (notes.isEmpty) {
    return 'These figures are the fees recorded on this booking. Changing the platform fee later does not change them.';
  }
  return notes.join(' ');
}

double? _readNum(Map<String, dynamic>? map, String key) {
  if (map == null || !map.containsKey(key)) return null;
  final value = map[key];
  if (value is num && value.isFinite) return value.toDouble();
  return null;
}

String? _readString(Map<String, dynamic>? map, String key) {
  if (map == null) return null;
  final value = map[key];
  if (value is String && value.trim().isNotEmpty) return value.trim();
  return null;
}

double? _first(List<double?> values) {
  for (final value in values) {
    if (value != null) return value;
  }
  return null;
}

/// Rates on the booking are fractions (0.03 = 3%). A value outside 0..1 is
/// not a rate this transaction recorded.
double? _asRate(double? value) {
  if (value == null || value.isNaN || value < 0 || value > 1) return null;
  return value;
}
