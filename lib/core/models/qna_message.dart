/// A public question on one listing.
///
/// Web and mobile write `{rentals|properties|jobs}/{listingId}/questions`.
/// Rentals and properties use `name`, `text`, and `answer`. Jobs use
/// `authorName`, `questionText`, and `answerText`. The answer lives on the
/// same document as the question. `qna` is a legacy subcollection this portal
/// used to write; it is not where the customer apps store Q&A.
class QnaMessage {
  final String id;
  final String senderName;
  final String text;
  final int createdAt;
  final String? reply;

  /// `questions` or `qna`. Remove and reply hit this subcollection only.
  final String sub;

  const QnaMessage({
    required this.id,
    required this.senderName,
    required this.text,
    required this.createdAt,
    this.reply,
    this.sub = 'questions',
  });

  /// Field the app that owns [sub] reads the answer from.
  static String replyField(String collection, String sub) =>
      sub == 'qna' ? 'reply' : (collection == 'jobs' ? 'answerText' : 'answer');

  static Map<String, dynamic> replyPatch(
    String collection,
    String sub,
    String text, {
    required int answeredAt,
  }) {
    return {
      replyField(collection, sub): text,
      'answeredAt': answeredAt,
    };
  }

  /// Shape a newly posted public question so the customer app can read it.
  static Map<String, dynamic> newQuestionFields(
    String collection,
    String text, {
    required String senderName,
    required int createdAt,
  }) {
    if (collection == 'jobs') {
      return {
        'authorName': senderName,
        'questionText': text,
        'answerText': null,
        'createdAt': createdAt,
      };
    }
    return {
      'name': senderName,
      'text': text,
      'answer': null,
      'createdAt': createdAt,
    };
  }

  /// Questions first, then legacy `qna` docs, ordered by time. Nothing is added
  /// when both sides are empty.
  static List<QnaMessage> merge(Iterable<QnaMessage> questions, Iterable<QnaMessage> legacy) {
    return [...questions, ...legacy]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  factory QnaMessage.fromMap(String id, Map<String, dynamic> map, {String sub = 'questions'}) {
    String firstText(List<String> keys) {
      for (final key in keys) {
        final value = map[key];
        if (value is String && value.trim().isNotEmpty) return value;
      }
      return '';
    }

    final reply = firstText(['answerText', 'answer', 'reply']);
    final name = firstText(['authorName', 'name', 'senderName', 'userName']);
    return QnaMessage(
      id: id,
      senderName: name.isEmpty ? 'User' : name,
      text: firstText(['questionText', 'text', 'question']),
      createdAt: readEpochMillis(map['createdAt']),
      reply: reply.isEmpty ? null : reply,
      sub: sub,
    );
  }
}

/// Mobile stores epoch millis. Web rental and property questions store a
/// Firestore Timestamp (`millisecondsSinceEpoch`).
int readEpochMillis(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  try {
    final millis = (value as dynamic).millisecondsSinceEpoch;
    if (millis is int) return millis;
    if (millis is num) return millis.toInt();
  } catch (_) {}
  return 0;
}
