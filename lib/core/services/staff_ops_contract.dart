import 'dart:convert';
import 'dart:math' as math;

import 'staff_ops_errors.dart';

/// Client contract for the workspace `staffOps` callable.
///
/// Actions from workspace `staffOps` at commit 23d4360 (PR 99). That backend is not
/// deployed. Proof records a receipt only (`verifiedPayment: false`). There is no staff
/// action that marks a P2P cashout paid. Manual creation is Solana-only.
///
/// Keys differ per action and target. `createManualWithdrawal` additionally requires a UUID.
const Set<String> supportedStaffOpsActions = {
  'claimWithdrawal',
  'releaseClaim',
  'rejectWithdrawal',
  'submitWithdrawalProof',
  'createManualWithdrawal',
  'approveDeposit',
  'resolveDispute',
};

const String knownStaffOpsActionsLabel =
    'claimWithdrawal, releaseClaim, rejectWithdrawal, submitWithdrawalProof, createManualWithdrawal, approveDeposit, resolveDispute';

/// Operations this portal must not perform. Nothing here writes Firestore.
enum MissingStaffOp { settleP2pAsStaff, manualP2p }

/// Server text for a non-Solana staff create (`staff_ops.ts`).
const String manualP2pUnavailableMessage =
    'Staff can only create a Solana withdrawal to the recipient\'s verified wallet. P2P cashouts are requested by the account owner.';

const String staffCannotSettleP2pMessage =
    'No staff action marks a P2P cashout paid. Owner confirmation on updateP2pWithdrawal is the only P2P settlement. This portal does not call that as staff, and a receipt image is not a payment.';

String missingStaffOpMessage(MissingStaffOp op) {
  switch (op) {
    case MissingStaffOp.settleP2pAsStaff:
      return '$staffCannotSettleP2pMessage No status, ledger, or balance write was made.';
    case MissingStaffOp.manualP2p:
      return '$manualP2pUnavailableMessage No account name or number was sent. There is no verified recipient-account contract for P2P.';
  }
}

/// Body for `submitWithdrawalProof`. Rejects a non-https receipt before any request.
Map<String, dynamic> submitWithdrawalProofData({
  required String withdrawalId,
  required String referenceNumber,
  required String proofImageUrl,
}) {
  final id = withdrawalId.trim();
  final reference = referenceNumber.trim();
  final proof = proofImageUrl.trim();
  if (id.isEmpty || id.contains('/')) {
    throw const StaffOpsException('invalid-argument', 'withdrawalId is invalid.', detailCode: 'invalid-argument');
  }
  if (reference.isEmpty) {
    throw const StaffOpsException('invalid-argument', 'Reference number is required.', detailCode: 'invalid-argument');
  }
  if (!proof.startsWith('https://')) {
    throw const StaffOpsException(
      'invalid-argument',
      'Payment receipt URL must be https.',
      detailCode: 'invalid-argument',
    );
  }
  return {'withdrawalId': id, 'referenceNumber': reference, 'proofImageUrl': proof};
}

String proofSubmittedSummary(Map<String, dynamic> result) {
  final status = result['status']?.toString() ?? 'PENDING_CONFIRMATION';
  if (result['verifiedPayment'] == true) {
    return 'Server returned verifiedPayment true with status $status. This portal does not treat that as a completed payout.';
  }
  return 'Proof recorded. Status $status. verifiedPayment is false. This is not a payment. The account owner must confirm receipt.';
}

/// Body for `createManualWithdrawal`. Solana only. No owner aliases and no payout account.
Map<String, dynamic> createManualSolanaWithdrawalData({
  required String targetUserId,
  required double amount,
  required String coin,
}) {
  final target = targetUserId.trim();
  if (target.isEmpty || target.contains('/') || target.length > 128) {
    throw const StaffOpsException('invalid-argument', 'targetUserId is invalid.', detailCode: 'invalid-argument');
  }
  if (coin != 'SOL' && coin != 'USDT') {
    throw const StaffOpsException('invalid-argument', "coin must be 'SOL' or 'USDT'.", detailCode: 'invalid-argument');
  }
  final cents = (amount * 100).round();
  if (!(amount > 0) || (amount * 100 - cents).abs() > 1e-6) {
    throw const StaffOpsException(
      'invalid-argument',
      'amount must be a positive number with at most 2 decimal places.',
      detailCode: 'invalid-argument',
    );
  }
  return {'targetUserId': target, 'method': 'solana', 'amount': cents / 100, 'coin': coin};
}

