import 'dart:convert';
import 'dart:js_interop';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_riverpod/jaspr_riverpod.dart';
import 'package:web/web.dart' as web;

import '../core/access/partner_contract.dart';
import '../core/access/psgc_areas.dart';
import '../core/services/mailtrap_email_service.dart';
import '../core/access/portal_role.dart';
import '../core/providers/environment_provider.dart';
import '../core/services/staff_ops_service.dart';

class PartnersPage extends StatelessComponent {
  const PartnersPage({super.key});

  @override
  Component build(BuildContext context) {
    final role = context.watch(currentAdminProfileProvider).value?.role;
    if (portalRoleIsPartner(role)) return const PartnerDeskPage();
    if (portalRoleIsAdmin(role)) return const PartnerAdminPage();
    return div(classes: 'p-8 text-sm text-zinc-600', [
      Component.text('City partner tools are available to a super admin or a partner.'),
    ]);
  }
}

class PartnerAdminPage extends StatefulComponent {
  const PartnerAdminPage({super.key});

  @override
  State<PartnerAdminPage> createState() => _PartnerAdminPageState();
}

class _PartnerAdminPageState extends State<PartnerAdminPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  bool _showForm = false;
  String? _error;
  String? _notice;
  String? _editingId;
  String? _resetEmail;
  List<Map<String, dynamic>> _partners = [];

  String _email = '';
  String _password = '';
  String _confirm = '';
  String _resetPassword = '';
  String _resetConfirm = '';
  String _licenseStart = '';
  String _termMonths = '36';
  String _fee = '0';
  List<Map<String, String>> _areas = [_blankArea()];
  String? _openAreaPicker;
  Map<String, dynamic> _areaCursor = {};

  static Map<String, String> _blankArea() => {'city': '', 'municipality': '', 'province': '', 'region': ''};

  @override
  Component build(BuildContext context) {
    if (!_started) {
      _started = true;
      Future.microtask(_load);
    }
    return div(classes: 'p-4 sm:p-8 flex flex-col gap-5 max-w-5xl', [
      div(classes: 'flex flex-wrap items-end justify-between gap-3', [
        div(classes: 'flex flex-col gap-1', [
          h1(classes: 'text-lg font-black text-zinc-900', [Component.text('City partners')]),
          p(classes: 'text-xs text-zinc-500 max-w-xl', [
            Component.text(
              'Create a license and an initial password. The password is sent once to create the sign-in and is not stored or shown again. The partner must verify their email before the desk opens.',
            ),
          ]),
        ]),
        div(classes: 'flex flex-wrap gap-2', [
          button(onClick: _busy ? null : _recordAreas, classes: _secondary, [Component.text('Record areas from addresses')]),
          button(onClick: _busy ? null : () => setState(_openCreate), classes: _primary, [Component.text('Create partner')]),
        ]),
      ]),
      if (_error != null) _banner(_error!, danger: true),
      if (_notice != null) _banner(_notice!, danger: false),
      if (_loading)
        p(classes: 'text-xs font-semibold text-zinc-400', [Component.text('Loading city partners...')])
      else ...[
        if (_showForm) _form(),
        if (_partners.isEmpty)
          p(classes: 'text-xs text-zinc-500', [Component.text('No partners on this environment yet.')])
        else
          div(classes: 'flex flex-col gap-3', _partners.map(_card).toList()),
      ],
    ]);
  }

  void _openCreate() {
    _editingId = null;
    _email = '';
    _password = '';
    _confirm = '';
    _licenseStart = '';
    _termMonths = '36';
    _fee = '0';
    _areas = [_blankArea()];
    _showForm = true;
    _error = null;
  }

  void _openEdit(Map<String, dynamic> row) {
    _editingId = '${row['partnerId'] ?? ''}';
    _fee = '${row['licenseFeePaid'] ?? 0}';
    _termMonths = '${row['termMonths'] ?? 36}';
    final start = row['licenseStart'];
    _licenseStart = start is num && start > 0 ? _dateInput(start.toInt()) : '';
    final areas = row['areas'];
    _areas = areas is List && areas.isNotEmpty
        ? areas.whereType<Map>().map((area) => {
            'city': '${area['city'] ?? ''}',
            'municipality': '${area['municipality'] ?? ''}',
            'province': '${area['province'] ?? ''}',
            'region': '${area['region'] ?? ''}',
          }).toList()
        : [_blankArea()];
    _showForm = true;
    _error = null;
  }

  Component _form() {
    final editing = _editingId != null;
    return div(classes: 'bg-white border border-zinc-200 rounded-2xl p-4 flex flex-col gap-3', [
      h2(classes: 'text-sm font-black', [Component.text(editing ? 'Edit ${_editingId!}' : 'New partner')]),
      if (!editing) ...[
        _field(
          'Email',
          _email,
          (value) => setState(() => _email = value),
          type: 'email',
          name: 'partner-new-account',
          autocomplete: 'off',
        ),
        _field(
          'Initial password',
          _password,
          (value) => setState(() => _password = value),
          type: 'password',
          name: 'partner-new-password',
          autocomplete: 'new-password',
        ),
        _field(
          'Confirm password',
          _confirm,
          (value) => setState(() => _confirm = value),
          type: 'password',
          name: 'partner-new-password-confirm',
          autocomplete: 'new-password',
        ),
      ],
      _field('License start', _licenseStart, (value) => setState(() => _licenseStart = value), type: 'date'),
      div(classes: 'grid gap-3 sm:grid-cols-2', [
        _field('Term months', _termMonths, (value) => setState(() => _termMonths = value), type: 'number'),
        _field('License fee paid', _fee, (value) => setState(() => _fee = value), type: 'number'),
      ]),
      p(classes: 'text-[11px] text-zinc-500', [
        Component.text('Pick a province, then a city or municipality. The area key is province plus that place, for example samar-calbayog-city, so San Jose in two provinces stays separate. PSGC $psgcVersion as of $psgcAsOf. Default term is 36 months. Revenue split is partner 30% (3000 bps) and Tranyx 70% (7000 bps).'),
      ]),
      ..._areas.asMap().entries.map((entry) => _areaRow(entry.key, entry.value)),
      div(classes: 'flex flex-wrap gap-2', [
        if (_areas.length < 10)
          button(classes: _secondary, onClick: () => setState(() => _areas = [..._areas, _blankArea()]), [Component.text('Add area')]),
        button(classes: _primary, onClick: _busy ? null : _save, [Component.text(_busy ? 'Saving...' : 'Save license')]),
        button(classes: _secondary, onClick: () => setState(() => _showForm = false), [Component.text('Close')]),
      ]),
    ]);
  }

  Component _areaRow(int index, Map<String, String> area) {
    final label = (area['municipality'] ?? '').trim().isNotEmpty ? area['municipality']! : (area['city'] ?? '');
    final province = area['province'] ?? '';
    final region = (area['region'] ?? '').trim();
    final slug = province.isEmpty || label.isEmpty ? '' : psgcAreaKey(province, label);
    final known = label.isEmpty || province.isEmpty || psgcPlacesIn(province).any((place) => place.label == label);
    return div(classes: 'flex flex-col gap-2 border border-zinc-100 rounded-xl p-3', [
      div(classes: 'grid gap-2 sm:grid-cols-2', [
        _areaSearch(
          index: index,
          kind: 'province',
          caption: 'Province',
          selected: province,
          options: _areaOptions(index, 'province'),
          onPick: (value) => _pickProvince(index, value),
        ),
        _areaSearch(
          index: index,
          kind: 'place',
          caption: 'City or municipality',
          selected: label,
          options: province.isEmpty ? const [] : _areaOptions(index, 'place'),
          onPick: (value) => _pickPlace(index, value),
        ),
      ]),
      div(classes: 'flex flex-wrap items-center justify-between gap-2', [
        span(classes: 'text-[11px] text-zinc-500', [
          Component.text(
            slug.isEmpty
                ? 'Pick a province, then search the city or municipality. Slug appears after that.'
                : 'City code $slug${region.isEmpty ? '' : ' · $region'}'
                    '${known ? '' : ' · Pick this place again from the list so the key matches listings.'}',
          ),
        ]),
        if (_areas.length > 1)
          button(classes: _secondary, onClick: () => setState(() => _areas = [..._areas]..removeAt(index)), [Component.text('Remove area')]),
      ]),
    ]);
  }

  List<String> _areaOptions(int index, String kind) {
    final key = '$index:$kind';
    final query = (_openAreaPicker == key ? (_areas[index]['query'] ?? '') : '').trim().toLowerCase();
    final source = kind == 'province'
        ? psgcProvinces
        : psgcPlacesIn(_areas[index]['province'] ?? '').map((place) => place.label);
    final matches = <String>[];
    for (final name in source) {
      if (query.isEmpty || name.toLowerCase().contains(query)) matches.add(name);
      if (matches.length == 20) break;
    }
    return matches;
  }

  void _pickProvince(int index, String province) {
    setState(() {
      _areas[index]['province'] = province;
      _areas[index]['region'] = '';
      _areas[index]['city'] = '';
      _areas[index]['municipality'] = '';
      _areas[index]['query'] = '';
      _openAreaPicker = null;
      final sample = psgcPlacesIn(province);
      if (sample.isNotEmpty) _areas[index]['region'] = sample.first.region;
    });
  }

  void _pickPlace(int index, String label) {
    final province = _areas[index]['province'] ?? '';
    PsgcPlace? place;
    for (final candidate in psgcPlacesIn(province)) {
      if (candidate.label == label) {
        place = candidate;
        break;
      }
    }
    if (place == null) return;
    setState(() {
      _areas[index]['city'] = place!.label;
      _areas[index]['municipality'] = '';
      _areas[index]['province'] = place.province;
      _areas[index]['region'] = place.region;
      _areas[index]['query'] = '';
      _openAreaPicker = null;
    });
  }

  Component _areaSearch({
    required int index,
    required String kind,
    required String caption,
    required String selected,
    required List<String> options,
    required void Function(String value) onPick,
  }) {
    final key = '$index:$kind';
    final open = _openAreaPicker == key;
    final shown = open ? (_areas[index]['query'] ?? '') : selected;
    return div(classes: 'relative flex flex-col gap-1', [
      label(classes: 'text-[10px] font-bold uppercase tracking-wider text-zinc-400', [Component.text(caption)]),
      input(
        value: shown,
        classes: 'bg-white border border-zinc-200 rounded-xl px-3 py-2 text-xs text-zinc-800 normal-case font-medium',
        attributes: {
          'type': 'text',
          'name': 'partner-area-$kind-$index',
          'autocomplete': 'off',
          'placeholder': kind == 'province' ? 'Search provinces' : 'Search cities and municipalities',
        },
        events: {
          'focus': (event) {
            setState(() {
              _openAreaPicker = key;
              _areas[index]['query'] = '';
            });
          },
        },
        onInput: (dynamic next) {
          setState(() {
            _openAreaPicker = key;
            _areas[index]['query'] = (next as String?) ?? '';
          });
        },
      ),
      if (open)
        div(classes: 'absolute z-20 top-full mt-1 w-full max-h-48 overflow-y-auto bg-white border border-zinc-200 rounded-xl shadow-lg', [
          if (options.isEmpty)
            div(classes: 'px-3 py-2 text-[11px] text-zinc-400', [Component.text('No matches')])
          else
            for (final name in options)
              button(
                classes: 'block w-full text-left px-3 py-2 text-xs text-zinc-800 hover:bg-zinc-50 border-0 bg-transparent cursor-pointer',
                events: {
                  'mousedown': (event) {
                    event.preventDefault();
                    onPick(name);
                  },
                },
                [Component.text(name)],
              ),
        ]),
    ]);
  }

  Component _card(Map<String, dynamic> row) {
    final id = '${row['partnerId'] ?? ''}';
    return article(classes: 'bg-white border border-zinc-200 rounded-2xl p-4 flex flex-col gap-2', [
      div(classes: 'flex flex-wrap justify-between gap-2', [
        div(classes: 'flex flex-col', [
          h3(classes: 'text-sm font-black', [Component.text('${row['email'] ?? id}')]),
          span(classes: 'text-[11px] text-zinc-500', [
            Component.text('$id · ${row['status'] ?? 'unknown'} · ${_areaText(row['areas'])}'),
          ]),
        ]),
        span(classes: 'text-[11px] font-bold ${row['emailVerified'] == true ? 'text-emerald-700' : 'text-amber-700'}', [
          Component.text(row['emailVerified'] == true ? 'Verified' : 'Unverified'),
        ]),
        span(classes: 'text-[11px] text-zinc-500', [
          Component.text('Starts ${_when(row['licenseStart'])} · ${row['termMonths'] ?? 36} months · renews ${_when(row['renewalDate'])} · fee ${_money(row['licenseFeePaid'])}'),
        ]),
      ]),
      div(classes: 'flex flex-wrap gap-2', [
        button(classes: _secondary, onClick: _busy ? null : () => setState(() => _openEdit(row)), [Component.text('Edit')]),
        button(classes: _secondary, onClick: _busy ? null : () => _status('suspend', id), [Component.text('Suspend')]),
        button(classes: _secondary, onClick: _busy ? null : () => _status('deactivate', id), [Component.text('Deactivate')]),
        button(classes: _secondary, onClick: _busy ? null : () => _status('reinstate', id), [Component.text('Reinstate')]),
        button(classes: _secondary, onClick: _busy ? null : () => _resendVerification('${row['email'] ?? ''}'), [Component.text('Resend verification email')]),
        button(classes: _secondary, onClick: () => setState(() => _resetEmail = _resetEmail == id ? null : id), [Component.text('Reset password')]),
      ]),
      if (_resetEmail == id)
        div(classes: 'grid gap-2 sm:grid-cols-2', [
          _field(
            'New password',
            _resetPassword,
            (value) => setState(() => _resetPassword = value),
            type: 'password',
            name: 'partner-reset-password',
            autocomplete: 'new-password',
          ),
          _field(
            'Confirm new password',
            _resetConfirm,
            (value) => setState(() => _resetConfirm = value),
            type: 'password',
            name: 'partner-reset-password-confirm',
            autocomplete: 'new-password',
          ),
          button(classes: _primary, onClick: _busy ? null : () => _resetPartnerPassword('${row['email'] ?? ''}'), [Component.text('Save password')]),
        ]),
    ]);
  }

  Future<void> _load() => _run(() async {
        final result = await _call(partnerAdminCallable, partnerAccountsData());
        _partners = _rows(result['partners']);
        _loading = false;
      });

  Future<void> _recordAreas() => _run(() async {
        final result = await _call(
          partnerAdminCallable,
          partnerBackfillAreasData(
            jobsAfter: _areaCursor['jobsAfter']?.toString(),
            rentalsAfter: _areaCursor['rentalsAfter']?.toString(),
            propertiesAfter: _areaCursor['propertiesAfter']?.toString(),
          ),
        );
        final next = result['next'];
        _areaCursor = next is Map ? Map<String, dynamic>.from(next) : {};
        final more = _areaCursor.isNotEmpty ? ' Run it again to scan the next batch.' : '';
        _notice = 'Scanned ${result['scanned'] ?? 0} records and restamped ${result['stampedCount'] ?? 0} onto province-place keys. '
            '${result['unmappedCount'] ?? 0} stayed unmapped (no city, coordinates only, or a name used in more than one province).$more';
      });

  Future<void> _save() => _run(() async {
        final caller = context.read(adminAuthProvider).currentUser?.email ?? '';
        final start = _licenseStart.trim().isEmpty ? null : DateTime.tryParse(_licenseStart)?.millisecondsSinceEpoch;
        if (_editingId == null && _password != _confirm) {
          throw const StaffOpsException('invalid-argument', 'The password and confirmation do not match.');
        }
        final data = _editingId == null
            ? partnerCreateData(
                callerEmail: caller,
                email: _email,
                password: _password,
                areas: _areas,
                licenseStart: start,
                termMonths: int.tryParse(_termMonths) ?? 36,
                licenseFeePaid: num.tryParse(_fee) ?? 0,
              )
            : partnerUpdateData(
                partnerId: _editingId!,
                areas: _areas,
                licenseStart: start,
                termMonths: int.tryParse(_termMonths),
                licenseFeePaid: num.tryParse(_fee),
              );
        final saved = await _call(partnerAdminCallable, data);
        _password = '';
        _confirm = '';
        _showForm = false;
        _notice = _editingId == null
            ? 'Partner ${saved['email'] ?? ''} can sign in and must verify their email. The password was not stored.'
            : 'License update requested.';
        final result = await _call(partnerAdminCallable, partnerAccountsData());
        _partners = _rows(result['partners']);
        _loading = false;
      });

  Future<void> _resendVerification(String email) => _run(() async {
        final result = await _call(partnerAdminCallable, partnerResendVerificationData(email: email));
        final link = result['verificationLink']?.toString() ?? '';
        var sent = false;
        if (link.isNotEmpty) {
          sent = await MailtrapEmailService.sendEmail(
            recipientEmail: email,
            subject: 'Verify your Tranyx admin email',
            textContent: 'Open this link to verify your email, then sign in: $link',
            htmlContent: '<p>Verify your email to open the city partner desk.</p><p><a href="$link">Verify email</a></p>',
          );
        }
        _notice = sent
            ? 'Verification email sent to $email.'
            : 'The portal mailer is not configured. After signing in, the partner can resend from the verify screen.';
      });

  Future<void> _resetPartnerPassword(String email) => _run(() async {
        if (_resetPassword != _resetConfirm) {
          throw const StaffOpsException('invalid-argument', 'The password and confirmation do not match.');
        }
        await _call(partnerAdminCallable, partnerSetPasswordData(email: email, password: _resetPassword));
        _resetPassword = '';
        _resetConfirm = '';
        _resetEmail = null;
        _notice = 'Password updated for $email. It was not stored or shown.';
      });

  Future<void> _status(String action, String partnerId) => _run(() async {
        await _call(partnerAdminCallable, partnerStatusData(action: action, partnerId: partnerId));
        _notice = '$action requested for $partnerId.';
        final result = await _call(partnerAdminCallable, partnerAccountsData());
        _partners = _rows(result['partners']);
        _loading = false;
      });

  Future<void> _run(Future<void> Function() body) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await body();
      if (mounted) setState(() => _busy = false);
    } on StaffOpsException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _loading = false;
        _error = partnerFacingError(error);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> data) async {
    final app = await context.read(firebaseAppProvider.future);
    return callWorkspaceCallable(app, name, data);
  }
}

