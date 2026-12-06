-- Games: every state transition runs on the server.
--
-- Before this, the games_update policy let any player of a conversation write
-- the whole state row: scores, board, winner. A cheater could set himself the
-- winner. Now the client sends an action (a pick, a card, a letter) and the
-- server decides what the new state is. Clients keep read access to games and
-- keep appending to game_moves (a log, not state).
--
-- Entry points:
--   game_start(conversation, kind, players default null) -> games row
--   game_move(game, action jsonb)                       -> new public state
--   game_guess(game, choice jsonb)                      -> kept for the app's
--                                                          guessing games; it
--                                                          calls game_move.
--
-- Action payloads (p_action):
--   rps       {"a":"pick","choice":"rock"|"paper"|"scissors"}
--   memory    {"a":"flip","index":0..11} | {"a":"settle"}
--   xo        {"a":"play","index":0..8}
--   word      {"a":"letter","choice":"ب"}
--   wyr       {"a":"vote","choice":"قهوة"}
--   trivia    {"a":"answer","choice":0..3}
--   draw      {"a":"paint","index":0..143,"colour":0..7} | {"a":"guess","choice":0..3}
--   forbidden {"a":"clue","choice":"نور"} | {"a":"guess","choice":0..5}

-- ---------------------------------------------------------------------------
-- Content banks (moved out of lib/game.dart)

create or replace function public.game_word_bank()
returns text[] language sql immutable as $$
  select array['مدرسة','قهوة','شمس','كتاب','بحر','صديق','لعبة','قمر',
               'باب','سماء','حاسوب','شجرة','ملعب','عصفور','مفتاح','سحابة']::text[];
$$;

create or replace function public.game_wyr_questions()
returns jsonb language sql immutable as $$
  select '[
    ["قهوة","شاي"], ["بحر","جبل"], ["فطار","عشا"],
    ["ليل","نهار"], ["كتاب","فيلم"], ["قعدة البيت","خروجة"]
  ]'::jsonb;
$$;

-- each question: {"q": text, "options": [4], "answer": 0..3}
create or replace function public.game_trivia_bank()
returns jsonb language sql immutable as $$
  select '[
    {"q":"أكبر كوكب في المجموعة الشمسية؟","options":["المشتري","زحل","الأرض","نبتون"],"answer":0},
    {"q":"عاصمة مصر؟","options":["الإسكندرية","القاهرة","أسوان","طنطا"],"answer":1},
    {"q":"كم عدد أيام السنة الميلادية؟","options":["364","365","366","360"],"answer":1},
    {"q":"أي حيوان يُعرف بسفينة الصحراء؟","options":["الحصان","الجمل","الفيل","الأسد"],"answer":1},
    {"q":"ما أطول نهر في العالم؟","options":["النيل","الأمازون","المسيسيبي","الدانوب"],"answer":0},
    {"q":"كم عدد قارات العالم؟","options":["5","6","7","8"],"answer":2}
  ]'::jsonb;
$$;

-- each set: [4 words], the first one is the target
create or replace function public.game_draw_sets()
returns jsonb language sql immutable as $$
  select '[
    ["شمس","قمر","بحر","جبل"],
    ["بيت","باب","شجرة","عربية"],
    ["قطة","كلب","عصفور","سمكة"],
    ["تفاحة","موزة","برتقان","عنب"]
  ]'::jsonb;
$$;

-- each set: {"target","options":[6],"forbidden","clues":[8]}
create or replace function public.game_forbidden_sets()
returns jsonb language sql immutable as $$
  select '[
    {"target":"شمس","options":["شمس","قمر","نجم","سحابة","مصباح","نار"],"forbidden":"نار",
     "clues":["نور","سما","حرارة","صيف","أصفر","فجر","ضوء","شروق"]},
    {"target":"بحر","options":["بحر","نهر","مسبح","مطر","سفينة","ملح"],"forbidden":"ملح",
     "clues":["موج","أزرق","سمك","رمل","غرق","مياه","مركب","شاطئ"]},
    {"target":"قطة","options":["قطة","كلب","فأر","أسد","أرنب","عصفور"],"forbidden":"كلب",
     "clues":["مواء","فراء","ذيل","مخالب","بيت","حليب","ناعم","عين"]}
  ]'::jsonb;
