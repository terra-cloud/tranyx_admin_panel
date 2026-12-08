import 'dart:convert';
import 'dart:io';

import 'package:tranyx_admin_portal/core/services/staff_ops_contract.dart';
import 'package:tranyx_admin_portal/core/services/staff_ops_errors.dart';

/// `dart run test/staff_ops_contract_test.dart`
///
/// Deterministic checks for idempotency keys, batch claim results, App Check request
/// failures, and wallet display. No Firebase, Firestore, or network.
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

  // Callable request: App Check header is required, and unsupported actions are not sent.
  {
    final prepared = prepareStaffOpsCall(
      url: 'https://example.test/staffOps',
      action: 'claimWithdrawal',
      idempotencyKey: 'k-stable',
      data: {'withdrawalId': 'w9', 'action': 'rejectWithdrawal', 'idempotencyKey': 'forged'},
      idToken: 'id-token',
      appCheckToken: 'app-check-token',
    );
    final decoded = jsonDecode(prepared.body) as Map<String, dynamic>;
    final data = (decoded['data'] as Map).cast<String, dynamic>();
    check(
      'request carries Authorization and X-Firebase-AppCheck',
      prepared.headers['Authorization'] == 'Bearer id-token' &&
          prepared.headers['X-Firebase-AppCheck'] == 'app-check-token',
    );
    check(
      'payload action and idempotency key cannot be overridden by caller data',
      data['action'] == 'claimWithdrawal' && data['idempotencyKey'] == 'k-stable' && data['withdrawalId'] == 'w9',
    );

    StaffOpsException? missingToken;
    try {
      prepareStaffOpsCall(
        url: 'https://example.test/staffOps',
        action: 'approveDeposit',
        idempotencyKey: 'k',
        data: const {'depositId': 'd1'},
        idToken: 'id-token',
        appCheckToken: '  ',
      );
    } on StaffOpsException catch (e) {
      missingToken = e;
    }
    check(
      'missing App Check token fails before a request',
      missingToken != null &&
          missingToken.detailCode == 'APP_CHECK_TOKEN_MISSING' &&
          missingToken.message.contains('ENFORCE_APP_CHECK') &&
          missingToken.message.contains('No request was sent') &&
          missingToken.message.contains('not disabled'),
    );

    StaffOpsException? absent;
    try {
      prepareStaffOpsCall(
        url: 'https://example.test/staffOps',
        action: 'approveWithdrawal',
        idempotencyKey: 'k',
        data: const {'withdrawalId': 'w1'},
        idToken: 'id-token',
        appCheckToken: 'token',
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
          presentedAppCheckToken: true,
        );
      } on StaffOpsException catch (e) {
        return e;
      }
    }();
    check(
      'HTTP 401 after both tokens is an App Check or auth failure',
      denied is StaffOpsException &&
          denied.code == 'unauthenticated' &&
          denied.detailCode == 'APP_CHECK_OR_AUTH_REJECTED' &&
          denied.message.contains('App Check') &&
          !denied.isIndeterminate,
    );

    final appCheckBody = () {
      try {
        return parseStaffOpsResponse(
          401,
          '{"error":{"status":"UNAUTHENTICATED","message":"App Check token was rejected."}}',
          presentedAppCheckToken: true,
        );
      } on StaffOpsException catch (e) {
        return e;
      }
    }();
    check(
      'an App Check error body keeps a specific reason code',
      appCheckBody is StaffOpsException && appCheckBody.detailCode == 'APP_CHECK_REJECTED',
    );
  }

  // App Check configuration. No site key is invented; debug tokens are emulator-only.
  {
    const siteKey = '6Labcdefghijklmnopqrstuvwxyz0123456789ab';
    check('fixture site key is shaped like a public reCAPTCHA key', isUsableRecaptchaSiteKey(siteKey));
    check(
      'placeholder and short keys are rejected',
      !isUsableRecaptchaSiteKey('changeme-abcdefghijklmnop') && !isUsableRecaptchaSiteKey('short'),
    );

    final blocked = resolveAppCheckConfig(
      projectId: 'tranyx-app',
      functionsBaseUrl: '',
      siteKeysByDefine: const {},
      debugToken: '00112233-4455-6677-8899-aabbccddeeff',
    );
    check(
      'production without an Enterprise site key fails closed and ignores a debug token',
      !blocked.ready &&
          blocked.attestation == null &&
          blocked.blockingReason!.contains('APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD') &&
          blocked.blockingReason!.contains('ReCaptchaEnterpriseProvider') &&
          blocked.blockingReason!.contains('does not change that') &&
          blocked.blockingReason!.contains('only tranyx-app is reported as App Check-registered') &&
          blocked.blockingReason!.contains('APP_CHECK_DEBUG_TOKEN is ignored') &&
          blocked.blockingReason!.contains('1:174332525079:web:4ad05af27a88c4ba8f7a52') &&
          !blocked.blockingReason!.contains('6LfRzBIuAAAAAG0WSzlXuPZDi2aJPgUoZ48lvlX5') &&
          !blocked.useDebugToken &&
          !blocked.blockingReason!.contains('00112233'),
    );

    final devUnregistered = resolveAppCheckConfig(
      projectId: 'tranyx-dev',
      functionsBaseUrl: '',
      siteKeysByDefine: const {},
      debugToken: '',
    );
    final uatUnregistered = resolveAppCheckConfig(
      projectId: 'tranyx-uat',
      functionsBaseUrl: '',
      siteKeysByDefine: const {},
      debugToken: '',
    );
    check(
      'dev and uat are not assumed to be App Check-registered',
      !devUnregistered.ready &&
          !uatUnregistered.ready &&
          devUnregistered.blockingReason!.contains('tranyx-dev is not reported as App Check-registered') &&
          uatUnregistered.blockingReason!.contains('tranyx-uat is not reported as App Check-registered') &&
          devUnregistered.attestation == null &&
          uatUnregistered.attestation == null,
    );

    const badKey = 'not a valid key !!!';
    final invalid = resolveAppCheckConfig(
      projectId: 'tranyx-dev',
      functionsBaseUrl: '',
      siteKeysByDefine: const {'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_DEV': badKey},
      debugToken: '',
    );
    check(
      'an invalid Enterprise site key is refused without echoing it',
      !invalid.ready && !invalid.blockingReason!.contains(badKey) && invalid.blockingReason!.contains('not a usable'),
    );

    final ready = resolveAppCheckConfig(
      projectId: 'tranyx-app',
      functionsBaseUrl: '',
      siteKeysByDefine: const {'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD': siteKey},
      debugToken: '00112233-4455-6677-8899-aabbccddeeff',
    );
    check(
      'an explicit production Enterprise site key selects Fraud Defense and not the debug token',
      ready.ready &&
          ready.siteKey == siteKey &&
          !ready.useDebugToken &&
          ready.attestation == AppCheckWebAttestation.recaptchaEnterprise,
    );

    final prodOnly = resolveAppCheckConfig(
      projectId: 'tranyx-dev',
      functionsBaseUrl: '',
      siteKeysByDefine: const {'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD': siteKey},
      debugToken: '',
    );
    check('a tranyx-app Enterprise key does not configure tranyx-dev', !prodOnly.ready && prodOnly.attestation == null);

    final adminProject = resolveAppCheckConfig(
      projectId: 'tranyx-admin-portal',
      functionsBaseUrl: '',
      siteKeysByDefine: const {'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD': siteKey},
      debugToken: '',
    );
    check(
      'the portal project is not given a workspace App Check token',
      !adminProject.ready &&
          adminProject.blockingReason!.contains('token from tranyx-admin-portal is not sent') &&
          !adminProject.blockingReason!.contains(siteKey),
    );

    final emulator = resolveAppCheckConfig(
      projectId: 'tranyx-dev',
      functionsBaseUrl: 'http://127.0.0.1:5001/tranyx-dev/us-central1',
      siteKeysByDefine: const {},
      debugToken: '00112233-4455-6677-8899-aabbccddeeff',
    );
    check(
      'emulator debug token is exchanged only when FUNCTIONS_BASE_URL is set',
      emulator.ready &&
          emulator.useDebugToken &&
          emulator.attestation == AppCheckWebAttestation.debug &&
          emulator.debugToken != null &&
          emulator.siteKey == null,
    );
    check(
      'staffOps emulator URL stays on the configured base',
      staffOpsUrl(
        projectId: 'tranyx-dev',
        functionsBaseUrl: 'http://127.0.0.1:5001/tranyx-dev/us-central1/',
      ).endsWith('/staffOps'),
    );
  }

  // Claim eligibility. PENDING_REVIEW is waiting. A leftover agentId is not a lock.
  {
    check(
      'PENDING_REVIEW with no agent can be claimed',
      decideWithdrawalClaim(rawStatus: 'PENDING_REVIEW', agentId: '', callerUid: 'agt') ==
          WithdrawalClaimDecision.claim,
    );
    check(
      'a leftover agentId on PENDING_REVIEW is not another agent\'s claim',
      decideWithdrawalClaim(rawStatus: 'pending review', agentId: 'ghost', callerUid: 'agt') ==
          WithdrawalClaimDecision.claim,
    );
    check(
      'an in-progress cashout held by someone else is blocked',
      decideWithdrawalClaim(rawStatus: 'AWAITING_AGENT_PAYMENT', agentId: 'agt2', callerUid: 'agt') ==
          WithdrawalClaimDecision.claimedByOther,
    );
    check(
      'the holding agent is already assigned',
      decideWithdrawalClaim(rawStatus: 'AWAITING_AGENT_PAYMENT', agentId: 'agt', callerUid: 'agt') ==
          WithdrawalClaimDecision.alreadyMine,
    );
    check(
      'an in-progress cashout with no agent is not locked',
      decideWithdrawalClaim(rawStatus: 'AWAITING_AGENT_PAYMENT', agentId: '  ', callerUid: 'agt') ==
          WithdrawalClaimDecision.claim,
    );
    check(
      'an approved cashout is not claimable',
      decideWithdrawalClaim(rawStatus: 'APPROVED', agentId: null, callerUid: 'agt') ==
          WithdrawalClaimDecision.notClaimable,
    );
    check(
      'a missing status is not treated as waiting',
      withdrawalStatusFromMap(const {}) == '' &&
          decideWithdrawalClaim(rawStatus: '', agentId: null, callerUid: 'agt') == WithdrawalClaimDecision.notClaimable,
    );
  }

  // Recipient Solana address. The request address wins. The connected wallet is only a fallback.
  {
    const recorded = 'So11111111111111111111111111111111111111112';
    const other = 'TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA';
    check('fixture address is base58-shaped', looksLikeSolanaAddress(recorded) && looksLikeSolanaAddress(other));

    final onRequest = assessRecipientWallet(
      withdrawal: const {'walletPublicKey': recorded, 'method': 'solana'},
      connectedUser: const {'walletPublicKey': other},
    );
    check(
      'a valid address on the withdrawal is copied and the profile wallet is not substituted',
      onRequest.trust == RecipientWalletTrust.request &&
          onRequest.copyableAddress == recorded &&
          !onRequest.blocksDisbursement &&
          onRequest.message.contains('not substituted'),
    );

    final fallback = assessRecipientWallet(
      withdrawal: const {'method': 'solana', 'payoutMethod': 'Solana'},
      connectedUser: const {'walletPublicKey': recorded},
    );
    check(
      'a missing request address falls back to the connected wallet',
      fallback.trust == RecipientWalletTrust.connected &&
          fallback.copyableAddress == recorded &&
          !fallback.blocksDisbursement,
    );

    final missingSolana = assessRecipientWallet(
      withdrawal: const {'method': 'solana'},
      connectedUser: const {},
    );
    check(
      'a Solana payout with no address blocks disbursement',
      missingSolana.trust == RecipientWalletTrust.missing &&
          missingSolana.copyableAddress == null &&
          missingSolana.blocksDisbursement,
    );

    final missingFiat = assessRecipientWallet(
      withdrawal: const {'paymentMethod': 'GCash'},
      connectedUser: null,
    );
    check(
      'a fiat cashout with no Solana wallet warns and does not block the GCash payout',
      missingFiat.trust == RecipientWalletTrust.missing && !missingFiat.blocksDisbursement,
    );

    final invalid = assessRecipientWallet(
      withdrawal: const {'walletPublicKey': 'not-a-wallet', 'method': 'solana'},
      connectedUser: const {'walletPublicKey': recorded},
    );
    check(
      'an invalid request address is not replaced and blocks disbursement',
      invalid.trust == RecipientWalletTrust.invalid &&
          invalid.copyableAddress == null &&
          invalid.address == 'not-a-wallet' &&
          invalid.blocksDisbursement,
    );

    final conflict = assessRecipientWallet(
      withdrawal: const {'walletPublicKey': recorded, 'walletAddress': other},
      connectedUser: const {'walletPublicKey': recorded},
    );
    check(
      'disagreeing addresses on the request are not reduced to one',
      conflict.trust == RecipientWalletTrust.conflict && conflict.copyableAddress == null && conflict.blocksDisbursement,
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
    final reportedWorkspace = portalFirebaseApps
        .where((app) => app.mintsStaffOpsTokens && app.appCheckRegistrationReported)
        .map((app) => app.projectId)
        .toList();
    check(
      'only production is reported App Check-registered among workspace projects',
      reportedWorkspace.length == 1 && reportedWorkspace.single == 'tranyx-app',
    );
    check(
      'dev and uat registration flags stay off and the portal registration does not mint staffOps tokens',
      portalFirebaseApps.any(
            (app) => app.projectId == 'tranyx-dev' && !app.appCheckRegistrationReported && app.mintsStaffOpsTokens,
          ) &&
          portalFirebaseApps.any(
            (app) => app.projectId == 'tranyx-uat' && !app.appCheckRegistrationReported && app.mintsStaffOpsTokens,
          ) &&
          portalFirebaseApps.any(
            (app) =>
                app.projectId == portalAuthProjectId && app.appCheckRegistrationReported && !app.mintsStaffOpsTokens,
          ),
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
      'the callable client constructs Enterprise App Check and not reCAPTCHA v3',
      service.contains('ReCaptchaEnterpriseProvider') && !service.contains('ReCaptchaV3Provider'),
    );
    final lib = Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'));
    final shippedClassic = lib.any((f) => f.readAsStringSync().contains('6LfRzBIuAAAAAG0WSzlXuPZDi2aJPgUoZ48lvlX5'));
    check('the unverified classic tranyx.app site key is not compiled in', !shippedClassic);
    check(
      'the verified tranyx-app Enterprise site key is the committed public prod key',
      prodEnterpriseSiteKey == '6LcSphouAAAAAHFEBkUyC0F8wK01xo3FGyrVCjtM' &&
          isUsableRecaptchaSiteKey(prodEnterpriseSiteKey) &&
          !prodEnterpriseSiteKey.startsWith('6LfRz'),
    );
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
          supportedStaffOpsActions.contains('createManualWithdrawal'),
    );
    final uuid = newStaffOpsUuid();
    check(
      'manual withdrawal keys are UUIDs and ordinary keys are not',
      isStaffOpsUuid(uuid) && !isStaffOpsUuid('so_1_abcdefghij'),
    );
    final refused = evaluateHostingRelease(prodEnterpriseSiteKey: '', debugToken: '', functionsBaseUrl: '');
    final debugRefused = evaluateHostingRelease(
      prodEnterpriseSiteKey: '6Labcdefghijklmnopqrstuvwxyz0123456789ab',
      debugToken: '00112233-4455-6677-8899-aabbccddeeff',
      functionsBaseUrl: '',
    );
    final allowed = evaluateHostingRelease(
      prodEnterpriseSiteKey: '6Labcdefghijklmnopqrstuvwxyz0123456789ab',
      debugToken: '',
      functionsBaseUrl: '',
    );
    check(
      'a release without a production Enterprise key does not produce Hosting',
      !refused.allowed &&
          refused.message.contains('No build/jaspr artifact was produced') &&
          !refused.message.contains('6LfRz'),
    );
    check(
      'a release with a debug token is refused',
      !debugRefused.allowed && debugRefused.message.contains('APP_CHECK_DEBUG_TOKEN'),
    );
    check(
      'a shaped production key allows compile but is not proof of registration',
      allowed.allowed && allowed.message.contains('does not prove'),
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