final RegExp _staffOpsUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  caseSensitive: false,
);

bool isStaffOpsUuid(String key) => _staffOpsUuid.hasMatch(key);

/// UUID required by `createManualWithdrawal` and `processWithdrawal`.
String newStaffOpsUuid() {
  final r = math.Random.secure();
  String hex(int n) => List.generate(n, (_) => r.nextInt(16).toRadixString(16)).join();
  const variants = ['8', '9', 'a', 'b'];
  return '${hex(8)}-${hex(4)}-4${hex(3)}-${variants[r.nextInt(4)]}${hex(3)}-${hex(12)}';
}

void ensureSupportedStaffOpsAction(String action) {
  if (!supportedStaffOpsActions.contains(action)) {
    throw StaffOpsException(
      'failed-precondition',
      'staffOps action "$action" is not a supported contract (known actions: $knownStaffOpsActionsLabel). No request was sent.',
      detailCode: 'SERVER_ACTION_ABSENT',
    );
  }
}

/// Web attestation actually constructed for App Check. Fraud Defense is reCAPTCHA Enterprise.
/// Classic reCAPTCHA v3 is not a value here.
enum AppCheckWebAttestation { recaptchaEnterprise, debug }

/// One of the four Firebase apps this portal already initializes.
///
/// [mintsStaffOpsTokens] is true only for the workspace app. `staffOps` is invoked with that
/// named app, and that same project verifies the ID token and the App Check token.
/// `tranyx-admin-portal` is portal sign-in and Hosting. Its token is not reused for workspace
/// functions.
class PortalFirebaseApp {
  final String alias;
  final String firebaseAppName;
  final String projectId;
  final String appId;
  final bool mintsStaffOpsTokens;

  /// Console registration that was actually reported. This is not a site key.
  /// Only `tranyx-app` is reported registered among the workspace projects.
  /// `tranyx-admin-portal` is a separate Fraud Defense registration and does not mint staffOps tokens.
  final bool appCheckRegistrationReported;

  const PortalFirebaseApp({
    required this.alias,
    required this.firebaseAppName,
    required this.projectId,
    required this.appId,
    required this.mintsStaffOpsTokens,
    required this.appCheckRegistrationReported,
  });
}

const List<PortalFirebaseApp> portalFirebaseApps = [
  PortalFirebaseApp(
    alias: 'admin',
    firebaseAppName: '[DEFAULT]',
    projectId: 'tranyx-admin-portal',
    appId: '1:998364264423:web:f32052956a463360996f42',
    mintsStaffOpsTokens: false,
    appCheckRegistrationReported: true,
  ),
  PortalFirebaseApp(
    alias: 'dev',
    firebaseAppName: 'development',
    projectId: 'tranyx-dev',
    appId: '1:709467070093:web:4d38bcfda904b0d5df4cc4',
    mintsStaffOpsTokens: true,
    appCheckRegistrationReported: false,
  ),
  PortalFirebaseApp(
    alias: 'uat',
    firebaseAppName: 'staging',
    projectId: 'tranyx-uat',
    appId: '1:108125328804:web:f7ada108909ef0a5881d31',
    mintsStaffOpsTokens: true,
    appCheckRegistrationReported: false,
  ),
  PortalFirebaseApp(
    alias: 'prod',
    firebaseAppName: 'production',
    projectId: 'tranyx-app',
    appId: '1:174332525079:web:4ad05af27a88c4ba8f7a52',
    mintsStaffOpsTokens: true,
    appCheckRegistrationReported: true,
  ),
];

const String portalAuthProjectId = 'tranyx-admin-portal';

