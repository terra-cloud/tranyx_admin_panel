import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:http/http.dart' as http;

import '../access/staff_access_sync.dart';
import 'staff_ops_contract.dart';
import 'staff_ops_errors.dart';

export 'staff_ops_contract.dart';
export 'staff_ops_errors.dart';

/// Calls the workspace `staffOps` Cloud Function.
///
/// Sends the staff ID token from [app]. [app] is the selected workspace app
/// (`development`, `staging`, or `production`), and the callable URL is that
/// same project's `staffOps`. The default `tranyx-admin-portal` app is not used
/// here: its ID token would not verify on the workspace function.
///
/// reCAPTCHA Enterprise App Check is not activated and no App Check header is sent.
/// Prod Cloud Functions currently run with `ENFORCE_APP_CHECK=false`.
///
/// A 401 is retried once with a refreshed ID token. A second 401 is returned as
/// a failure, not a success. Staff and admin authorization remains the workspace
/// function's custom-claims check.
Future<Map<String, dynamic>> callStaffOps(
  FirebaseApp app,
  String action,
  Map<String, dynamic> data, {
  required String idempotencyKey,
  Duration timeout = const Duration(seconds: 70),
}) async {
  ensureSupportedStaffOpsAction(action);
  if (idempotencyKey.trim().isEmpty) {
    throw const StaffOpsException(
      'failed-precondition',
      'staffOps call is missing a stable idempotency key. No request was sent.',
      detailCode: 'IDEMPOTENCY_KEY_REQUIRED',
    );
  }

  final user = FirebaseAuth.instanceFor(app: app).currentUser;
  if (user == null) {
    throw const StaffOpsException(
      'unauthenticated',
      'You are not signed in to this environment. Sign out and in again.',
    );
  }

  const functionsBaseUrl = String.fromEnvironment('FUNCTIONS_BASE_URL');
  final url = staffOpsUrl(projectId: app.options.projectId, functionsBaseUrl: functionsBaseUrl);

  Future<http.Response> post(String idToken) {
    final prepared = prepareStaffOpsCall(
      url: url,
      action: action,
      idempotencyKey: idempotencyKey,
      data: data,
      idToken: idToken,
    );
    return http.post(Uri.parse(prepared.url), headers: prepared.headers, body: prepared.body).timeout(timeout);
  }

  http.Response res;
  try {
    final idToken = await user.getIdToken();
    if (idToken == null || idToken.isEmpty) {
      throw const StaffOpsException(
        'unauthenticated',
        'You are not signed in to this environment. Sign out and in again.',
      );
    }
    res = await post(idToken);
    if (res.statusCode == 401) {
      final refreshed = await user.getIdToken(true);
      if (refreshed == null || refreshed.isEmpty) {
        throw const StaffOpsException(
          'unauthenticated',
          'You are not signed in to this environment. Sign out and in again.',
        );
      }
      res = await post(refreshed);
    }
  } on StaffOpsException {
    rethrow;
  } catch (_) {
    throw const StaffOpsException(
      'network',
      'The staff operations service could not be reached. Check your connection, or that the Cloud Functions are deployed for this environment, then try again.',
    );
  }

  return parseStaffOpsResponse(res.statusCode, res.body);
}

/// Calls a workspace HTTPS callable other than `staffOps` (for example `syncStaffAccess`).
/// Uses the selected workspace app's ID token. The body is sent as the callable
/// `data` object and is not treated as a staffOps action.
Future<Map<String, dynamic>> callWorkspaceCallable(
  FirebaseApp app,
  String functionName,
  Map<String, dynamic> data, {
  Duration timeout = const Duration(seconds: 70),
}) async {
  final user = FirebaseAuth.instanceFor(app: app).currentUser;
  if (user == null) {
    throw const StaffOpsException(
      'unauthenticated',
      'You are not signed in to this environment. Sign out and in again.',
    );
  }
  const functionsBaseUrl = String.fromEnvironment('FUNCTIONS_BASE_URL');
  final url = callableUrl(
    projectId: app.options.projectId,
    functionsBaseUrl: functionsBaseUrl,
    functionName: functionName,
  );

  Future<http.Response> post(String idToken) {
    return http
        .post(
          Uri.parse(url),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $idToken',
          },
          body: jsonEncode({'data': data}),
        )
        .timeout(timeout);
  }

  http.Response res;
  try {
    final idToken = await user.getIdToken();
    if (idToken == null || idToken.isEmpty) {
      throw const StaffOpsException(
        'unauthenticated',
        'You are not signed in to this environment. Sign out and in again.',
      );
    }
    res = await post(idToken);
    if (res.statusCode == 401) {
      final refreshed = await user.getIdToken(true);
      if (refreshed == null || refreshed.isEmpty) {
        throw const StaffOpsException(
          'unauthenticated',
          'You are not signed in to this environment. Sign out and in again.',
        );
      }
      res = await post(refreshed);
    }
  } on StaffOpsException {
    rethrow;
  } catch (_) {
    throw const StaffOpsException(
      'network',
      'The workspace function could not be reached. It may not be deployed for this environment yet.',
    );
  }
  return parseStaffOpsResponse(res.statusCode, res.body);
}

/// Calls workspace `staffKyc` on the selected environment (`tranyx-dev`, `tranyx-uat`, or
/// `tranyx-app`) with that app's staff ID token.
Future<Map<String, dynamic>> callStaffKyc(
  FirebaseApp app,
  Map<String, dynamic> data, {
  Duration timeout = const Duration(seconds: 70),
}) {
  final action = data['action']?.toString() ?? '';
  ensureSupportedStaffKycAction(action);
  return callWorkspaceCallable(app, staffKycCallable, data, timeout: timeout);
}

Future<KycScreeningLookup> staffKycGetScreening(FirebaseApp app, String uid) async {
  final result = await callStaffKyc(app, staffKycGetScreeningData(uid));
  return parseStaffKycGetScreening(result);
}

Future<Map<String, KycScreeningDoc?>> staffKycGetScreenings(FirebaseApp app, List<String> uids) async {
  final merged = <String, KycScreeningDoc?>{};
  for (final chunk in chunkStaffKycUids(uids)) {
    final result = await callStaffKyc(app, staffKycGetScreeningsData(chunk));
    merged.addAll(parseStaffKycGetScreenings(result));
  }
  return merged;
}

Future<KycScreeningDoc> staffKycRescreen(
  FirebaseApp app,
  String uid, {
  String? section,
  KycScreeningDoc? previous,
}) async {
  final result = await callStaffKyc(
    app,
    staffKycRescreenData(uid, section: section),
    timeout: const Duration(seconds: 120),
  );
  return parseStaffKycRescreen(result, previous: previous);
}

Future<KycDocumentUrls> staffKycGetDocumentUrls(FirebaseApp app, String uid) async {
  final result = await callStaffKyc(app, staffKycGetDocumentUrlsData(uid));
  return KycDocumentUrls.fromMap(result);
}
