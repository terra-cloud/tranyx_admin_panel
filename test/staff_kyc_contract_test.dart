import 'dart:io';

import 'package:tranyx_admin_portal/core/access/staff_access_sync.dart';
import 'package:tranyx_admin_portal/core/services/staff_ops_contract.dart';
import 'package:tranyx_admin_portal/core/services/staff_ops_errors.dart';

/// `dart run test/staff_kyc_contract_test.dart`
///
/// Deterministic checks for the workspace `staffKyc` payload and response parsers.
/// No Firebase, Firestore, or network.
void main() {
  var failed = 0;
  void check(String name, bool ok) {
    print('${ok ? 'PASS' : 'FAIL'}  $name');
    if (!ok) failed++;
  }

  StaffOpsException? thrown(void Function() run) {
    try {
      run();
    } on StaffOpsException catch (e) {
      return e;
    }
    return null;
  }

  {
    final one = staffKycGetScreeningData(' user_1 ');
    check(
      'getScreening body is the staffKyc contract',
      one.length == 2 && one['action'] == 'getScreening' && one['uid'] == 'user_1',
    );

    final batch = staffKycGetScreeningsData(['uid1', ' uid2 ', 'uid1']);
    check(
      'getScreenings body keeps unique valid uids',
      batch['action'] == 'getScreenings' &&
          (batch['uids'] as List).length == 2 &&
          (batch['uids'] as List).first == 'uid1' &&
          (batch['uids'] as List).last == 'uid2',
    );

    final both = staffKycRescreenData('user_1');
    final section = staffKycRescreenData('user_1', section: 'idVerification');
    check(
      'rescreen omits section unless one is requested',
      both.length == 2 &&
          both['action'] == 'rescreen' &&
          !both.containsKey('section') &&
          section['section'] == 'idVerification',
    );

    final urls = staffKycGetDocumentUrlsData('user_1');
    check(
      'getDocumentUrls body is uid plus action',
      urls.length == 2 && urls['action'] == 'getDocumentUrls' && urls['uid'] == 'user_1',
    );

    check(
      'an invalid uid is refused before a request',
      thrown(() => staffKycGetScreeningData('bad/uid')) != null &&
          thrown(() => staffKycRescreenData('user_1', section: 'selfie')) != null &&
          thrown(() => staffKycGetScreeningsData(const [])) != null,
    );

    final overCap = List<String>.generate(51, (i) => 'uid$i');
    check(
      'a single getScreenings payload cannot exceed 50 uids',
      thrown(() => staffKycGetScreeningsData(overCap)) != null,
    );
  }

  {
    final uids = List<String>.generate(51, (i) => 'uid$i');
    final chunks = chunkStaffKycUids(uids);
    check(
      'queue lookup chunks at 50 uids',
      chunks.length == 2 && chunks.first.length == 50 && chunks.last.length == 1 && chunks.last.single == 'uid50',
    );
    check(
      'chunking drops invalid and duplicate uids',
      chunkStaffKycUids(['ok', 'bad/uid', 'ok', 'also_ok']).single.join(',') == 'ok,also_ok',
    );
    check('an empty queue produces no staffKyc batches', chunkStaffKycUids(const []).isEmpty);
  }

  {
    final completed = parseStaffKycGetScreening({
      'uid': 'user1',
      'screening': {
        'uid': 'user1',
        'updatedAt': 1800000000000,
        'idVerification': {
          'status': 'completed',
          'riskLevel': 'low',
          'recommendedAction': 'approve_candidate',
          'confidence': 0.91,
          'extracted': {
            'fullName': 'Ana Cruz',
            'idType': "Driver's License",
            'idNumber': 'N01',
            'expiryDate': '2030-01-01',
          },
          'checks': {'nameMatch': true, 'legible': true, 'faceMatch': null},
          'flags': <String>[],
          'summary': 'ID fields match the submission.',
          'model': 'gemini-3.6-flash',
          'screenedAt': 1800000000000,
          'mediaHash': 'abc',
        },
        'backgroundCheck': {
          'status': 'completed',
          'riskLevel': 'medium',
          'recommendedAction': 'manual_review',
          'confidence': 91,
          'extracted': {'fullName': 'Ana Cruz'},
          'checks': {'notExpired': false},
          'flags': ['expiry_mismatch'],
          'summary': 'Clearance expiry needs a human check.',
        },
      },
    });
    check(
      'getScreening parses a completed verdict and a percentage confidence',
      completed.screening != null &&
          completed.screening!.idVerification!.recommendedAction == 'approve_candidate' &&
          completed.screening!.idVerification!.confidence == 0.91 &&
          completed.screening!.backgroundCheck!.confidence == 0.91 &&
          completed.screening!.backgroundCheck!.flags.contains('expiry_mismatch') &&
          completed.screening!.backgroundCheck!.checks['notExpired'] == false,
    );
    check(
      'queue badge uses the worse completed risk',
      kycScreeningQueueBadge(completed.screening, loaded: true) == 'medium',
    );

    final missing = parseStaffKycGetScreening({'uid': 'user1', 'screening': null});
    check(
      'a missing screening stays pending',
      missing.screening == null && kycScreeningQueueBadge(null, loaded: true) == 'pending',
    );

    final failed = parseStaffKycGetScreening({
      'uid': 'user1',
      'screening': {
        'uid': 'user1',
        'idVerification': {
          'status': 'failed',
          'riskLevel': 'high',
          'recommendedAction': 'manual_review',
          'confidence': 0,
          'extracted': {'fullName': '', 'idType': '', 'idNumber': '', 'expiryDate': ''},
          'checks': <String, dynamic>{},
          'flags': ['screening_failed'],
          'summary': 'Automated screening could not finish. A staff reviewer should inspect the documents.',
          'error': 'gemini-json',
        },
      },
    });
    check(
      'a failed verdict keeps the error and never looks like an approval',
      failed.screening!.idVerification!.isFailed &&
          failed.screening!.idVerification!.error == 'gemini-json' &&
          failed.screening!.idVerification!.recommendedAction == 'manual_review' &&
          failed.screening!.idVerification!.extracted.isEmpty &&
          kycScreeningQueueBadge(failed.screening, loaded: true) == 'failed',
    );
  }

  {
    final batch = parseStaffKycGetScreenings({
      'screenings': {
        'uid1': {
          'uid': 'uid1',
          'idVerification': {
            'status': 'completed',
            'riskLevel': 'low',
            'recommendedAction': 'approve_candidate',
            'confidence': 0.8,
            'extracted': {'fullName': 'Ana'},
            'checks': {'nameMatch': true},
            'flags': <String>[],
            'summary': 'ok',
          },
        },
        'uid2': null,
      },
    });
    check(
      'batch lookup keeps a screening and a null miss',
      batch['uid1']?.idVerification?.riskLevel == 'low' && batch.containsKey('uid2') && batch['uid2'] == null,
    );

    final merged = <String, KycScreeningDoc?>{};
    for (final chunk in chunkStaffKycUids(List<String>.generate(51, (i) => 'uid$i'))) {
      final fake = <String, dynamic>{
        'screenings': {
          for (final uid in chunk) uid: uid == 'uid50' ? null : {'uid': uid},
        },
      };
      merged.addAll(parseStaffKycGetScreenings(fake));
    }
    check(
      'chunked batch lookup merges every uid including a trailing null',
      merged.length == 51 && merged['uid0'] != null && merged['uid50'] == null,
    );
  }

  {
    final previous = KycScreeningDoc.fromMap('user1', {
      'uid': 'user1',
      'idVerification': {
        'status': 'completed',
        'riskLevel': 'low',
        'recommendedAction': 'approve_candidate',
        'confidence': 0.9,
        'summary': 'old id',
      },
      'backgroundCheck': {
        'status': 'completed',
        'riskLevel': 'medium',
        'recommendedAction': 'manual_review',
        'confidence': 0.4,
        'summary': 'old bg',
      },
    });
    final refreshed = parseStaffKycRescreen({
      'uid': 'user1',
      'idVerification': {
        'status': 'completed',
        'riskLevel': 'high',
        'recommendedAction': 'reject_candidate',
        'confidence': 0.77,
        'summary': 'fresh id',
        'flags': ['name_mismatch'],
      },
    }, previous: previous);
    check(
      'rescreen refreshes the requested section and keeps the other verdict',
      refreshed.idVerification!.riskLevel == 'high' &&
          refreshed.idVerification!.summary == 'fresh id' &&
          refreshed.backgroundCheck!.summary == 'old bg',
    );
  }

  {
    final signed = KycDocumentUrls.fromMap({
      'uid': 'user1',
      'expiresAt': 1800000300000,
      'idVerification': {
        'frontUrl': 'https://storage.googleapis.com/tranyx-app.firebasestorage.app/kyc_private/user1/id_front.png?X-Goog-Signature=test',
        'backUrl': null,
        'selfieUrl': 'https://storage.googleapis.com/tranyx-app.firebasestorage.app/kyc_private/user1/selfie.png?X-Goog-Signature=test',
      },
      'backgroundCheck': {
        'documentUrl': 'https://firebasestorage.googleapis.com/v0/b/tranyx-app.firebasestorage.app/o/uploads%2Fuser1%2Fclearance.png?alt=media&token=abc',
      },
    });
    check(
      'getDocumentUrls keeps signed private URLs and a legacy https URL',
      signed.expiresAt == 1800000300000 &&
          signed.frontUrl!.contains('X-Goog-Signature=test') &&
          signed.backUrl == null &&
          signed.documentUrl!.contains('uploads%2Fuser1%2Fclearance.png'),
    );
    check(
      'a private path is never used as a display URL',
      resolveKycDisplayUrl(
                signedUrl: signed.frontUrl,
                storedRef: 'kyc_private/user1/id_front.png',
              ) ==
              signed.frontUrl &&
          resolveKycDisplayUrl(storedRef: 'kyc_private/user1/id_front.png') == null &&
          resolveKycDisplayUrl(
            storedRef: 'https://firebasestorage.googleapis.com/v0/b/tranyx-app.firebasestorage.app/o/uploads%2Fuser1%2Fid.png?alt=media',
          )!.startsWith('https://') &&
          isPrivateKycMediaRef('kyc_private/user1/id_front.png'),
    );
    check(
      'a non-https signed value is dropped',
      KycDocumentUrls.fromMap({
            'uid': 'user1',
            'idVerification': {'frontUrl': 'kyc_private/user1/id_front.png'},
            'backgroundCheck': {'documentUrl': null},
          }).frontUrl ==
          null,
    );
  }

  {
    check(
      'confidence accepts 0..1 and 0..100',
      normalizeKycConfidence(0.91) == 0.91 &&
          normalizeKycConfidence(91) == 0.91 &&
          formatKycConfidence(0.91) == '91%' &&
          normalizeKycConfidence('nope') == 0,
    );
    check(
      'undeployed or unreachable staffKyc is treated as unavailable',
      isStaffKycUnavailable(
            const StaffOpsException('network', 'The staff operations service is not deployed for this environment.'),
          ) &&
          isStaffKycUnavailable(const StaffOpsException('unavailable', 'busy')) &&
          !isStaffKycUnavailable(const StaffOpsException('permission-denied', 'Staff access required.')),
    );
    check(
      'staffKyc stays on the selected workspace project',
      callableUrl(projectId: 'tranyx-dev', functionsBaseUrl: '', functionName: staffKycCallable) ==
              'https://us-central1-tranyx-dev.cloudfunctions.net/staffKyc' &&
          callableUrl(projectId: 'tranyx-uat', functionsBaseUrl: '', functionName: staffKycCallable) ==
              'https://us-central1-tranyx-uat.cloudfunctions.net/staffKyc' &&
          callableUrl(projectId: 'tranyx-app', functionsBaseUrl: '', functionName: staffKycCallable) ==
              'https://us-central1-tranyx-app.cloudfunctions.net/staffKyc',
    );

    final service = File('lib/core/services/staff_ops_service.dart').readAsStringSync();
    final page = File('lib/pages/kyc.dart').readAsStringSync();
    check(
      'the client reuses the workspace callable path for staffKyc',
      service.contains("callWorkspaceCallable(app, staffKycCallable, data") &&
          service.contains('staffKycGetScreenings') &&
          service.contains('staffKycRescreen') &&
          service.contains('staffKycGetDocumentUrls') &&
          !service.contains('tranyx-admin-portal.cloudfunctions.net/staffKyc'),
    );
    check(
      'the KYC desk loads signed URLs, queue badges, and a re-screen action',
      page.contains('staffKycGetScreenings') &&
          page.contains('staffKycGetDocumentUrls') &&
          page.contains('Re-screen with AI') &&
          page.contains('staffKycUnavailableMessage') &&
          page.contains('resolveKycDisplayUrl'),
    );
  }

  if (failed > 0) {
    print('$failed failed');
    exit(1);
  }
  print('All staff_kyc_contract checks passed');
}