class PartnerDeskPage extends StatefulComponent {
  const PartnerDeskPage({super.key});

  @override
  State<PartnerDeskPage> createState() => _PartnerDeskPageState();
}

class _PartnerDeskPageState extends State<PartnerDeskPage> {
  bool _started = false;
  bool _loading = true;
  bool _busy = false;
  bool _mfaHardStop = false;
  String? _error;
  String _kind = 'overview';
  String _areaKey = '';
  String _barangayCode = '';
  List<Map<String, String>> _barangays = [];
  String _flagReason = '';
  Map<String, dynamic> _profile = {};
  List<Map<String, dynamic>> _records = [];
  String _shareTotal = '';

  static const _lists = {
    'revenue': 'Your share (30%)',
    'hosts': 'Hosts',
    'renters': 'Renters',
    'rentals': 'Vehicle listings',
    'properties': 'Property listings',
    'providers': 'Service providers',
    'jobs': 'Jobs',
    'bookings': 'Bookings',
    'tickets': 'Support tickets',
  };

  @override
  Component build(BuildContext context) {
    if (!_started) {
      _started = true;
      Future.microtask(_loadProfile);
    }
    if (_mfaHardStop) {
      return div(classes: 'p-8 max-w-xl flex flex-col gap-3', [
        h1(classes: 'text-lg font-black', [Component.text('Enable 2FA')]),
        p(classes: 'text-sm text-zinc-700', [Component.text(_error ?? 'Enable 2FA before opening this area.')]),
      ]);
    }
    final cities = _deskCities();
    final showBarangay = _kind == 'jobs' || _kind == 'rentals' || _kind == 'properties' || _kind == 'bookings';
    final visible = _barangayCode.isEmpty
        ? _records
        : _records.where((row) => '${row['barangayCode'] ?? ''}' == _barangayCode).toList();
    return div(classes: 'p-4 sm:p-8 flex flex-col gap-4 max-w-5xl', [
      h1(classes: 'text-lg font-black text-zinc-900', [Component.text('Your area')]),
      if (_profile['mfaEnrolled'] != true)
        _banner(
          'Enable 2FA. This desk is open before Identity Platform MFA is enforced. Zeus still needs to turn on TOTP or phone for this project and enroll this partner. Direct area reads stay denied until that second factor is on the token.',
          danger: true,
        ),
      if (_error != null) _banner(_error!, danger: true),
      if (_loading)
        p(classes: 'text-xs font-semibold text-zinc-400', [Component.text('Loading your area...')])
      else
        div(classes: 'bg-white border border-zinc-200 rounded-2xl p-4 text-xs text-zinc-600', [
          Component.text(
            '${_profile['status'] ?? ''} · ${_areaText(_profile['areas'])} · renews ${_when(_profile['renewalDate'])} · fee ${_money(_profile['licenseFeePaid'])}',
          ),
        ]),
      div(classes: 'flex flex-wrap gap-2', [
        _tab('Overview', 'overview'),
        for (final entry in _lists.entries) _tab(entry.value, entry.key),
      ]),
      if (cities.isNotEmpty && _kind != 'overview' && _kind != 'revenue')
        div(classes: 'flex flex-wrap gap-2', [
          for (final city in cities)
            button(
              classes: city.code == _areaKey ? _primary : _secondary,
              onClick: () {
                setState(() {
                  _areaKey = city.code;
                  _barangayCode = '';
                  _barangays = [];
                });
                _loadBarangays(city.code);
              },
              [Component.text(city.label)],
            ),
          button(classes: _primary, onClick: _busy ? null : _loadList, [Component.text('Load')]),
        ]),
      if (showBarangay && _barangays.isNotEmpty)
        select(
          classes: 'max-w-xs px-3 py-2 rounded-xl border border-zinc-200 text-xs',
          onChange: (value) => setState(() => _barangayCode = value.isEmpty ? '' : value.first),
          [
            option(value: '', selected: _barangayCode.isEmpty, [Component.text('All barangays')]),
            for (final row in _barangays)
              option(
                value: row['c'] ?? '',
                selected: _barangayCode == row['c'],
                [Component.text(row['n'] ?? '')],
              ),
          ],
        ),
      if (reviewKindForDirectory(_kind).isNotEmpty)
        _field('Flag reason', _flagReason, (value) => setState(() => _flagReason = value), placeholder: 'Required to flag'),
      if (_kind == 'revenue' && _shareTotal.isNotEmpty)
        p(classes: 'text-sm font-black text-zinc-900', [Component.text('Your share $_shareTotal')]),
      if (_kind != 'overview' && visible.isEmpty && !_loading)
        p(classes: 'text-xs text-zinc-500', [
          Component.text(
            _kind == 'jobs' || _kind == 'rentals' || _kind == 'properties' || _kind == 'bookings'
                ? 'Nothing in this area. A listing is included only when its address names this city. Coordinates alone stay out of every partner area.'
                : 'No rows in this area.',
          ),
        ])
      else if (_kind != 'overview')
        div(classes: 'flex flex-col gap-2', visible.map(_record).toList()),
    ]);
  }

