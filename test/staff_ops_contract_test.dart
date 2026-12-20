import 'dart:convert';
import 'dart:io';

import 'package:tranyx_admin_portal/core/services/staff_ops_contract.dart';
import 'package:tranyx_admin_portal/core/services/staff_ops_errors.dart';

/// `dart run test/staff_ops_contract_test.dart`
///
/// Deterministic checks for idempotency keys, batch claim results, ID-token request
/// headers, and wallet display. No Firebase, Firestore, or network.
void main() async {
  var failed = 0;
  void check(String name, bool ok) {
    print('${ok ? 'PASS' : 'FAIL'}  $name');
    if (!ok) failed++;
  }

  var seq = 0;
  StaffOpsIdempotencyKeys keys() => StaffOpsIdempotencyKeys(newKey: () => 'k${seq++}');

  // Stable idempotency: same click/retry keeps the key; a settled result starts a new one.
  {
    final store = keys();
    final first = store.obtain('rejectWithdrawal', 'w1');
    final again = store.obtain('rejectWithdrawal', 'w1');
    check('repeat obtain keeps one key for the same action and target', first == again && first == 'k0');

    final otherAction = store.obtain('claimWithdrawal', 'w1');
    final otherTarget = store.obtain('rejectWithdrawal', 'w2');
    check(
      'a different action or target gets its own key',
      otherAction != first && otherTarget != first && otherAction != otherTarget,
    );

    Object? error;
    try {
      await withStableStaffOpsKey(store, 'rejectWithdrawal', 'w1', (key) async {
        check('in-flight call uses the stored key', key == first);
        throw const StaffOpsException('network', 'timed out');
      });
    } catch (e) {
      error = e;
    }
    check('indeterminate failure is rethrown', error is StaffOpsException && error.isIndeterminate);
    check('indeterminate failure keeps the key for a safe retry', store.obtain('rejectWithdrawal', 'w1') == first);

    await withStableStaffOpsKey(store, 'rejectWithdrawal', 'w1', (key) async => key);
    final afterSettle = store.obtain('rejectWithdrawal', 'w1');
    check('a settled result resets the key for a genuinely new operation', afterSettle != first);
  }

  // Batch claims call the server and report partial failure. They do not count a throw as success.
  {
    final store = keys();
    final calls = <String, String>{};
    final report = await executeBatchClaims(
      withdrawalIds: ['a', 'b', 'c'],
      keys: store,
      claim: (id, key) async {
        calls[id] = key;
        if (id == 'b') {
          throw const StaffOpsException(
            'failed-precondition',
            'Already claimed by Ana.',
            detailCode: 'CLAIMED_BY_OTHER',
          );
        }
        if (id == 'c') throw const StaffOpsException('unavailable', 'upstream reset');
      },
    );
    check('batch invokes the server once per selected withdrawal', calls.length == 3);
    check(
      'batch counts only server successes',
      report.claimedCount == 1 && report.failedCount == 2 && report.attempted == 3,
    );
    check(
      'batch summary states the partial outcome',
      report.summary.contains('Claimed 1 of 3') &&
          report.summary.contains('b: Already claimed by Ana.') &&
          report.summary.contains('c: upstream reset') &&
          !report.summary.toLowerCase().contains('successfully claimed'),
    );
    final retryKey = calls['c']!;
    String? retried;
    await executeBatchClaims(
      withdrawalIds: ['c'],
      keys: store,
      claim: (id, key) async => retried = key,
    );
    check('an indeterminate batch failure retries with the same key', retried == retryKey);
    String? reclaimed;
    await executeBatchClaims(
      withdrawalIds: ['b'],
      keys: store,
      claim: (id, key) async => reclaimed = key,
    );
    check('a determinate claim error starts a new key on the next attempt', reclaimed != calls['b']);

    final empty = await executeBatchClaims(withdrawalIds: const [], keys: store, claim: (id, key) async {});
    check(
      'an empty batch does not report a successful claim',
      empty.claimedCount == 0 && empty.summary == 'No waiting cashouts were claimed.',
    );
  }

  // Callable request: ID token is required, App Check is not, and unsupported actions are not sent.
  {
    final prepared = prepareStaffOpsCall(
      url: 'https://example.test/staffOps',
      action: 'claimWithdrawal',
      idempotencyKey: 'k-stable',
      data: {'withdrawalId': 'w9', 'action': 'rejectWithdrawal', 'idempotencyKey': 'forged'},
      idToken: 'id-token',
    );
    final decoded = jsonDecode(prepared.body) as Map<String, dynamic>;
    final data = (decoded['data'] as Map).cast<String, dynamic>();
    check(
      'request carries Authorization and does not require X-Firebase-AppCheck',
      prepared.headers['Authorization'] == 'Bearer id-token' && !prepared.headers.containsKey('X-Firebase-AppCheck'),
    );
    check(
      'payload action and idempotency key cannot be overridden by caller data',
      data['action'] == 'claimWithdrawal' && data['idempotencyKey'] == 'k-stable' && data['withdrawalId'] == 'w9',
    );

    StaffOpsException? missingId;
    try {
      prepareStaffOpsCall(
        url: 'https://example.test/staffOps',
        action: 'approveDeposit',
        idempotencyKey: 'k',
        data: const {'depositId': 'd1'},
        idToken: '  ',
      );
    } on StaffOpsException catch (e) {
      missingId = e;
    }
    check(
      'a missing ID token still fails before a request',
      missingId != null && missingId.code == 'unauthenticated',
    );

    StaffOpsException? absent;
    try {
      prepareStaffOpsCall(
        url: 'https://example.test/staffOps',
        action: 'approveWithdrawal',
        idempotencyKey: 'k',
        data: const {'withdrawalId': 'w1'},
        idToken: 'id-token',
      );
    } on StaffOpsException catch (e) {
      absent = e;
    }
    check(
      'an unsupported action is rejected and not renamed into a call',
      absent != null &&
          absent.detailCode == 'SERVER_ACTION_ABSENT' &&
          !supportedStaffOpsActions.contains('approveWithdrawal'),
    );

    final denied = () {
      try {
        return parseStaffOpsResponse(
          401,
          '{"error":{"status":"UNAUTHENTICATED","message":"Unauthenticated"}}',
        );
      } on StaffOpsException catch (e) {
        return e;
      }
    }();
    check(
      'HTTP 401 is an auth failure and is not treated as success',
      denied is StaffOpsException && denied.code == 'unauthenticated' && !denied.isIndeterminate,
    );

    final claimsDenied = () {
      try {
        return parseStaffOpsResponse(
          403,
          '{"error":{"status":"PERMISSION_DENIED","message":"Staff access required."}}',
        );
      } on StaffOpsException catch (e) {
        return e;
      }
    }();
    check(
      'staff custom-claim denial stays permission-denied without App Check',
      claimsDenied is StaffOpsException &&
          claimsDenied.code == 'permission-denied' &&
          claimsDenied.message == 'Staff access required.' &&
          !claimsDenied.isIndeterminate,
    );
  }

  // Staff transactions proceed on every workspace project without App Check.
  {
    for (final projectId in ['tranyx-dev', 'tranyx-uat', 'tranyx-app']) {
      final prepared = prepareStaffOpsCall(
        url: staffOpsUrl(projectId: projectId, functionsBaseUrl: ''),
        action: 'claimWithdrawal',
        idempotencyKey: 'k-$projectId',
        data: {'withdrawalId': 'w1'},
        idToken: 'id-token',
      );
      check(
        '$projectId staffOps call is prepared from the ID token alone',
        prepared.url == 'https://us-central1-$projectId.cloudfunctions.net/staffOps' &&
            prepared.headers['Authorization'] == 'Bearer id-token' &&
            !prepared.headers.containsKey('X-Firebase-AppCheck'),
      );
    }
    check(
      'staffOps emulator URL stays on the configured base',
      staffOpsUrl(
        projectId: 'tranyx-dev',
        functionsBaseUrl: 'http://127.0.0.1:5001/tranyx-dev/us-central1/',
      ).endsWith('/staffOps'),
    );
  }

  // Wallet display. Matching fields is not a server-side security fix.
  {
    const recorded = 'So11111111111111111111111111111111111111112';
    check('fixture address is base58-shaped', looksLikeSolanaAddress(recorded));

    final missing = assessRecipientWallet(withdrawal: const {}, linkedProfileWallet: recorded);
    check(
      'a missing withdrawal address is not replaced by the profile wallet',
      missing.trust == RecipientWalletTrust.missing &&
          missing.copyableAddress == null &&
          missing.recordedAddress == null,
    );

    final only = assessRecipientWallet(withdrawal: const {'walletPublicKey': recorded}, linkedProfileWallet: null);
    check(
      'base58 alone does not authorize a copy',
      only.trust == RecipientWalletTrust.recordedOnly &&
          only.copyableAddress == null &&
          !only.backendAuthorization &&
          only.message.contains('not backend verification'),
    );

    final mismatch = assessRecipientWallet(
      withdrawal: const {'walletPublicKey': recorded, 'walletVerified': true},
      linkedProfileWallet: 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA',
    );
    check(
      'a mismatched profile wallet is not substituted, even if the document flag is set',
      mismatch.trust == RecipientWalletTrust.mismatch &&
          mismatch.copyableAddress == null &&
          mismatch.documentSaysVerified &&
          !mismatch.backendAuthorization &&
          mismatch.message.contains('not substituted'),
    );

    final match = assessRecipientWallet(
      withdrawal: const {'walletAddress': recorded},
      linkedProfileWallet: recorded,
    );
    check(
      'a matching stored address can be copied and is still not backend verification',
      match.trust == RecipientWalletTrust.matchesLinkedProfile &&
          match.copyableAddress == recorded &&
          !match.backendAuthorization &&
          match.message.contains('not backend verification'),
    );

    final invalid = assessRecipientWallet(
      withdrawal: const {'walletPublicKey': 'not-a-wallet'},
      linkedProfileWallet: recorded,
    );
    check(
      'a non-address is not presented as a payout destination',
      invalid.trust == RecipientWalletTrust.invalidFormat && invalid.copyableAddress == null,
    );
  }

  // Four configured Firebase apps. staffOps tokens come from the workspace app, not the portal app.
  {
    check('the portal configures four Firebase apps', portalFirebaseApps.length == 4);
    final projects = portalFirebaseApps.map((app) => app.projectId).toSet();
    check(
      'portal, dev, uat, and production workspace stay distinct',
      projects.length == 4 && projects.contains(portalAuthProjectId) && projects.contains('tranyx-app'),
    );
    final staffOpsProjects = portalFirebaseApps
        .where((app) => app.mintsStaffOpsTokens)
        .map((app) => app.projectId)
        .toSet();
    check(
      'staffOps is limited to the three workspace projects',
      staffOpsProjects.length == 3 && !staffOpsProjects.contains(portalAuthProjectId),
    );
    check(
      'dev, uat, and production workspace apps mint staffOps ID tokens and the portal app does not',
      portalFirebaseApps.any((app) => app.projectId == 'tranyx-dev' && app.mintsStaffOpsTokens) &&
          portalFirebaseApps.any((app) => app.projectId == 'tranyx-uat' && app.mintsStaffOpsTokens) &&
          portalFirebaseApps.any((app) => app.projectId == 'tranyx-app' && app.mintsStaffOpsTokens) &&
          portalFirebaseApps.any((app) => app.projectId == portalAuthProjectId && !app.mintsStaffOpsTokens),
    );
    final prodUrl = staffOpsUrl(projectId: 'tranyx-app', functionsBaseUrl: '');
    check(
      'production staffOps is verified by tranyx-app, not the portal project',
      prodUrl == 'https://us-central1-tranyx-app.cloudfunctions.net/staffOps' && !prodUrl.contains(portalAuthProjectId),
    );

    final envSource = File('lib/core/config/firebase_environments.dart').readAsStringSync();
    final rc = File('.firebaserc').readAsStringSync();
    final service = File('lib/core/services/staff_ops_service.dart').readAsStringSync();
    var wiringOk = true;
    for (final app in portalFirebaseApps) {
      if (!envSource.contains('projectId: "${app.projectId}"') || !envSource.contains('appId: "${app.appId}"')) {
        wiringOk = false;
      }
      if (!rc.contains('"${app.projectId}"')) wiringOk = false;
    }
    check('FirebaseEnv and .firebaserc match the four-project catalog', wiringOk);
    check(
      '.firebaserc default hosting project is the portal project',
      rc.contains('"default": "tranyx-admin-portal"') && rc.contains('"admin": "tranyx-admin-portal"'),
    );
    check(
      'the callable client does not activate reCAPTCHA Enterprise or send App Check headers',
      !service.contains('ReCaptchaEnterpriseProvider') &&
          !service.contains('ReCaptchaV3Provider') &&
          !service.contains('firebase_app_check') &&
          !service.contains('_appCheckToken') &&
          !service.contains('APP_CHECK_NOT_CONFIGURED') &&
          !service.contains('X-Firebase-AppCheck') &&
          service.contains('getIdToken(true)'),
    );
    final lib = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    final shippedClassic = lib.any((f) => f.readAsStringSync().contains('6LfRzBIuAAAAAG0WSzlXuPZDi2aJPgUoZ48lvlX5'));
    check('the unverified classic tranyx.app site key is not compiled in', !shippedClassic);
    final shippedEnterprise = lib.any((f) => f.readAsStringSync().contains('6LcSphouAAAAAHFEBkUyC0F8wK01xo3FGyrVCjtM'));
    check('the production Enterprise site key is not compiled into the portal', !shippedEnterprise);
    final envAuth = File('lib/core/providers/environment_provider.dart').readAsStringSync();
    check(
      'workspace sign-in does not write user-doc staff flags',
      !envAuth.contains("'isAdmin': true") &&
          !envAuth.contains("'isP2pAgent': true") &&
          !envAuth.contains("collection('p2p_agents')") &&
          envAuth.contains('FirebaseAuth.instanceFor(app: app)'),
    );
  }

  {
    final proof = submitWithdrawalProofData(
      withdrawalId: 'with_1',
      referenceNumber: ' REF-9 ',
      proofImageUrl: 'https://i.ibb.co/receipt.png',
    );
    check(
      'proof body is the staffOps contract and nothing else',
      proof.length == 3 &&
          proof['withdrawalId'] == 'with_1' &&
          proof['referenceNumber'] == 'REF-9' &&
          proof['proofImageUrl'] == 'https://i.ibb.co/receipt.png',
    );
    StaffOpsException? httpProof;
    try {
      submitWithdrawalProofData(
        withdrawalId: 'with_1',
        referenceNumber: 'REF',
        proofImageUrl: 'http://example.com/a.png',
      );
    } on StaffOpsException catch (e) {
      httpProof = e;
    }
    check(
      'a non-https receipt is refused before a request',
      httpProof != null && httpProof.message == 'Payment receipt URL must be https.',
    );
    final recorded = proofSubmittedSummary({'status': 'PENDING_CONFIRMATION', 'verifiedPayment': false});
    check(
      'proof success does not announce a payment',
      recorded.contains('verifiedPayment is false') &&
          !recorded.toLowerCase().contains('paid') &&
          !recorded.toLowerCase().contains('sent'),
    );

    final solana = createManualSolanaWithdrawalData(targetUserId: ' user_2 ', amount: 150.5, coin: 'USDT');
    check(
      'manual Solana body matches createManualWithdrawal',
      solana.length == 4 &&
          solana['targetUserId'] == 'user_2' &&
          solana['method'] == 'solana' &&
          solana['amount'] == 150.5 &&
          solana['coin'] == 'USDT' &&
          !solana.containsKey('uid') &&
          !solana.containsKey('accountNumber'),
    );
    StaffOpsException? p2pCoin;
    try {
      createManualSolanaWithdrawalData(targetUserId: 'user_2', amount: 10, coin: 'GCash');
    } on StaffOpsException catch (e) {
      p2pCoin = e;
    }
    check('a non-Solana coin is not sent', p2pCoin != null && p2pCoin.message.contains("coin must be 'SOL' or 'USDT'"));
    check(
      'manual P2P stays unavailable without an invented account',
      manualP2pUnavailableMessage.contains('P2P cashouts are requested by the account owner') &&
          missingStaffOpMessage(MissingStaffOp.manualP2p).contains('No account name or number was sent'),
    );
    check(
      'staff cannot settle P2P or call owner confirm',
      !supportedStaffOpsActions.contains('updateP2pWithdrawal') &&
          !supportedStaffOpsActions.contains('approveWithdrawal') &&
          staffCannotSettleP2pMessage.contains('updateP2pWithdrawal') &&
          supportedStaffOpsActions.contains('submitWithdrawalProof') &&
          supportedStaffOpsActions.contains('createManualWithdrawal') &&
          supportedStaffOpsActions.contains('adminDeleteJob'),
    );
    final uuid = newStaffOpsUuid();
    check(
      'manual withdrawal keys are UUIDs and ordinary keys are not',
      isStaffOpsUuid(uuid) && !isStaffOpsUuid('so_1_abcdefghij'),
    );
    final emulatorRefused = evaluateHostingRelease(functionsBaseUrl: 'http://127.0.0.1:5001');
    final allowed = evaluateHostingRelease(functionsBaseUrl: '');
    check(
      'a release with an emulator base does not produce Hosting',
      !emulatorRefused.allowed && emulatorRefused.message.contains('No build/jaspr artifact was produced'),
    );
    check(
      'a Hosting release is allowed without a reCAPTCHA Enterprise site key',
      allowed.allowed && allowed.message.contains('reCAPTCHA Enterprise is not required'),
    );
    final store = keys();
    final firstUuid = store.obtain(
      'createManualWithdrawal',
      'user_2|USDT|150.5',
      mint: () => 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee',
    );
    final retryUuid = store.obtain(
      'createManualWithdrawal',
      'user_2|USDT|150.5',
      mint: () => 'ffffffff-ffff-4fff-8fff-ffffffffffff',
    );
    check('a manual Solana retry keeps the same UUID', firstUuid == retryUuid && isStaffOpsUuid(firstUuid));
  }

  for (final op in MissingStaffOp.values) {
    final message = missingStaffOpMessage(op);
    check(
      'missing ${op.name} does not claim a payout was sent',
      message.isNotEmpty && !message.toLowerCase().contains('successfully'),
    );
  }

  if (failed > 0) {
    print('$failed failed');
    exit(1);
  }
  print('All staff_ops_contract checks passed');
}
