import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:lamma/api.dart';
import 'package:lamma/local_copy.dart';
import 'package:supabase/supabase.dart';

/// Server-side board games against a TEST project.
/// Run: LAMMA_E2E_URL=... flutter test test/games_server_test.dart
void main() {
  final envUrl = Platform.environment['LAMMA_E2E_URL'];
  test('connect four and dots and boxes on the server', () async {
    if (envUrl == null) return;
    final u = jsonDecode(File('/tmp/e2e_users.json').readAsStringSync()) as Map<String, dynamic>;
    final url = envUrl;
    final anon = File('/tmp/test_anon.key').readAsStringSync().trim();
    Future<LammaApi> client(String n) async {
      final db = SupabaseClient(url, anon);
      await db.auth.signInWithPassword(email: u[n]['email'] as String, password: 'Password123');
      final api = LammaApi(db, keyStore: MemoryKeyStore());
      await api.e2ee.init();
      await api.e2ee.setup('a long test passphrase');
      return api;
    }

    final a = await client('alice');
    final b = await client('bob');
    final aId = u['alice']['id'] as String, bId = u['bob']['id'] as String;
    final conv = await a.openDirectWith(Profile(id: bId, name: 'Bob'));

    // connect four
    var g = await a.createGame(conv, 'c4', players: [aId, bId]);
    expect((g['state']['board'] as List).length, 42);
    var st = await a.gameMove(g['id'] as String, {'a': 'drop', 'col': 0});
    expect(st['board'][35], aId);
    expect(st['turn'], 1);
    st = await b.gameMove(g['id'] as String, {'a': 'drop', 'col': 1});
    expect(st['board'][36], bId);
    st = await a.gameMove(g['id'] as String, {'a': 'drop', 'col': 0});
    expect(st['board'][28], aId);
    st = await b.gameMove(g['id'] as String, {'a': 'drop', 'col': 1});
    st = await a.gameMove(g['id'] as String, {'a': 'drop', 'col': 0});
    expect(st['board'][21], aId);
    st = await b.gameMove(g['id'] as String, {'a': 'drop', 'col': 1});
    st = await a.gameMove(g['id'] as String, {'a': 'drop', 'col': 0});
    expect(st['board'][14], aId);
    expect(st['over'], true);
    expect(st['winner'], aId);
    expect((st['line'] as List).length, 4);

    // dots and boxes
    var d = await a.createGame(conv, 'db', players: [aId, bId]);
    expect((d['state']['owners'] as List).length, 16);
    var ds = await a.gameMove(d['id'] as String, {'a': 'claim', 'side': 'h', 'index': 0});
    expect(ds['h'][0], true);
    expect(ds['turn'], 1);
    ds = await b.gameMove(d['id'] as String, {'a': 'claim', 'side': 'h', 'index': 4});
    ds = await a.gameMove(d['id'] as String, {'a': 'claim', 'side': 'v', 'index': 0});
    ds = await b.gameMove(d['id'] as String, {'a': 'claim', 'side': 'h', 'index': 1});
    ds = await a.gameMove(d['id'] as String, {'a': 'claim', 'side': 'v', 'index': 1});
    expect(ds['owners'][0], aId);
    expect(ds['scores'][aId], 1);
    expect(ds['turn'], 0);
  });

  test('rps lizard spock, higher or lower, word chain and story relay on the server', () async {
    if (envUrl == null) return;
    final u = jsonDecode(File('/tmp/e2e_users.json').readAsStringSync()) as Map<String, dynamic>;
    final url = envUrl;
    final anon = File('/tmp/test_anon.key').readAsStringSync().trim();
    Future<LammaApi> client(String n) async {
      final db = SupabaseClient(url, anon);
      await db.auth.signInWithPassword(email: u[n]['email'] as String, password: 'Password123');
      final api = LammaApi(db, keyStore: MemoryKeyStore());
      await api.e2ee.init();
      await api.e2ee.setup('a long test passphrase');
      return api;
    }

    final a = await client('alice');
    final b = await client('bob');
    final aId = u['alice']['id'] as String, bId = u['bob']['id'] as String;
    final conv = await a.openDirectWith(Profile(id: bId, name: 'Bob'));

    // rps lizard spock: spock beats scissors, first to three
    var r = await a.createGame(conv, 'rpsls', players: [aId, bId]);
    expect(r['state']['round'], 1);
    var rs = await a.gameMove(r['id'] as String, {'a': 'pick', 'choice': 'spock'});
    expect(rs['picks'][aId], 'spock');
    rs = await b.gameMove(r['id'] as String, {'a': 'pick', 'choice': 'scissors'});
    expect(rs['scores'][aId], 1);
    expect(rs['round'], 2);
    for (var i = 0; i < 2; i++) {
      rs = await a.gameMove(r['id'] as String, {'a': 'pick', 'choice': 'spock'});
      rs = await b.gameMove(r['id'] as String, {'a': 'pick', 'choice': 'scissors'});
    }
    expect(rs['scores'][aId], 3);
    expect(rs['over'], true);
    expect(rs['winner'], aId);

    // higher or lower: the next card stays hidden until both guesses are in
    final h = await a.createGame(conv, 'hol', players: [aId, bId]);
    expect(h['state'].containsKey('next'), false);
    final firstCard = h['state']['current'] as int;
    var hs = await a.gameMove(h['id'] as String, {'a': 'guess', 'choice': 'higher'});
    expect(hs['guesses'][aId], 'higher');
    expect(hs['round'], 1);
    hs = await b.gameMove(h['id'] as String, {'a': 'guess', 'choice': 'lower'});
    expect(hs['round'], 2);
    final outcome = hs['last']['outcome'] as String;
    final cards = hs['last']['cards'] as List;
    expect(cards[0], firstCard);
    expect(hs['current'], cards[1]);
    if (outcome == 'higher') {
      expect(hs['scores'][aId], 1);
      expect(hs['scores'][bId], 0);
    } else if (outcome == 'lower') {
      expect(hs['scores'][bId], 1);
      expect(hs['scores'][aId], 0);
    } else {
      expect(hs['scores'][aId], 0);
      expect(hs['scores'][bId], 0);
    }

    // word chain: right letter continues, a wrong word ends it
    const next = <String, String>{
      'ر': 'رمل', 'ه': 'هدهد', 'س': 'سمك', 'ب': 'بيت', 'ح': 'حجر', 'ل': 'ليمون',
      'ن': 'نهر', 'ت': 'تمر', 'م': 'موز', 'و': 'ورق', 'ق': 'قلم', 'د': 'دار', 'ي': 'يد',
    };
    final w = await a.createGame(conv, 'wc', players: [aId, bId]);
    final need = w['state']['need'] as String;
    expect((w['state']['chain'] as List).length, 1);
    final good = next[need]!;
    var ws = await a.gameMove(w['id'] as String, {'a': 'word', 'choice': good});
    expect(ws['chain'].length, 2);
    expect(ws['turn'], 1);
    expect(ws['over'], false);
    final need2 = ws['need'] as String;
    final bad = need2 == 'ق' ? 'زززز' : 'قققق';
    ws = await b.gameMove(w['id'] as String, {'a': 'word', 'choice': bad});
    expect(ws['over'], true);
    expect(ws['loser'], bId);

    // story relay: six sentences then done
    final st0 = await a.createGame(conv, 'sr', players: [aId, bId]);
    var ss = st0['state'] as Map<String, dynamic>;
    for (var i = 0; i < 6; i++) {
      final who = i.isEven ? a : b;
      ss = await who.gameMove(st0['id'] as String, {'a': 'line', 'choice': 'جملة رقم $i'});
    }
    expect((ss['lines'] as List).length, 6);
    expect(ss['over'], true);
  });

  test('emoji guess and twenty questions on the server', () async {
    if (envUrl == null) return;
    final u = jsonDecode(File('/tmp/e2e_users.json').readAsStringSync()) as Map<String, dynamic>;
    final url = envUrl;
    final anon = File('/tmp/test_anon.key').readAsStringSync().trim();
    Future<LammaApi> client(String n) async {
      final db = SupabaseClient(url, anon);
      await db.auth.signInWithPassword(email: u[n]['email'] as String, password: 'Password123');
      final api = LammaApi(db, keyStore: MemoryKeyStore());
      await api.e2ee.init();
      await api.e2ee.setup('a long test passphrase');
      return api;
    }

    final a = await client('alice');
    final b = await client('bob');
    final aId = u['alice']['id'] as String, bId = u['bob']['id'] as String;
    final conv = await a.openDirectWith(Profile(id: bId, name: 'Bob'));

    // emoji guess: the answer is never in the shared state, only the clue
    final e = await a.createGame(conv, 'eg', players: [aId, bId]);
    expect(e['state'].containsKey('answer'), false);
    expect((e['state']['clue'] as String).isNotEmpty, true);
    var es = await a.gameMove(e['id'] as String, {'a': 'guess', 'choice': 'تفاحة'});
    expect(es['guesses'][aId], 'تفاحة');
    expect(es['round'], 1);
    es = await b.gameMove(e['id'] as String, {'a': 'guess', 'choice': 'موز'});
    expect(es['round'], 2);
    final answer = es['last']['answer'] as String;
    final aScored = answer == 'تفاحة' ? 1 : 0;
    expect(es['scores'][aId], aScored);
    expect(es['scores'][bId], 0);
    expect(es['clue'], isNot(e['state']['clue']));

    // twenty questions: ask, answer, wrong guess, out-of-turn refused
    final t = await a.createGame(conv, 'tq', players: [aId, bId]);
    expect(t['state'].containsKey('secret'), false);
    var ts = await b.gameMove(t['id'] as String, {'a': 'ask', 'choice': 'حيوان؟'});
    expect((ts['asked'] as List).length, 1);
    ts = await a.gameMove(t['id'] as String, {'a': 'answer', 'choice': 'yes'});
    expect(ts['asked'][0]['a'], 'yes');
    expect(ts['turn'], 1);
    ts = await b.gameMove(t['id'] as String, {'a': 'guess', 'choice': 'زززز'});
    expect(ts['guesses'][bId], 'زززز');
    expect(ts['over'], false);
    var refused = false;
    try {
      await a.gameMove(t['id'] as String, {'a': 'ask', 'choice': 'طاير؟'});
    } catch (_) {
      refused = true;
    }
    expect(refused, true);
  });
}