  Component _record(Map<String, dynamic> row) {
    final id = '${row['uid'] ?? row['id'] ?? ''}';
    final title = '${row['displayName'] ?? row['title'] ?? row['subject'] ?? id}';
    final review = row['partnerReview'];
    final reviewText = review is Map ? '${review['status'] ?? ''}' : '';
    final kind = reviewKindForDirectory(_kind);
    return article(classes: 'bg-white border border-zinc-200 rounded-2xl p-3 flex flex-col gap-2', [
      div(classes: 'flex flex-wrap justify-between gap-2', [
        span(classes: 'text-xs font-black', [Component.text(title)]),
        span(classes: 'text-[11px] text-zinc-500', [
          Component.text('${row['status'] ?? ''} ${row['areaKey'] ?? _areaKey} $reviewText'),
        ]),
      ]),
      if (kind.isNotEmpty)
        div(classes: 'flex flex-wrap gap-2', [
          button(classes: _secondary, onClick: _busy ? null : () => _review(kind, id, 'approved'), [Component.text('Approve')]),
          button(classes: _secondary, onClick: _busy ? null : () => _review(kind, id, 'verified'), [Component.text('Verify')]),
          button(classes: _secondary, onClick: _busy ? null : () => _review(kind, id, 'flagged'), [Component.text('Flag')]),
        ]),
    ]);
  }