/// Public Fraud Defense site key for the tranyx-app web app
/// `1:174332525079:web:4ad05af27a88c4ba8f7a52`. Not a secret. Dev and UAT have no key.
const String prodEnterpriseSiteKey = '6LcSphouAAAAAHFEBkUyC0F8wK01xo3FGyrVCjtM';

/// Public Fraud Defense site-key defines. Dev and UAT stay empty. Production defaults to
/// [prodEnterpriseSiteKey] unless a build overrides the dart-define.
/// These are reCAPTCHA Enterprise site keys, never classic reCAPTCHA keys and never secrets.
const Map<String, String> appCheckSiteKeyDefines = {
  'tranyx-dev': 'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_DEV',
  'tranyx-uat': 'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_UAT',
  'tranyx-app': 'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD',
};

/// Resolved App Check setup for one Firebase project. [ready] is false when the client must
/// not call staffOps. Debug tokens are honored only when [emulator] is true.
class AppCheckClientConfig {
  final String projectId;
  final String? defineName;
  final String? siteKey;
  final bool emulator;
  final bool useDebugToken;
  final String? debugToken;
  final AppCheckWebAttestation? attestation;
  final String? blockingReason;

  const AppCheckClientConfig({
    required this.projectId,
    required this.defineName,
    required this.siteKey,
    required this.emulator,
    required this.useDebugToken,
    required this.debugToken,
    required this.attestation,
    required this.blockingReason,
  });

  bool get ready => blockingReason == null;

  /// Reads dart-defines. Tests should call [resolveAppCheckConfig] with explicit strings.
  factory AppCheckClientConfig.forProject(String projectId) {
    return resolveAppCheckConfig(
      projectId: projectId,
      functionsBaseUrl: const String.fromEnvironment('FUNCTIONS_BASE_URL'),
      siteKeysByDefine: const {
        'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_DEV': String.fromEnvironment(
          'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_DEV',
        ),
        'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_UAT': String.fromEnvironment(
          'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_UAT',
        ),
        'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD': String.fromEnvironment(
          'APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD',
          defaultValue: prodEnterpriseSiteKey,
        ),
      },
      debugToken: const String.fromEnvironment('APP_CHECK_DEBUG_TOKEN'),
    );
  }
}

/// Whether a Hosting release may compile the production App Check key.
/// A fixture compile is never allowed through this gate. [message] does not include the key.
class HostingReleaseGate {
  final bool allowed;
  final String message;
  const HostingReleaseGate({required this.allowed, required this.message});
}

HostingReleaseGate evaluateHostingRelease({
  required String prodEnterpriseSiteKey,
  required String debugToken,
  required String functionsBaseUrl,
}) {
  if (functionsBaseUrl.trim().isNotEmpty) {
    return const HostingReleaseGate(
      allowed: false,
      message: 'Release Hosting refused: FUNCTIONS_BASE_URL is set. An emulator base is not a production build. No build/jaspr artifact was produced.',
    );
  }
  if (debugToken.trim().isNotEmpty) {
    return const HostingReleaseGate(
      allowed: false,
      message: 'Release Hosting refused: APP_CHECK_DEBUG_TOKEN is set. Debug tokens are emulator-only and must not be compiled into Hosting. No build/jaspr artifact was produced.',
    );
  }
  if (!isUsableRecaptchaSiteKey(prodEnterpriseSiteKey)) {
    return const HostingReleaseGate(
      allowed: false,
      message: 'Release Hosting refused: APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_PROD is missing or not a usable reCAPTCHA Enterprise site key for tranyx-app web app 1:174332525079:web:4ad05af27a88c4ba8f7a52. No build/jaspr artifact was produced. A fixture compile is not a Hosting release.',
    );
  }
  return const HostingReleaseGate(
    allowed: true,
    message: 'Release App Check site key is present and shaped like a public Enterprise key. This does not prove it is the key registered for tranyx-app.',
  );
}