$$;

-- Shuffle a jsonb array with the server's own randomness.
create or replace function public.game_shuffle(p jsonb)
returns jsonb language sql volatile as $$
  select coalesce(jsonb_agg(value order by random()), '[]'::jsonb) from jsonb_array_elements(p);
$$;

-- ---------------------------------------------------------------------------
-- Start

create or replace function public.game_start(
  p_conversation uuid,
  p_kind text,
  p_players uuid[] default null
) returns public.games
language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  v_players uuid[];
  v_pl jsonb;
  v_state jsonb;
  v_secret jsonb := '{}'::jsonb;
  v_row public.games;
  v_deck jsonb;
  v_set jsonb;
  v_options jsonb;
  v_target text;
  v_word text;
  v_scores jsonb;
  v_cells jsonb;
begin
  if me is null then
    raise exception 'not signed in';
  end if;
  if not public.is_member(p_conversation) then
    raise exception 'not a member of this conversation';
  end if;
  if p_kind not in ('rps','memory','xo','word','wyr','trivia','draw','forbidden') then
    raise exception 'unknown game %', p_kind;
  end if;

  if p_players is null then
    select array_agg(user_id order by joined_at, user_id) into v_players
      from public.conversation_members where conversation_id = p_conversation;
  else
    v_players := p_players;
  end if;
  if not (me = any(coalesce(v_players, array[]::uuid[]))) then
    raise exception 'you have to be one of the players';
  end if;
  if exists (
    select 1 from unnest(v_players) u
     where not exists (select 1 from public.conversation_members m
                        where m.conversation_id = p_conversation and m.user_id = u)
  ) then
    raise exception 'every player has to be a member of this conversation';
  end if;
  -- every game here is for two players: the first one is the one who started it
  if array_length(v_players, 1) < 2 then
    raise exception 'this conversation needs two members to start a game';
  end if;
  v_players := array[me, (select u from unnest(v_players) u where u <> me limit 1)];
  v_pl := to_jsonb(v_players);
  select jsonb_object_agg(p::text, 0) into v_scores from unnest(v_players) p;

  if p_kind = 'rps' then
    v_state := jsonb_build_object('players', v_pl, 'round', 1, 'scores', v_scores,
                                  'picks', '{}'::jsonb, 'last', null, 'winner', null);

  elsif p_kind = 'memory' then
    select jsonb_agg(g order by random()) into v_deck
      from (select g from generate_series(0, 5) g, generate_series(1, 2)) t(g);
    v_state := jsonb_build_object('players', v_pl, 'deck', v_deck, 'open', '[]'::jsonb,
                                  'matched', '[]'::jsonb, 'scores', v_scores, 'turn', 0,
                                  'missPending', false, 'over', false, 'winner', null);

  elsif p_kind = 'xo' then
    v_state := jsonb_build_object('players', v_pl, 'board', '---------',
                                  'marks', jsonb_build_object(v_players[1]::text, 'x', v_players[2]::text, 'o'),
                                  'turn', 0, 'over', false, 'winner', null, 'line', '[]'::jsonb);

  elsif p_kind = 'word' then
    select b[1 + floor(random() * array_length(b, 1))::int] into v_word from public.game_word_bank() b;
    v_secret := jsonb_build_object('word', v_word);
    v_state := jsonb_build_object('players', v_pl, 'found', '[]'::jsonb, 'wrong', '[]'::jsonb,
                                  'maxWrong', 6, 'over', false, 'winner', null,
                                  'wordLength', length(v_word));

  elsif p_kind = 'wyr' then
    v_state := jsonb_build_object('players', v_pl, 'index', 0, 'votes', '{}'::jsonb,
                                  'scores', v_scores, 'last', null, 'over', false, 'winner', null);

  elsif p_kind = 'trivia' then
    v_state := jsonb_build_object('players', v_pl, 'index', 0, 'turn', 0, 'scores', v_scores,
                                  'last', null, 'over', false, 'winner', null);

  elsif p_kind = 'draw' then
    select s into v_set from (
      select value as s from jsonb_array_elements(public.game_draw_sets())
      order by random() limit 1
    ) x;
    v_target := v_set->>0;
    v_options := public.game_shuffle(v_set);
    select jsonb_agg(c order by i) into v_cells from generate_series(1, 144) i, lateral (select 0 c) z;
    v_state := jsonb_build_object('players', v_pl, 'options', v_options,
                                  'cells', v_cells, 'guess', null, 'over', false, 'winner', null);
    -- the answer never goes in the shared state: the guesser could read it
    v_secret := jsonb_build_object('target', v_target,
      'answer', (select ordinality - 1 from jsonb_array_elements_text(v_options) with ordinality where value = v_target));

  else -- forbidden
    select s into v_set from (
      select value as s from jsonb_array_elements(public.game_forbidden_sets())
      order by random() limit 1
    ) x;
    v_target := v_set->>'target';
    v_options := public.game_shuffle(v_set->'options');
    v_state := jsonb_build_object('players', v_pl, 'options', v_options,
                                  'clues', public.game_shuffle(v_set->'clues'),
                                  'picked', '[]'::jsonb, 'guess', null, 'over', false, 'winner', null);
    v_secret := jsonb_build_object('target', v_target, 'forbidden', v_set->>'forbidden');
  end if;

  insert into public.games (conversation_id, kind, state, status, created_by, updated_at)
  values (p_conversation, p_kind, v_state, 'open', me, now())
  returning * into v_row;

  if v_secret <> '{}'::jsonb then
    insert into public.game_secrets (game_id, owner, payload) values (v_row.id, me, v_secret);
  end if;

  return v_row;