  Component _tab(String label, String id) {
    return button(
      classes: _kind == id ? _primary : _secondary,
      onClick: () {
        setState(() {
          _kind = id;
          _records = [];
          _error = null;
        });
        if (id != 'overview') Future.microtask(_loadList);
      },
      [Component.text(label)],
    );
  }

  List<({String code, String label})> _deskCities() {
    final areas = _profile['areas'];
    final out = <({String code, String label})>[];
    final seen = <String>{};
    if (areas is! List) return out;
    for (final area in areas) {
      if (area is! Map) continue;
      final raw = '${area['cityCode'] ?? area['areaKey'] ?? ''}'.trim();
      final code = RegExp(r'^\d{9,10}$').hasMatch(raw) ? raw : psgcCityCodeForLegacy(psgcSpellSlug(raw));
      if (code.isEmpty || !seen.add(code)) continue;
      final label = '${area['city'] ?? area['municipality'] ?? code}'.trim();
      out.add((code: code, label: label.isEmpty ? code : label));
    }
    return out;
  }

  Future<void> _loadBarangays(String cityCode) async {
    if (!RegExp(r'^\d{9,10}$').hasMatch(cityCode)) return;
    try {
      final resp = await web.window.fetch('/psgc/b/$cityCode.json'.toJS).toDart;
      if (resp.status != 200) return;
      final decoded = jsonDecode((await resp.text().toDart).toDart);
      final rows = <Map<String, String>>[];
      if (decoded is List) {
        for (final item in decoded) {
          if (item is! Map) continue;
          final code = '${item['c'] ?? ''}'.trim();
          final name = '${item['n'] ?? ''}'.trim();
          if (code.isEmpty || name.isEmpty) continue;
          rows.add({'c': code, 'n': name});
        }
      }
      if (!mounted || _areaKey != cityCode) return;
      setState(() => _barangays = rows);
    } catch (_) {}
  }