bool isUsableRecaptchaSiteKey(String raw) {
  if (raw.isEmpty || raw != raw.trim()) return false;
  if (raw.length < 20 || raw.length > 200) return false;
  if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(raw)) return false;
  final lower = raw.toLowerCase();
  const blocked = ['changeme', 'placeholder', 'yoursitekey', 'your-site-key', 'todo', 'insert', 'example', 'xxx'];
  for (final word in blocked) {
    if (lower == word || lower.startsWith('$word-') || lower.startsWith('${word}_')) return false;
  }
  return true;
}

bool isUsableAppCheckDebugToken(String raw) {
  return RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')
          .hasMatch(raw.trim()) &&
      raw.trim() == raw;
}

AppCheckClientConfig resolveAppCheckConfig({
  required String projectId,
  required String functionsBaseUrl,
  required Map<String, String> siteKeysByDefine,
  required String debugToken,
}) {
  final emulator = functionsBaseUrl.trim().isNotEmpty;
  final define = appCheckSiteKeyDefines[projectId];
  final debugOk = isUsableAppCheckDebugToken(debugToken);
  if (define == null) {
    final portal = projectId == portalAuthProjectId;
    return AppCheckClientConfig(
      projectId: projectId,
      defineName: null,
      siteKey: null,
      emulator: emulator,
      useDebugToken: false,
      debugToken: null,
      attestation: null,
      blockingReason: portal
          ? 'Project $portalAuthProjectId is portal sign-in and Hosting. staffOps runs on the selected workspace project (tranyx-dev, tranyx-uat, or tranyx-app) and verifies App Check there. A token from $portalAuthProjectId is not sent. No request was sent and enforcement was not disabled.'
          : 'No Fraud Defense site-key setting is known for Firebase project "$projectId". '
                'Workspace defines: APP_CHECK_RECAPTCHA_ENTERPRISE_SITE_KEY_DEV (tranyx-dev), '
                '_UAT (tranyx-uat), _PROD (tranyx-app). '
                'No staffOps request was sent. App Check enforcement was not disabled.',
    );
  }

  final rawKey = siteKeysByDefine[define] ?? '';
  final keyOk = isUsableRecaptchaSiteKey(rawKey);
  if (emulator && debugOk) {
    return AppCheckClientConfig(
      projectId: projectId,
      defineName: define,
      siteKey: keyOk ? rawKey : null,
      emulator: true,
      useDebugToken: true,
      debugToken: debugToken,
      attestation: AppCheckWebAttestation.debug,
      blockingReason: null,
    );
  }

  final app = _portalApp(projectId);
  final appNote = app == null ? '' : ' Web app ${app.appId}.';
  if (!keyOk) {
    final why = rawKey.trim().isEmpty ? '$define is empty.' : '$define is not a usable reCAPTCHA Enterprise site key.';
    final debugNote = !emulator && debugToken.trim().isNotEmpty
        ? ' APP_CHECK_DEBUG_TOKEN is ignored unless FUNCTIONS_BASE_URL points at an emulator.'
        : emulator && debugToken.trim().isNotEmpty && !debugOk
        ? ' APP_CHECK_DEBUG_TOKEN is set but is not a UUID, so it was not used.'
        : '';
    final registration = app == null
        ? ''
        : !app.mintsStaffOpsTokens
        ? ''
        : app.appCheckRegistrationReported
        ? ' Among tranyx-dev, tranyx-uat, and tranyx-app, only tranyx-app is reported as App Check-registered. Its provider and public site key were not verified for this build, so none is assumed.'
        : ' $projectId is not reported as App Check-registered. No provider or site key is assumed for it.';
    return AppCheckClientConfig(
      projectId: projectId,
      defineName: define,
      siteKey: null,
      emulator: emulator,
      useDebugToken: false,
      debugToken: null,
      attestation: null,
      blockingReason:
          'App Check is not configured for $projectId. staffOps enforces App Check '
          '(ENFORCE_APP_CHECK defaults to true) and this client does not change that. '
          'ReCaptchaEnterpriseProvider is used only when this project\'s public Enterprise site key is supplied. '
          'Classic reCAPTCHA v3 is not used. '
          '$why Pass --dart-define=$define=<the public Enterprise site key for this project>. '
          'Copy that non-secret key from Google Cloud Fraud Defense for project $projectId '
          '(score-based Web key whose domains include this admin origin), the same key registered on that project\'s web app in Firebase App Check. '
          'Do not use a classic reCAPTCHA key, a secret key, or the tranyx-admin-portal Fraud Defense registration. '
          'Docs: https://firebase.google.com/docs/app-check/flutter/recaptcha-enterprise-provider. '
          'No staffOps request was sent.$registration$debugNote$appNote',
    );
  }

  return AppCheckClientConfig(
    projectId: projectId,
    defineName: define,
    siteKey: rawKey,
    emulator: emulator,
    useDebugToken: false,
    debugToken: null,
    attestation: AppCheckWebAttestation.recaptchaEnterprise,
    blockingReason: null,
  );
}

