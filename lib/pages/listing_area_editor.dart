import 'dart:convert';
import 'dart:js_interop';

import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_riverpod/jaspr_riverpod.dart';
import 'package:web/web.dart' as web;

import '../core/access/psgc_areas.dart';
import '../core/providers/environment_provider.dart';

/// Province, city, and barangay for a listing. Writes codes only, never the street or pin.
class ListingAreaEditor extends StatefulComponent {
  final String collection;
  final String id;
  final Map<String, dynamic> raw;

  const ListingAreaEditor({required this.collection, required this.id, required this.raw, super.key});

  @override
  State<ListingAreaEditor> createState() => _ListingAreaEditorState();
}

class _ListingAreaEditorState extends State<ListingAreaEditor> {
  String _province = '';
  String _city = '';
  String _barangay = '';
  List<Map<String, String>> _barangays = [];
  String _message = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final code = '${component.raw['cityCode'] ?? component.raw['areaKey'] ?? ''}'.trim();
    if (RegExp(r'^\d{9,10}$').hasMatch(code)) {
      for (final province in psgcProvinces) {
        for (final place in psgcPlacesIn(province)) {
          if (psgcAreaKey(province, place.label) != code) continue;
          _province = province;
          _city = place.label;
          break;
        }
        if (_city.isNotEmpty) break;
      }
      _barangay = '${component.raw['barangayCode'] ?? ''}'.trim();
      Future.microtask(() => _loadBarangays(code));
    }
  }

  Future<void> _loadBarangays(String cityCode) async {
    if (!RegExp(r'^\d{9,10}$').hasMatch(cityCode)) {
      setState(() => _barangays = []);
      return;
    }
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
      if (mounted) setState(() => _barangays = rows);
    } catch (_) {}
  }

  Future<void> _save() async {
    final code = psgcAreaKey(_province, _city);
    if (code.isEmpty) {
      setState(() => _message = 'Choose a province and city.');
      return;
    }
    setState(() => _busy = true);
    try {
      final firestore = context.read(firestoreProvider);
      await firestore.collection(component.collection).doc(component.id).update({
        'areaKey': code,
        'cityCode': code,
        'provinceCode': psgcProvinceCodeForCity(code),
        if (_barangay.isNotEmpty) 'barangayCode': _barangay,
      });
      if (mounted) setState(() => _message = 'Area saved. The street and map pin were left unchanged.');
    } catch (error) {
      if (mounted) setState(() => _message = 'Could not save the area.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Component build(BuildContext context) {
    final cities = _province.isEmpty ? const <PsgcPlace>[] : psgcPlacesIn(_province);
    return div(classes: 'flex flex-col gap-2 border-t border-zinc-100 pt-3', [
      span(classes: 'text-[9px] font-extrabold text-zinc-400 uppercase tracking-wider', [
        Component.text('Area (province, city, barangay)'),
      ]),
      select(
        classes: 'bg-white border border-zinc-200 rounded-xl px-3 py-2 text-xs',
        onChange: (value) {
          final name = value.isEmpty ? '' : value.first;
          setState(() {
            _province = name;
            _city = '';
            _barangay = '';
            _barangays = [];
          });
        },
        [
          option(value: '', selected: _province.isEmpty, [Component.text('Province')]),
          for (final name in psgcProvinces)
            option(value: name, selected: _province == name, [Component.text(name)]),
        ],
      ),
      select(
        classes: 'bg-white border border-zinc-200 rounded-xl px-3 py-2 text-xs',
        onChange: (value) {
          final label = value.isEmpty ? '' : value.first;
          final code = psgcAreaKey(_province, label);
          setState(() {
            _city = label;
            _barangay = '';
          });
          _loadBarangays(code);
        },
        [
          option(value: '', selected: _city.isEmpty, [Component.text('City or municipality')]),
          for (final place in cities)
            option(value: place.label, selected: _city == place.label, [Component.text(place.label)]),
        ],
      ),
      if (_barangays.isNotEmpty)
        select(
          classes: 'bg-white border border-zinc-200 rounded-xl px-3 py-2 text-xs',
          onChange: (value) => setState(() => _barangay = value.isEmpty ? '' : value.first),
          [
            option(value: '', selected: _barangay.isEmpty, [Component.text('Barangay')]),
            for (final row in _barangays)
              option(value: row['c'] ?? '', selected: _barangay == row['c'], [Component.text(row['n'] ?? '')]),
          ],
        ),
      button(
        classes: 'self-start px-3 py-2 rounded-xl bg-black text-white text-[10px] font-bold',
        onClick: _busy ? null : _save,
        [Component.text(_busy ? 'Saving...' : 'Save area')],
      ),
      if (_message.isNotEmpty) p(classes: 'text-[10px] text-zinc-500', [Component.text(_message)]),
    ]);
  }
}
