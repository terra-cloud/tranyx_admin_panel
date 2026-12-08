import 'dart:io';

import 'package:tranyx_admin_portal/core/models/qna_message.dart';

/// `dart run test/qna_message_test.dart`
void main() {
  var failed = 0;
  void check(String name, bool ok) {
    print('${ok ? 'PASS' : 'FAIL'}  $name');
    if (!ok) failed++;
  }

  final rental = QnaMessage.fromMap('q1', {
    'uid': 'u1',
    'name': 'Ana',
    'text': 'Is the car available on Friday?',
    'answer': 'Yes.',
    'createdAt': 1700000000000,
  });
  check(
    'rental and property questions use name, text, and answer',
    rental.senderName == 'Ana' &&
        rental.text == 'Is the car available on Friday?' &&
        rental.reply == 'Yes.' &&
        rental.sub == 'questions' &&
        rental.createdAt == 1700000000000,
  );

  final webRental = QnaMessage.fromMap('q-web', {
    'name': 'Dana',
    'text': 'Is GPS included?',
    'answer': null,
    'createdAt': _Stamp(1690000000000),
  });
  check(
    'web timestamp is read and a null answer is not a reply',
    webRental.senderName == 'Dana' &&
        webRental.text == 'Is GPS included?' &&
        webRental.reply == null &&
        webRental.createdAt == 1690000000000,
  );

  final job = QnaMessage.fromMap('q2', {
    'authorName': 'Ben',
    'questionText': 'Bring your own paint?',
    'answerText': '',
    'createdAt': 5,
  });
  check(
    'job questions use authorName and questionText; a blank answer is no reply',
    job.senderName == 'Ben' && job.text == 'Bring your own paint?' && job.reply == null && job.createdAt == 5,
  );

  final legacy = QnaMessage.fromMap(
    'q3',
    {'senderName': 'Cy', 'question': 'Pets?', 'reply': 'No pets', 'createdAt': 3000},
    sub: 'qna',
  );
  check(
    'legacy qna docs keep their subcollection and reply field',
    legacy.sub == 'qna' && legacy.reply == 'No pets' && legacy.text == 'Pets?' && legacy.senderName == 'Cy',
  );

  final bare = QnaMessage.fromMap('q4', {});
  check(
    'missing fields do not invent a question',
    bare.text == '' && bare.reply == null && bare.senderName == 'User' && bare.createdAt == 0,
  );

  check(
    'reply field matches the app that reads it',
    QnaMessage.replyField('rentals', 'questions') == 'answer' &&
        QnaMessage.replyField('properties', 'questions') == 'answer' &&
        QnaMessage.replyField('jobs', 'questions') == 'answerText' &&
        QnaMessage.replyField('rentals', 'qna') == 'reply',
  );

  final rentalPatch = QnaMessage.replyPatch('rentals', 'questions', 'Host said yes', answeredAt: 9);
  final jobPatch = QnaMessage.replyPatch('jobs', 'questions', 'Materials are on site', answeredAt: 9);
  check(
    'a reply updates only that question answer field',
    rentalPatch.length == 2 &&
        rentalPatch['answer'] == 'Host said yes' &&
        !rentalPatch.containsKey('answerText') &&
        jobPatch['answerText'] == 'Materials are on site' &&
        !jobPatch.containsKey('answer'),
  );

  final rentalPost = QnaMessage.newQuestionFields(
    'properties',
    'Is parking free?',
    senderName: 'Admin Support',
    createdAt: 11,
  );
  final jobPost = QnaMessage.newQuestionFields(
    'jobs',
    'When can you start?',
    senderName: 'Admin Support',
    createdAt: 11,
  );
  check(
    'a new post uses the customer question shape',
    rentalPost['name'] == 'Admin Support' &&
        rentalPost['text'] == 'Is parking free?' &&
        rentalPost['answer'] == null &&
        jobPost['authorName'] == 'Admin Support' &&
        jobPost['questionText'] == 'When can you start?' &&
        jobPost['answerText'] == null,
  );

  final merged = QnaMessage.merge([rental, job], [legacy]);
  check(
    'questions and legacy docs group by time with each reply still on its question',
    merged.map((m) => m.id).toList().join(',') == 'q2,q3,q1' &&
        merged.firstWhere((m) => m.id == 'q1').reply == 'Yes.' &&
        merged.firstWhere((m) => m.id == 'q2').reply == null &&
        merged.firstWhere((m) => m.id == 'q3').reply == 'No pets',
  );
  check('an empty listing stays empty', QnaMessage.merge(const [], const []).isEmpty);

  if (failed > 0) {
    print('$failed failed');
    exit(1);
  }
  print('All qna_message checks passed');
}

class _Stamp {
  final int millisecondsSinceEpoch;
  _Stamp(this.millisecondsSinceEpoch);
}