PortalFirebaseApp? _portalApp(String projectId) {
  for (final app in portalFirebaseApps) {
    if (app.projectId == projectId) return app;
  }
  return null;
}

String staffOpsUrl({required String projectId, required String functionsBaseUrl}) {
  final base = functionsBaseUrl.trim();
  if (base.isNotEmpty) {
    final trimmed = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    return '$trimmed/staffOps';
  }
  return 'https://us-central1-$projectId.cloudfunctions.net/staffOps';
}

class StaffOpsHttpRequest {
  final String url;
  final Map<String, String> headers;
  final String body;
  const StaffOpsHttpRequest({required this.url, required this.headers, required this.body});
}

/// Builds the callable HTTP request. Throws before any network I/O when the action, the
/// idempotency key, the ID token, or the App Check token is missing.
StaffOpsHttpRequest prepareStaffOpsCall({
  required String url,
  required String action,
  required String idempotencyKey,
  required Map<String, dynamic> data,
  required String? idToken,
  required String? appCheckToken,
}) {
  ensureSupportedStaffOpsAction(action);
  if (idempotencyKey.trim().isEmpty) {
    throw const StaffOpsException(
      'failed-precondition',
      'staffOps call is missing a stable idempotency key. No request was sent.',
      detailCode: 'IDEMPOTENCY_KEY_REQUIRED',
    );
  }
  if (idToken == null || idToken.isEmpty) {
    throw const StaffOpsException(
      'unauthenticated',
      'You are not signed in to this environment. Sign out and in again.',
    );
  }
  final token = appCheckToken?.trim() ?? '';
  if (token.isEmpty) {
    throw const StaffOpsException(
      'failed-precondition',
      'App Check token is missing. staffOps enforces App Check (ENFORCE_APP_CHECK defaults to true). No request was sent and enforcement was not disabled.',
      detailCode: 'APP_CHECK_TOKEN_MISSING',
    );
  }
  final payload = <String, dynamic>{...data, 'idempotencyKey': idempotencyKey, 'action': action};
  return StaffOpsHttpRequest(
    url: url,
    headers: {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $idToken',
      'X-Firebase-AppCheck': token,
    },
    body: jsonEncode({'data': payload}),
  );
}

String newStaffOpsIdempotencyKey() {
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final r = math.Random.secure();
  return 'so_${DateTime.now().millisecondsSinceEpoch}_${List.generate(10, (_) => chars[r.nextInt(chars.length)]).join()}';
}

/// One stable key per action and target. A settled result drops the key so the next gesture
/// is a new operation. An indeterminate result (network / internal / unavailable) keeps the
/// key so a retry replays instead of applying twice.
class StaffOpsIdempotencyKeys {
  StaffOpsIdempotencyKeys({String Function()? newKey}) : _newKey = newKey ?? newStaffOpsIdempotencyKey;

  final String Function() _newKey;
  final Map<String, String> _keys = {};

  static String _sig(String action, String target) => '$action\n$target';

  String obtain(String action, String target, {String Function()? mint}) =>
      _keys.putIfAbsent(_sig(action, target), mint ?? _newKey);

  void onSettled(String action, String target) {
    _keys.remove(_sig(action, target));
  }

