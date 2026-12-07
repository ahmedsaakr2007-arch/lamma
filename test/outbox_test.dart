import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/local_copy.dart' show MemoryKeyStore;
import 'package:lamma/outbox.dart';

class FakeBackend implements OutboxBackend {
  String? value;
  int writes = 0;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String? v) async {
    value = v;
    writes++;
  }
}

OutboxItem item(String text, {OutboxState state = OutboxState.retrying}) => OutboxItem(
      id: 'id-$text',
      conversationId: 'conv-1',
      text: text,
      state: state,
      createdAt: DateTime.utc(2026, 12, 7, 15, 0),
    );

void main() {
  test('a queued message survives a new instance, and nothing readable is stored', () async {
    final keys = MemoryKeyStore();
    final backend = FakeBackend();
    final first = SealedOutbox(backend, keys, account: 'acc-1');
    await first.add(item('رسالة ما اتبعتتش'));

    final stored = backend.value!;
    expect(stored.contains('رسالة'), isFalse, reason: 'plaintext must not reach the store');
    expect(stored.contains('conv-1'), isFalse);

    // A new instance, as after a reload or coming back to the chat later.
    final second = SealedOutbox(backend, keys, account: 'acc-1');
    final items = await second.load();
    expect(items.length, 1);
    expect(items.single.text, 'رسالة ما اتبعتتش');
    expect(items.single.conversationId, 'conv-1');
    expect(items.single.state, OutboxState.retrying);
  });

  test('a blob that cannot be opened is reported once, not dropped in silence', () async {
    final backend = FakeBackend();
    final keys = MemoryKeyStore();
    await SealedOutbox(backend, keys, account: 'acc-1').add(item('lost one'));

    // The key is gone: a different key store is the honest simulation.
    final after = SealedOutbox(backend, MemoryKeyStore(), account: 'acc-1');
    expect(await after.load(), isEmpty);
    expect(after.takeLostNotice(), isTrue, reason: 'the person is told once');
    expect(after.takeLostNotice(), isFalse, reason: 'and only once');
    expect(backend.value, isNull, reason: 'the unreadable blob is cleared');
  });

  test('the state a failed send lands in', () {
    // No answer at all: offline, worth retrying.
    expect(stateForFailure(), OutboxState.retrying);
    // The server named its own wait.
    expect(stateForFailure(httpStatus: 429), OutboxState.retrying);
    expect(stateForFailure(rateLimited: true), OutboxState.retrying);
    // Keys not loaded yet.
    expect(stateForFailure(cannotEncrypt: true), OutboxState.retrying);
    // The server is broken, not the message.
    expect(stateForFailure(httpStatus: 500), OutboxState.retrying);
    expect(stateForFailure(httpStatus: 503), OutboxState.retrying);
    // A refusal a retry cannot fix: the encryption trigger's P0001 arrives as 400.
    expect(stateForFailure(httpStatus: 400), OutboxState.notSent);
    expect(stateForFailure(httpStatus: 403), OutboxState.notSent);
    expect(stateForFailure(httpStatus: 409), OutboxState.notSent);
    expect(stateForFailure(httpStatus: 422), OutboxState.notSent);
  });

  test('notSent stops the loop and only a resend puts it back', () async {
    final keys = MemoryKeyStore();
    final backend = FakeBackend();
    final box = SealedOutbox(backend, keys, account: 'acc-1');
    await box.add(item('a'));
    await box.add(item('b'));

    await box.markNotSent('id-a');
    var items = await box.load();
    expect(items.firstWhere((i) => i.id == 'id-a').state, OutboxState.notSent);
    expect(items.firstWhere((i) => i.id == 'id-b').state, OutboxState.retrying);

    await box.retry('id-a');
    items = await box.load();
    expect(items.firstWhere((i) => i.id == 'id-a').state, OutboxState.retrying);

    await box.remove('id-b');
    items = await box.load();
    expect(items.map((i) => i.id), ['id-a']);

    await box.remove('id-a');
    expect(await box.load(), isEmpty);
    expect(backend.value, isNull);
  });
}
