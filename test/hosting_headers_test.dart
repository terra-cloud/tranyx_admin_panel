import 'dart:convert';
import 'dart:io';

/// `dart run test/hosting_headers_test.dart`
///
/// Asserts Firebase Hosting security headers and that the CSP still names every
/// origin the Admin Panel loads or connects to. No Firebase deploy or network.
void main() {
  var failed = 0;
  void check(String name, bool ok) {
    print('${ok ? 'PASS' : 'FAIL'}  $name');
    if (!ok) failed++;
  }

  final raw = File('firebase.json').readAsStringSync();
  late final Map<String, dynamic> config;
  try {
    config = jsonDecode(raw) as Map<String, dynamic>;
    check('firebase.json is valid JSON', true);
  } catch (error) {
    check('firebase.json is valid JSON ($error)', false);
    exit(1);
  }

  final hosting = config['hosting'] as Map<String, dynamic>?;
  check('hosting block is present', hosting != null);
  check('hosting public path stays build/jaspr', hosting?['public'] == 'build/jaspr');
  check(
    'SPA rewrite to /index.html is unchanged',
    (hosting?['rewrites'] as List?)?.any(
          (rule) => rule is Map && rule['source'] == '**' && rule['destination'] == '/index.html',
        ) ??
        false,
  );

  final firestore = config['firestore'] as Map<String, dynamic>?;
  check('firestore rules path stays firestore.rules', firestore?['rules'] == 'firestore.rules');
  check(
    'firestore predeploy still syncs rules from workspace',
    (firestore?['predeploy'] as List?)?.contains('dart run tool/sync_rules.dart') ?? false,
  );

  final headerRules = hosting?['headers'] as List?;
  check('hosting headers block is present', headerRules != null && headerRules.isNotEmpty);

  Map<String, String> headersForAllPaths = {};
  for (final rule in headerRules ?? const []) {
    if (rule is! Map) continue;
    if (rule['source'] != '**') continue;
    for (final header in (rule['headers'] as List? ?? const [])) {
      if (header is Map && header['key'] is String && header['value'] is String) {
        headersForAllPaths[header['key'] as String] = header['value'] as String;
      }
    }
  }

  check('X-Frame-Options is DENY', headersForAllPaths['X-Frame-Options'] == 'DENY');
  check('X-Content-Type-Options is nosniff', headersForAllPaths['X-Content-Type-Options'] == 'nosniff');
  check(
    'Referrer-Policy is strict-origin-when-cross-origin',
    headersForAllPaths['Referrer-Policy'] == 'strict-origin-when-cross-origin',
  );

  final csp = headersForAllPaths['Content-Security-Policy'] ?? '';
  check('Content-Security-Policy is set', csp.isNotEmpty);
  check("CSP frame-ancestors is 'none'", csp.contains("frame-ancestors 'none'"));
  check("CSP object-src is 'none'", csp.contains("object-src 'none'"));

  const requiredCspTokens = <String, String>{
    'self scripts and assets': "'self'",
    'inline styles in web/index.html and javascript:void menu links': "'unsafe-inline'",
    'Google Fonts stylesheet': 'https://fonts.googleapis.com',
    'Google Fonts files': 'https://fonts.gstatic.com',
    'Firebase JS SDK on gstatic': 'https://www.gstatic.com',
    'reCAPTCHA Enterprise scripts and frames': 'https://www.google.com',
    'reCAPTCHA fallback host': 'https://www.recaptcha.net',
    'reCAPTCHA frame host': 'https://recaptcha.google.com',
    'Firebase Auth helper script and XHR': 'https://apis.google.com',
    'Firebase Auth, Firestore, Storage, App Check APIs': 'https://*.googleapis.com',
    'Firebase Auth iframe domains': 'https://*.firebaseapp.com',
    'Firebase Storage buckets': 'https://*.firebasestorage.app',
    'staffOps and workspace callables': 'https://*.cloudfunctions.net',
    'Firestore websocket channels': 'wss://*.googleapis.com',
    'ImgBB uploads': 'https://api.imgbb.com',
    'Mailtrap send API': 'https://send.api.mailtrap.io',
    'Mailtrap Cloudflare CORS proxy': 'https://*.workers.dev',
    'P2P alert chime': 'https://assets.mixkit.co',
    'receipt, KYC, avatar, and news images from https hosts': 'img-src \'self\' data: blob: https:',
  };

  requiredCspTokens.forEach((reason, token) {
    check('CSP allows $reason', csp.contains(token));
  });

  if (failed > 0) {
    print('$failed check(s) failed');
    exit(1);
  }
  print('All hosting header checks passed');
}