end $$;

-- ---------------------------------------------------------------------------
-- Moves

create or replace function public.game_move(p_game uuid, p_action jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  g public.games;
  st jsonb;
  sec jsonb := '{}'::jsonb;
  players jsonb;
  me text := auth.uid()::text;
  act text := coalesce(p_action->>'a', '');
  v_choice jsonb;
  v_int int;
  v_colour int;
  v_picks jsonb;
  v_other text;
  v_mine text;
  v_theirs text;
  v_result text;
  v_scores jsonb;
  v_winner text;
  v_state jsonb := null;
  -- memory / xo / word / draw / forbidden helpers
  v_deck int[];
  v_open int[];
  v_matched int[];
  v_board text;
  v_marks jsonb;
  v_mark text;
  v_line int[];
  v_won boolean := false;
  v_choice_int int;
  v_found jsonb;
  v_wrong jsonb;
  v_word text;
  v_letter text;
  v_over boolean := false;
  v_cells jsonb;
  v_options jsonb;
  v_picked jsonb;
  v_word_picked text;
  v_target text;
  v_forbidden text;
  v_answer int;
  v_correct boolean;
begin
  if me is null then
    raise exception 'not signed in';
  end if;
  select * into g from public.games where id = p_game;
  if g.id is null then
    raise exception 'game not found';
  end if;
  if not public.is_member(g.conversation_id) then
    raise exception 'not a member of this conversation';
  end if;

  st := g.state;
  players := coalesce(st->'players', '[]'::jsonb);
  if not (players ? me) then
    raise exception 'you are not a player in this game';
  end if;
  if g.status <> 'open' or coalesce((st->>'over')::boolean, false) then
    return st;
  end if;

  -- either player can end the game; it is recorded as abandoned, not won
  if act = 'end' then
    v_state := st || jsonb_build_object('over', true, 'abandoned', true);
    update public.games set state = v_state, status = 'abandoned', updated_at = now()
     where id = p_game;
    return v_state;
  end if;
  select payload into sec from public.game_secrets where game_id = p_game;
  sec := coalesce(sec, '{}'::jsonb);
  v_scores := coalesce(st->'scores', '{}'::jsonb);

  -- rps -------------------------------------------------------------------
  if g.kind = 'rps' then
    if act <> 'pick' then raise exception 'rps takes a pick'; end if;
    v_mine := p_action->>'choice';
    if v_mine not in ('rock','paper','scissors') then raise exception 'bad pick'; end if;
    if coalesce(st->'picks', '{}'::jsonb) ? me then
      return st;  -- already picked this round
    end if;
    v_picks := coalesce(st->'picks', '{}'::jsonb) || jsonb_build_object(me, v_mine);
    if (select count(*) from jsonb_object_keys(v_picks)) < jsonb_array_length(players) then
      v_state := jsonb_set(st, '{picks}', v_picks);
    else
      v_other := case when players->>0 = me then players->>1 else players->>0 end;
      v_theirs := v_picks->>v_other;
      if v_mine = v_theirs then
        v_result := 'draw';
      elsif (v_mine = 'rock' and v_theirs = 'scissors')
         or (v_mine = 'paper' and v_theirs = 'rock')
         or (v_mine = 'scissors' and v_theirs = 'paper') then
        v_result := 'win:' || me;
        v_scores := jsonb_set(v_scores, array[me], to_jsonb(coalesce((v_scores->>me)::int, 0) + 1));
      else
        v_result := 'win:' || v_other;
        v_scores := jsonb_set(v_scores, array[v_other], to_jsonb(coalesce((v_scores->>v_other)::int, 0) + 1));
      end if;
      v_winner := null;
      if coalesce((v_scores->>(players->>0))::int, 0) >= 3 then v_winner := players->>0; end if;
      if coalesce((v_scores->>(players->>1))::int, 0) >= 3 then v_winner := players->>1; end if;
      v_state := st || jsonb_build_object(
        'scores', v_scores, 'picks', '{}'::jsonb,
        'last', jsonb_build_object('round', st->'round',
                                   'moves', jsonb_build_object(me, v_mine, v_other, v_theirs),
                                   'result', v_result),
        'round', coalesce((st->>'round')::int, 1) + 1,
        'winner', v_winner,
        'over', v_winner is not null);
    end if;

  -- memory ----------------------------------------------------------------
  elsif g.kind = 'memory' then
    v_open := array(select (jsonb_array_elements_text(coalesce(st->'open','[]'::jsonb)))::int);
    v_matched := array(select (jsonb_array_elements_text(coalesce(st->'matched','[]'::jsonb)))::int);
    v_deck := array(select (jsonb_array_elements_text(st->'deck'))::int);

    if act = 'settle' then
      if not coalesce((st->>'missPending')::boolean, false) then return st; end if;
      v_state := st || jsonb_build_object(
        'open', '[]'::jsonb, 'missPending', false,
        'turn', (coalesce((st->>'turn')::int, 0) + 1) % jsonb_array_length(players));
    elsif act = 'flip' then
      if coalesce((st->>'missPending')::boolean, false) then return st; end if;
      if players->>(coalesce((st->>'turn')::int, 0) % jsonb_array_length(players)) <> me then
        raise exception 'not your turn';
      end if;
      v_int := coalesce((p_action->>'index')::int, -1);
      if v_int < 0 or v_int >= array_length(v_deck, 1) then raise exception 'bad card'; end if;
      if v_int = any(v_open) or v_int = any(v_matched) then return st; end if;
      v_open := v_open || v_int;
      if array_length(v_open, 1) < 2 then
        v_state := jsonb_set(st, '{open}', to_jsonb(v_open));
      elsif v_deck[v_open[1] + 1] = v_deck[v_open[2] + 1] then
        v_matched := v_matched || v_open;
        v_scores := jsonb_set(v_scores, array[me], to_jsonb(coalesce((v_scores->>me)::int, 0) + 1));
        v_over := array_length(v_matched, 1) = array_length(v_deck, 1);
        v_winner := null;
        if v_over then
          if (select count(*) from jsonb_each_text(v_scores) e
               where e.value::int = (select max(value::int) from jsonb_each_text(v_scores))) = 1 then
            select key into v_winner from jsonb_each_text(v_scores)
             order by value::int desc limit 1;
          end if;
        end if;
        v_state := st || jsonb_build_object('open', '[]'::jsonb, 'matched', to_jsonb(v_matched),
                                            'scores', v_scores, 'over', v_over, 'winner', v_winner);
      else
        v_state := st || jsonb_build_object('open', to_jsonb(v_open), 'missPending', true);
      end if;
    else
      raise exception 'memory takes a flip or a settle';
    end if;

  -- xo --------------------------------------------------------------------
  elsif g.kind = 'xo' then
    if act <> 'play' then raise exception 'xo takes a play'; end if;
    if players->>(coalesce((st->>'turn')::int, 0) % jsonb_array_length(players)) <> me then
      raise exception 'not your turn';
    end if;
    v_int := coalesce((p_action->>'index')::int, -1);
    if v_int < 0 or v_int > 8 then raise exception 'bad square'; end if;
    v_board := coalesce(st->>'board', '---------');
    if substr(v_board, v_int + 1, 1) <> '-' then return st; end if;
    v_marks := coalesce(st->'marks', '{}'::jsonb);
    v_mark := coalesce(v_marks->>me, 'x');
    v_board := overlay(v_board placing v_mark from v_int + 1 for 1);
    v_won := false;
    v_line := null;
    for v_line in select x from (values
        (array[1,2,3]),(array[4,5,6]),(array[7,8,9]),
        (array[1,4,7]),(array[2,5,8]),(array[3,6,9]),
        (array[1,5,9]),(array[3,5,7])) t(x)
    loop
      if substr(v_board, v_line[1], 1) <> '-'
         and substr(v_board, v_line[1], 1) = substr(v_board, v_line[2], 1)
         and substr(v_board, v_line[1], 1) = substr(v_board, v_line[3], 1) then
        v_won := true;
        exit;
      end if;
      v_line := null;
    end loop;
    v_over := v_won or position('-' in v_board) = 0;
    v_winner := null;
    if v_won then
      select key into v_winner from jsonb_each_text(v_marks) where value = substr(v_board, v_line[1], 1) limit 1;
    end if;
    v_state := st || jsonb_build_object(
      'board', v_board,
      'turn', case when v_over then coalesce((st->>'turn')::int, 0)
                   else (coalesce((st->>'turn')::int, 0) + 1) % jsonb_array_length(players) end,
      'over', v_over, 'winner', v_winner,
      'line', coalesce(to_jsonb(v_line), '[]'::jsonb));

  -- word ------------------------------------------------------------------
  elsif g.kind = 'word' then
    if act <> 'letter' then raise exception 'word takes a letter'; end if;
    if jsonb_array_length(players) < 2 or players->>1 <> me then
      raise exception 'not your turn';
    end if;
    v_word := sec->>'word';
    v_letter := p_action->>'choice';
    if v_word is null or coalesce(v_letter, '') = '' then raise exception 'bad move'; end if;
    v_found := coalesce(st->'found', '[]'::jsonb);
    v_wrong := coalesce(st->'wrong', '[]'::jsonb);
    if v_found ? v_letter or v_wrong ? v_letter then return st; end if;
    if position(v_letter in v_word) > 0 then
      v_found := v_found || to_jsonb(v_letter);
      v_over := not exists (
        select 1 from regexp_split_to_table(v_word, '') as c
         where c <> ' ' and not v_found ? c);
      v_state := st || jsonb_build_object('found', v_found, 'over', v_over,
                                          'winner', case when v_over then me else null end);
    else
      v_wrong := v_wrong || to_jsonb(v_letter);
      v_over := jsonb_array_length(v_wrong) >= coalesce((st->>'maxWrong')::int, 6);
      v_state := st || jsonb_build_object('wrong', v_wrong, 'over', v_over,
                                          'winner', case when v_over then players->>0 else null end);
    end if;
    if v_over then v_state := v_state || jsonb_build_object('reveal', v_word); end if;

  -- wyr -------------------------------------------------------------------
  elsif g.kind = 'wyr' then
    if act <> 'vote' then raise exception 'wyr takes a vote'; end if;
    v_choice := to_jsonb(p_action->>'choice');
    if coalesce(p_action->>'choice', '') = '' then raise exception 'bad vote'; end if;
    if coalesce(st->'votes', '{}'::jsonb) ? me then return st; end if;
    v_picks := coalesce(st->'votes', '{}'::jsonb) || jsonb_build_object(me, p_action->>'choice');
    if (select count(*) from jsonb_object_keys(v_picks)) < jsonb_array_length(players) then
      v_state := jsonb_set(st, '{votes}', v_picks);
    else
      v_correct := (select bool_and(value = v_picks->>(players->>0)) from jsonb_each_text(v_picks));
      if v_correct then
        select jsonb_object_agg(e.key, (e.value::int + 1)) into v_scores from jsonb_each_text(v_scores) e;
      end if;
      v_int := coalesce((st->>'index')::int, 0) + 1;
      v_over := v_int >= jsonb_array_length(public.game_wyr_questions());
      v_winner := null;
      if v_over and (select count(*) from jsonb_each_text(v_scores) e
                      where e.value::int = (select max(value::int) from jsonb_each_text(v_scores))) = 1 then
        select key into v_winner from jsonb_each_text(v_scores) order by value::int desc limit 1;
      end if;
      v_state := st || jsonb_build_object('votes', '{}'::jsonb, 'scores', v_scores, 'index', v_int,
        'last', jsonb_build_object('agree', coalesce(v_correct, false), 'votes', v_picks),
        'over', v_over, 'winner', v_winner);
    end if;

  -- trivia -----------------------------------------------------------------
  elsif g.kind = 'trivia' then
    if act <> 'answer' then raise exception 'trivia takes an answer'; end if;
    if players->>(coalesce((st->>'turn')::int, 0) % jsonb_array_length(players)) <> me then
      raise exception 'not your turn';
    end if;
    v_choice_int := coalesce((p_action->>'choice')::int, -1);
    v_options := public.game_trivia_bank()->coalesce((st->>'index')::int, 0);
    if v_options is null then return st; end if;
    v_answer := (v_options->>'answer')::int;
    if v_choice_int < 0 or v_choice_int >= jsonb_array_length(v_options->'options') then raise exception 'bad answer'; end if;
    v_correct := v_choice_int = v_answer;
    if v_correct then
      v_scores := jsonb_set(v_scores, array[me], to_jsonb(coalesce((v_scores->>me)::int, 0) + 1));
    end if;
    v_int := coalesce((st->>'index')::int, 0) + 1;
    v_over := v_int >= jsonb_array_length(public.game_trivia_bank());
    v_winner := null;
    if v_over and (select count(*) from jsonb_each_text(v_scores) e
                    where e.value::int = (select max(value::int) from jsonb_each_text(v_scores))) = 1 then
      select key into v_winner from jsonb_each_text(v_scores) order by value::int desc limit 1;
    end if;
    v_state := st || jsonb_build_object('index', v_int,
      'turn', case when v_over then coalesce((st->>'turn')::int, 0)
                   else (coalesce((st->>'turn')::int, 0) + 1) % jsonb_array_length(players) end,
      'scores', v_scores,
      'last', jsonb_build_object('choice', v_choice_int, 'correct', coalesce(v_correct, false),
                                 'answer', v_answer, 'by', me),
      'over', v_over, 'winner', v_winner);

  -- draw ------------------------------------------------------------------
  elsif g.kind = 'draw' then
    if act = 'paint' then
      if players->>0 <> me then raise exception 'only the painter paints'; end if;
      v_int := coalesce((p_action->>'index')::int, -1);
      v_colour := coalesce((p_action->>'colour')::int, 0);
      if v_int < 0 or v_int > 143 then raise exception 'bad cell'; end if;
      v_cells := coalesce(st->'cells', '[]'::jsonb);
      if (v_cells->>v_int)::int = v_colour then return st; end if;
      v_cells := jsonb_set(v_cells, array[v_int::text], to_jsonb(v_colour));
      v_state := jsonb_set(st, '{cells}', v_cells);
    elsif act = 'guess' then
      if jsonb_array_length(players) < 2 or players->>1 <> me then raise exception 'not your turn'; end if;
      v_int := coalesce((p_action->>'choice')::int, -1);
      v_options := coalesce(st->'options', '[]'::jsonb);
      if v_int < 0 or v_int >= jsonb_array_length(v_options) then raise exception 'bad guess'; end if;
      v_correct := v_int = coalesce((sec->>'answer')::int, -1);
      v_state := st || jsonb_build_object('guess', v_int, 'over', true,
        'winner', case when v_correct then me else players->>0 end,
        'reveal', sec->>'target');
    else
      raise exception 'draw takes paint or guess';
    end if;

  -- forbidden -------------------------------------------------------------
  else
    if act = 'clue' then
      if players->>0 <> me then raise exception 'only the clue giver gives clues'; end if;
      v_picked := coalesce(st->'picked', '[]'::jsonb);
      if jsonb_array_length(v_picked) >= 3 then return st; end if;
      if not (coalesce(st->'clues', '[]'::jsonb) ? (p_action->>'choice')) then raise exception 'not a clue'; end if;
      if v_picked ? (p_action->>'choice') then return st; end if;
      v_state := jsonb_set(st, '{picked}', v_picked || to_jsonb(p_action->>'choice'));
    elsif act = 'guess' then
      if jsonb_array_length(players) < 2 or players->>1 <> me then raise exception 'not your turn'; end if;
      if jsonb_array_length(coalesce(st->'picked', '[]'::jsonb)) < 3 then raise exception 'clues not picked yet'; end if;
      v_int := coalesce((p_action->>'choice')::int, -1);
      v_options := coalesce(st->'options', '[]'::jsonb);
      if v_int < 0 or v_int >= jsonb_array_length(v_options) then raise exception 'bad guess'; end if;
      v_word_picked := v_options->>v_int;
      v_target := sec->>'target';
      v_forbidden := sec->>'forbidden';
      v_state := st || jsonb_build_object('guess', v_int, 'over', true,
        'hitForbidden', v_word_picked = v_forbidden,
        'winner', case when v_word_picked = v_target then me else players->>0 end,
        'reveal', v_target);
    else
      raise exception 'forbidden takes clue or guess';
    end if;
  end if;

  if v_state is null then
    return st;
  end if;

  update public.games
     set state = v_state,
         status = case when coalesce((v_state->>'over')::boolean, false) then 'finished' else status end,
         updated_at = now()
   where id = p_game;
  return v_state;
end $$;

-- The app's old guessing entry point now goes through game_move.
create or replace function public.game_guess(p_game uuid, p_choice jsonb)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  g public.games;
begin
  select * into g from public.games where id = p_game;
  if g.id is null then raise exception 'game not found'; end if;
  if g.kind in ('word') then
    return public.game_move(p_game, jsonb_build_object('a', 'letter', 'choice', p_choice #>> '{}'));
  elsif g.kind in ('draw', 'forbidden') then
    return public.game_move(p_game, jsonb_build_object('a', 'guess', 'choice', (p_choice #>> '{}')::int));
  end if;
  raise exception 'this game is not a guessing game';
end $$;

-- ---------------------------------------------------------------------------
-- Close the hole: clients may read games and append moves, nothing else.

drop policy if exists games_update on public.games;
revoke update on public.games from authenticated, anon;
revoke insert on public.games from authenticated, anon;
drop policy if exists games_insert on public.games;

-- game_secrets is written only by game_start now.
drop policy if exists game_secrets_owner on public.game_secrets;
revoke insert, update, delete on public.game_secrets from authenticated, anon;

revoke all on function public.game_start(uuid, text, uuid[]) from public, anon;
revoke all on function public.game_move(uuid, jsonb) from public, anon;
grant execute on function public.game_start(uuid, text, uuid[]) to authenticated;
grant execute on function public.game_move(uuid, jsonb) to authenticated;
revoke all on function public.game_guess(uuid, jsonb) from public, anon;
grant execute on function public.game_guess(uuid, jsonb) to authenticated;