  Future<void> _loadProfile() => _run(() async {
        _profile = await _call(partnerDeskCallable, partnerProfileData());
        if (_areaKey.isEmpty) {
          final cities = _deskCities();
          if (cities.isNotEmpty) _areaKey = cities.first.code;
        }
        _loading = false;
        if (_areaKey.isNotEmpty) await _loadBarangays(_areaKey);
      });

  Future<void> _loadList() => _run(() async {
        if (_kind == 'revenue') {
          final result = await _call(partnerDeskCallable, partnerRevenueData());
          _shareTotal = _money(result['partnerShare']);
          _records = _rows(result['lines']);
          return;
        }
        final result = await _call(partnerDeskCallable, partnerDirectoryData(areaKey: _areaKey, kind: _kind));
        _records = _rows(result['records']);
      });

  Future<void> _review(String kind, String id, String decision) => _run(() async {
        await _call(
          partnerDeskCallable,
          partnerReviewData(kind: kind, id: id, decision: decision, reason: _flagReason),
        );
        await _loadList();
      });

  Future<void> _run(Future<void> Function() body) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await body();
      if (mounted) setState(() => _busy = false);
    } on StaffOpsException catch (error) {
      if (!mounted) return;
      final hard = error.detailCode == 'MFA_REQUIRED';
      setState(() {
        _busy = false;
        _loading = false;
        _error = partnerFacingError(error);
        _mfaHardStop = hard;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<Map<String, dynamic>> _call(String name, Map<String, dynamic> data) async {
    final app = await context.read(firebaseAppProvider.future);
    return callWorkspaceCallable(app, name, data);
  }
}

List<Map<String, dynamic>> _rows(dynamic raw) {
  if (raw is! List) return [];
  return raw.whereType<Map>().map((row) => row.cast<String, dynamic>()).toList();
}

Component _field(
  String caption,
  String value,
  void Function(String value) onValue, {
  String type = 'text',
  String? placeholder,
  String? name,
  String? autocomplete,
}) {
  return label(classes: 'flex flex-col gap-1 text-[10px] font-bold uppercase tracking-wider text-zinc-400', [
    Component.text(caption),
    input(
      value: value,
      classes: 'bg-white border border-zinc-200 rounded-xl px-3 py-2 text-xs text-zinc-800 normal-case font-medium',
      attributes: {
        'type': type,
        'placeholder': ?placeholder,
        'name': ?name,
        'autocomplete': ?autocomplete,
      },
      onInput: (dynamic next) => onValue((next as String?) ?? ''),
    ),
  ]);
}

Component _banner(String text, {required bool danger}) {
  return div(
    classes: 'rounded-2xl px-4 py-3 text-xs font-semibold ${danger ? 'bg-rose-50 text-rose-700 border border-rose-200' : 'bg-emerald-50 text-emerald-800 border border-emerald-200'}',
    [Component.text(text)],
  );
}

String _money(dynamic value) {
  final number = value is num ? value.toDouble() : double.tryParse('$value') ?? 0;
  return number.toStringAsFixed(2);
}

String _when(dynamic value) {
  final ms = value is num ? value.toInt() : int.tryParse('$value') ?? 0;
  if (ms <= 0) return 'unset';
  final date = DateTime.fromMillisecondsSinceEpoch(ms);
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}

String _dateInput(int ms) {
  final date = DateTime.fromMillisecondsSinceEpoch(ms);
  final month = date.month.toString().padLeft(2, '0');
  final day = date.day.toString().padLeft(2, '0');
  return '${date.year}-$month-$day';
}

String _areaText(dynamic areas) {
  if (areas is! List || areas.isEmpty) return 'No area';
  return areas.map((area) {
    if (area is Map) return '${area['municipality'] ?? area['city'] ?? area['areaKey'] ?? ''}'.trim();
    return '$area';
  }).where((text) => text.isNotEmpty).join(', ');
}

class VerifyEmailPage extends StatefulComponent {
  const VerifyEmailPage({super.key});

  @override
  State<VerifyEmailPage> createState() => _VerifyEmailPageState();
}

class _VerifyEmailPageState extends State<VerifyEmailPage> {
  bool _started = false;
  bool _busy = false;
  String? _message;
  String? _error;

  @override
  Component build(BuildContext context) {
    if (!_started) {
      _started = true;
      Future.microtask(() => _send(automatic: true));
    }
    return div(classes: 'min-h-screen flex items-center justify-center p-6 bg-[#eff2f0]', [
      div(classes: 'max-w-md w-full bg-white border border-zinc-200 rounded-3xl p-6 flex flex-col gap-3', [
        h1(classes: 'text-lg font-black text-zinc-900', [Component.text('Verify your email')]),
        p(classes: 'text-xs text-zinc-600', [
          Component.text('The city partner desk stays closed until this sign-in email is verified. No other admin pages are available.'),
        ]),
        if (_error != null) p(classes: 'text-xs font-semibold text-rose-600', [Component.text(_error!)]),
        if (_message != null) p(classes: 'text-xs font-semibold text-emerald-700', [Component.text(_message!)]),
        button(classes: _primary, onClick: _busy ? null : () => _send(), [Component.text('Resend verification email')]),
        button(classes: _secondary, onClick: _busy ? null : _refresh, [Component.text("I've verified, refresh")]),
        button(
          classes: _secondary,
          onClick: () => context.read(adminAuthProvider).signOut(),
          [Component.text('Sign out')],
        ),
      ]),
    ]);
  }

  Future<void> _send({bool automatic = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read(adminAuthProvider).currentUser?.sendEmailVerification();
      if (mounted) {
        setState(() => _message = automatic ? 'A verification email is on its way.' : 'Verification email sent.');
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not send the verification email.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final user = context.read(adminAuthProvider).currentUser;
      await user?.reload();
      await user?.getIdToken(true);
      if (user?.emailVerified == true) {
        final app = await context.read(firebaseAppProvider.future);
        final envUser = FirebaseAuth.instanceFor(app: app).currentUser;
        if (envUser != null) {
          try {
            await callWorkspaceCallable(app, partnerDeskCallable, partnerSyncVerificationData());
            await envUser.getIdToken(true);
          } catch (_) {}
        }
        if (mounted) setState(() => _message = 'Email verified.');
      } else if (mounted) {
        setState(() => _error = 'This sign-in is still unverified.');
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not refresh the sign-in.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

const String _primary = 'px-3 py-2 rounded-full bg-black text-white text-[11px] font-extrabold cursor-pointer border-0 disabled:opacity-40';
const String _secondary = 'px-3 py-2 rounded-full border border-zinc-200 bg-white text-zinc-800 text-[11px] font-extrabold cursor-pointer';