  void onIndeterminate(String action, String target) {
    obtain(action, target);
  }
}

Future<T> withStableStaffOpsKey<T>(
  StaffOpsIdempotencyKeys keys,
  String action,
  String target,
  Future<T> Function(String idempotencyKey) run, {
  String Function()? mint,
}) async {
  final key = keys.obtain(action, target, mint: mint);
  try {
    final value = await run(key);
    keys.onSettled(action, target);
    return value;
  } on StaffOpsException catch (e) {
    if (e.isIndeterminate) {
      keys.onIndeterminate(action, target);
    } else {
      keys.onSettled(action, target);
    }
    rethrow;
  } catch (_) {
    keys.onIndeterminate(action, target);
    rethrow;
  }
}

class BatchClaimItemOutcome {
  final String withdrawalId;
  final bool claimed;
  final String? error;
  final bool retryable;

  const BatchClaimItemOutcome({
    required this.withdrawalId,
    required this.claimed,
    this.error,
    this.retryable = false,
  });
}

class BatchClaimReport {
  final List<BatchClaimItemOutcome> items;
  const BatchClaimReport(this.items);

  int get attempted => items.length;
  int get claimedCount => items.where((item) => item.claimed).length;
  int get failedCount => attempted - claimedCount;
  bool get allClaimed => failedCount == 0 && attempted > 0;

  /// Honest counts. A transport or server error is never described as a successful claim.
  String get summary {
    if (attempted == 0) return 'No waiting cashouts were claimed.';
    final failures = items
        .where((item) => !item.claimed)
        .map((item) => '${item.withdrawalId}: ${item.error ?? 'failed'}')
        .join('; ');
    if (allClaimed) return 'Claimed $claimedCount of $attempted cashout request(s) on the server.';
    if (claimedCount == 0) return 'Claimed 0 of $attempted. $failures';
    return 'Claimed $claimedCount of $attempted. $failedCount failed. $failures';
  }
}

/// Calls [claim] once per id. [claim] must perform the server call. Exceptions become
/// failed items; they are not counted as claimed.
Future<BatchClaimReport> executeBatchClaims({
  required List<String> withdrawalIds,
  required StaffOpsIdempotencyKeys keys,
  required Future<void> Function(String withdrawalId, String idempotencyKey) claim,
}) async {
  final items = <BatchClaimItemOutcome>[];
  for (final id in withdrawalIds) {
    final key = keys.obtain('claimWithdrawal', id);
    try {
      await claim(id, key);
      keys.onSettled('claimWithdrawal', id);
      items.add(BatchClaimItemOutcome(withdrawalId: id, claimed: true));
    } on StaffOpsException catch (e) {
      if (e.isIndeterminate) {
        keys.onIndeterminate('claimWithdrawal', id);
      } else {
        keys.onSettled('claimWithdrawal', id);
      }
      items.add(
        BatchClaimItemOutcome(
          withdrawalId: id,
          claimed: false,
          error: e.message,
          retryable: e.isIndeterminate,
        ),
      );
    } catch (e) {
      keys.onIndeterminate('claimWithdrawal', id);
      items.add(
        BatchClaimItemOutcome(
          withdrawalId: id,
          claimed: false,
          error: e.toString(),
          retryable: true,
        ),
      );
    }
  }
  return BatchClaimReport(items);
}

/// Queued cashout statuses the queue shows as waiting for an agent.
/// PENDING_REVIEW is what older clients saved. It is claimable.
const claimableWithdrawalStatuses = {
  'WAITING_FOR_AGENT',
  'PENDING_REVIEW',
  'REQUESTED',
  'OPEN',
  'PENDING',
};

/// Statuses that mean an agent has actually taken the order.
const activeWithdrawalClaimStatuses = {
  'AWAITING_AGENT_PAYMENT',
  'CLAIMED',
  'IN_PROGRESS',
};

enum WithdrawalClaimDecision { claim, alreadyMine, claimedByOther, notClaimable }

