import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/api.dart';
import 'package:lamma/i18n.dart';
import 'package:lamma/main.dart';

/// The chat list must never tell a person their message is locked when the
/// chat opens it. It shows a neutral word instead; the chat keeps the real
/// line for a message it genuinely cannot open.
void main() {
  ChatMessage msg({String kind = 'text', String body = 'hello', bool locked = false}) => ChatMessage(
        id: 1,
        conversationId: 'c1',
        senderId: 'u1',
        kind: kind,
        body: body,
        createdAt: DateTime.utc(2026, 12, 10),
        locked: locked,
      );

  group('chat list preview', () {
    test('a message the list cannot open shows a neutral word, not a lock', () {
      final ar = const Strings(true);
      final en = const Strings(false);
      expect(listSnippet(msg(locked: true), ar), 'رسالة');
      expect(listSnippet(msg(locked: true), en), 'Message');
      expect(listSnippet(msg(locked: true), en), isNot(en('cannotOpen')));
      expect(listSnippet(msg(locked: true), ar), isNot(ar('cannotOpen')));
    });

    test('a readable message keeps its own preview', () {
      final en = const Strings(false);
      expect(listSnippet(msg(), en), 'hello');
      expect(listSnippet(msg(kind: 'image'), en), en('photo'));
      expect(listSnippet(msg(kind: 'file', body: 'notes.txt'), en), 'notes.txt');
    });

    test('the chat keeps the lock line for a message it cannot open', () {
      final en = const Strings(false);
      expect(messageSnippet(msg(locked: true), en), en('cannotOpen'));
    });
  });
}
