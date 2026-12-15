import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// Barangays for one province, keyed by city code. Loaded once per province.
final Map<String, Map<String, List<Map<String, String>>>> psgcBarangayCache = {};
final Map<String, Future<void>> _psgcBarangayLoads = {};

Future<void> psgcEnsureProvinceBarangays(String provinceCode) {
  if (provinceCode.isEmpty || psgcBarangayCache.containsKey(provinceCode)) {
    return Future.value();
  }
  return _psgcBarangayLoads.putIfAbsent(provinceCode, () async {
    try {
      final resp = await web.window.fetch('/psgc/b/$provinceCode.json'.toJS).toDart;
      if (resp.status != 200) {
        _psgcBarangayLoads.remove(provinceCode);
        return;
      }
      psgcBarangayCache[provinceCode] = _parseProvinceBarangays((await resp.text().toDart).toDart);
    } catch (_) {
      _psgcBarangayLoads.remove(provinceCode);
    }
  });
}

List<Map<String, String>> psgcCachedBarangays(String provinceCode, String cityCode) {
  return psgcBarangayCache[provinceCode]?[cityCode] ?? const [];
}

Map<String, List<Map<String, String>>> _parseProvinceBarangays(String text) {
  final decoded = jsonDecode(text);
  final table = <String, List<Map<String, String>>>{};
  if (decoded is! Map) return table;
  for (final entry in decoded.entries) {
    final rows = <Map<String, String>>[];
    final value = entry.value;
    if (value is List) {
      for (final item in value) {
        if (item is! Map) continue;
        final code = '${item['c'] ?? ''}'.trim();
        final name = '${item['n'] ?? ''}'.trim();
        if (code.isEmpty || name.isEmpty) continue;
        rows.add({'c': code, 'n': name});
      }
    }
    table['${entry.key}'] = rows;
  }
  return table;
}