/// Same canonical form as `functions/src/claim_decision.ts` in the workspace repo.
String canonicalWithdrawalStatus(String raw) {
  final compact = raw.trim().toUpperCase().replaceAll(RegExp(r'[\s-]+'), '_');
  if (compact == 'PENDINGREVIEW') return 'PENDING_REVIEW';
  if (compact == 'WAITING_AGENT' || compact == 'WAITINGFORAGENT') return 'WAITING_FOR_AGENT';
  if (compact == 'AWAITING_AGENT' || compact == 'AWAITINGAGENTPAYMENT') return 'AWAITING_AGENT_PAYMENT';
  return compact;
}

/// First non-empty of status, p2pStatus, state. A missing status is not treated as waiting.
String withdrawalStatusFromMap(Map<String, dynamic> map) {
  for (final key in ['status', 'p2pStatus', 'state']) {
    final value = map[key];
    if (value == null) continue;
    final text = value.toString().trim();
    if (text.isEmpty || text.toLowerCase() == 'null') continue;
    return text;
  }
  return '';
}

/// Claimable when the status is still queued. A leftover agentId on a queued status
/// is not a claim. The block fires only when an in-progress status is held by someone else.
WithdrawalClaimDecision decideWithdrawalClaim({
  required String rawStatus,
  String? agentId,
  String? callerUid,
}) {
  final status = canonicalWithdrawalStatus(rawStatus);
  final agent = agentId?.trim() ?? '';
  final caller = callerUid?.trim() ?? '';
  final heldByOther = agent.isNotEmpty && agent != caller;
  if (activeWithdrawalClaimStatuses.contains(status)) {
    if (heldByOther) return WithdrawalClaimDecision.claimedByOther;
    if (agent.isNotEmpty && agent == caller) return WithdrawalClaimDecision.alreadyMine;
    return WithdrawalClaimDecision.claim;
  }
  if (claimableWithdrawalStatuses.contains(status)) return WithdrawalClaimDecision.claim;
  return WithdrawalClaimDecision.notClaimable;
}

/// Where the displayed recipient address came from.
enum RecipientWalletTrust { missing, invalid, conflict, request, connected }

class RecipientWalletAssessment {
  final RecipientWalletTrust trust;
  final String? address;
  final String? copyableAddress;
  final bool blocksDisbursement;
  final String message;

  const RecipientWalletAssessment({
    required this.trust,
    required this.address,
    required this.copyableAddress,
    required this.blocksDisbursement,
    required this.message,
  });

  bool get valid => copyableAddress != null;
}

bool looksLikeSolanaAddress(String value) => RegExp(r'^[1-9A-HJ-NP-Za-km-z]{32,44}$').hasMatch(value);

String? _nonEmpty(dynamic value) {
  if (value == null) return null;
  final text = value.toString().trim();
  if (text.isEmpty || text.toLowerCase() == 'null') return null;
  return text;
}

const _requestWalletKeys = [
  'walletPublicKey',
  'walletAddress',
  'solanaWalletAddress',
  'destinationWallet',
  'recipientWalletAddress',
  'recipientSolanaWallet',
  'payoutWallet',
  'recipientWallet',
];

bool withdrawalPaysToSolana(Map<String, dynamic> withdrawal) {
  final blob = [
    withdrawal['method'],
    withdrawal['payoutMethod'],
    withdrawal['paymentMethod'],
    withdrawal['originRail'],
    withdrawal['type'],
  ].where((value) => value != null).join(' ').toLowerCase();
  return blob.contains('solana') ||
      blob.contains('usdt') ||
      blob.contains('crypto') ||
      blob.contains('onchain') ||
      blob.contains('on_chain') ||
      blob.contains('spl');
}

/// The user's connected wallet. `walletPublicKey` wins. A different alias is not used in its place.
/// When `walletPublicKey` is empty, one agreeing alias is used. Disagreeing aliases yield null.
String? connectedSolanaWallet(Map<String, dynamic>? user) {
  if (user == null) return null;
  final linked = _nonEmpty(user['walletPublicKey']);
  final aliases = <String>[];
  for (final key in ['solanaWalletAddress', 'walletAddress']) {
    final value = _nonEmpty(user[key]);
    if (value != null && !aliases.contains(value)) aliases.add(value);
  }
  if (linked != null) {
    if (aliases.any((alias) => alias != linked)) return null;
    return linked;
  }
  if (aliases.length == 1) return aliases.single;
  return null;
}

bool _connectedWalletConflicts(Map<String, dynamic>? user) {
  if (user == null) return false;
  final linked = _nonEmpty(user['walletPublicKey']);
  final aliases = <String>[];
  for (final key in ['solanaWalletAddress', 'walletAddress']) {
    final value = _nonEmpty(user[key]);
    if (value != null && !aliases.contains(value)) aliases.add(value);
  }
  if (linked != null) return aliases.any((alias) => alias != linked);
  return aliases.length > 1;
}

/// Prefer an address saved on the withdrawal. If the request has none, use the user's
/// connected wallet. An invalid or conflicting request address is never replaced.
RecipientWalletAssessment assessRecipientWallet({
  required Map<String, dynamic> withdrawal,
  Map<String, dynamic>? connectedUser,
}) {
  final paysToSolana = withdrawalPaysToSolana(withdrawal);
  final recorded = <String>[];
  for (final key in _requestWalletKeys) {
    final value = _nonEmpty(withdrawal[key]);
    if (value != null && !recorded.contains(value)) recorded.add(value);
  }
  final connected = connectedSolanaWallet(connectedUser);

  if (recorded.length > 1) {
    return const RecipientWalletAssessment(
      trust: RecipientWalletTrust.conflict,
      address: null,
      copyableAddress: null,
      blocksDisbursement: true,
      message:
          'This withdrawal stores more than one wallet address. No address was substituted. Do not mark the payout disbursed until the request has one valid recipient.',
    );
  }
  if (recorded.length == 1) {
    final only = recorded.single;
    if (!looksLikeSolanaAddress(only)) {
      return RecipientWalletAssessment(
        trust: RecipientWalletTrust.invalid,
        address: only,
        copyableAddress: null,
        blocksDisbursement: true,
        message:
            'The wallet address saved on this withdrawal is not a valid Solana address. It was not replaced with another address. Do not mark the payout disbursed.',
      );
    }
    final differs = connected != null && connected != only;
    return RecipientWalletAssessment(
      trust: RecipientWalletTrust.request,
      address: only,
      copyableAddress: only,
      blocksDisbursement: false,
      message: differs
          ? 'Saved on the withdrawal request. The connected wallet is different and was not substituted.'
          : 'Saved on the withdrawal request.',
    );
  }

  if (_connectedWalletConflicts(connectedUser)) {
    return RecipientWalletAssessment(
      trust: RecipientWalletTrust.conflict,
      address: null,
      copyableAddress: null,
      blocksDisbursement: paysToSolana,
      message:
          'The connected wallet fields on this user disagree. No address was substituted. Do not mark a Solana payout disbursed.',
    );
  }
  if (connected == null) {
    return RecipientWalletAssessment(
      trust: RecipientWalletTrust.missing,
      address: null,
      copyableAddress: null,
      blocksDisbursement: paysToSolana,
      message: paysToSolana
          ? 'No Solana wallet is saved on this withdrawal or on the user\'s connected wallet. Do not mark the payout disbursed.'
          : 'No Solana wallet is saved on this withdrawal or on the user\'s connected wallet.',
    );
  }
  if (!looksLikeSolanaAddress(connected)) {
    return RecipientWalletAssessment(
      trust: RecipientWalletTrust.invalid,
      address: connected,
      copyableAddress: null,
      blocksDisbursement: paysToSolana,
      message: paysToSolana
          ? 'The connected wallet is not a valid Solana address. It was not replaced. Do not mark the payout disbursed.'
          : 'The connected wallet is not a valid Solana address.',
    );
  }
  return RecipientWalletAssessment(
    trust: RecipientWalletTrust.connected,
    address: connected,
    copyableAddress: connected,
    blocksDisbursement: false,
    message: 'Taken from the user\'s connected wallet. None was saved on the withdrawal.',
  );
}
