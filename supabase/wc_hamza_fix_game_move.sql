CREATE OR REPLACE FUNCTION public.game_move(p_game uuid, p_action jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  v_now bigint := extract(epoch from now())::bigint;
  v_deadline bigint;
  v_turn_player text;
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
  v_board4 jsonb;
  v_placed int;
  v_row int;
  v_line4 int[];
  v_h jsonb;
  v_v jsonb;
  v_owners jsonb;
  v_closed int[];
  v_side text;
  v_best int;
  v_tied int;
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

  -- connect four ----------------------------------------------------------
  elsif g.kind = 'c4' then
    if act <> 'drop' then raise exception 'connect four takes a drop'; end if;
    if players->>(coalesce((st->>'turn')::int, 0) % jsonb_array_length(players)) <> me then
      raise exception 'not your turn';
    end if;
    v_int := coalesce((p_action->>'col')::int, -1);
    if v_int < 0 or v_int > 6 then raise exception 'bad column'; end if;
    v_board4 := coalesce(st->'board', '[]'::jsonb);
    v_placed := -1;
    for v_row in reverse 5..0 loop
      if coalesce(v_board4->>(v_row * 7 + v_int), '') = '' then
        v_placed := v_row * 7 + v_int;
        exit;
      end if;
    end loop;
    if v_placed < 0 then return st; end if;
    v_board4 := jsonb_set(v_board4, array[v_placed::text], to_jsonb(me));
    v_line4 := public.c4_line(v_board4, v_placed);
    v_over := v_line4 is not null
              or not exists (select 1 from jsonb_array_elements_text(v_board4) e where e = '');
    v_winner := case when v_line4 is not null then me else null end;
    v_state := st || jsonb_build_object(
      'board', v_board4,
      'turn', case when v_over then coalesce((st->>'turn')::int, 0)
                   else (coalesce((st->>'turn')::int, 0) + 1) % jsonb_array_length(players) end,
      'over', v_over, 'winner', v_winner,
      'line', coalesce(to_jsonb(v_line4), '[]'::jsonb));

  -- dots and boxes ---------------------------------------------------------
  elsif g.kind = 'db' then
    if act <> 'claim' then raise exception 'dots and boxes takes a claim'; end if;
    if players->>(coalesce((st->>'turn')::int, 0) % jsonb_array_length(players)) <> me then
      raise exception 'not your turn';
    end if;
    v_side := coalesce(p_action->>'side', '');
    v_int := coalesce((p_action->>'index')::int, -1);
    v_h := coalesce(st->'h', '[]'::jsonb);
    v_v := coalesce(st->'v', '[]'::jsonb);
    v_owners := coalesce(st->'owners', '[]'::jsonb);
    v_scores := coalesce(st->'scores', '{}'::jsonb);
    if v_side = 'h' then
      if v_int < 0 or v_int > 19 or coalesce((v_h->>v_int)::boolean, false) then return st; end if;
      v_h := jsonb_set(v_h, array[v_int::text], 'true'::jsonb);
      v_row := v_int / 4;
      v_placed := v_int % 4;
    elsif v_side = 'v' then
      if v_int < 0 or v_int > 19 or coalesce((v_v->>v_int)::boolean, false) then return st; end if;
      v_v := jsonb_set(v_v, array[v_int::text], 'true'::jsonb);
      v_row := v_int / 5;
      v_placed := v_int % 5;
    else
      raise exception 'side has to be h or v';
    end if;
    v_closed := public.db_closed(v_h, v_v, v_row, v_placed);
    foreach v_int in array v_closed loop
      if coalesce(v_owners->>v_int, '') = '' then
        v_owners := jsonb_set(v_owners, array[v_int::text], to_jsonb(me));
        v_scores := jsonb_set(v_scores, array[me], to_jsonb(coalesce((v_scores->>me)::int, 0) + 1));
      end if;
    end loop;
    v_over := not exists (select 1 from jsonb_array_elements_text(v_owners) o where o = '');
    v_winner := null;
    if v_over then
      v_best := -1;
      v_tied := 0;
      for v_mine in select jsonb_object_keys(v_scores) loop
        if (v_scores->>v_mine)::int > v_best then
          v_best := (v_scores->>v_mine)::int;
          v_winner := v_mine;
          v_tied := 1;
        elsif (v_scores->>v_mine)::int = v_best then
          v_tied := v_tied + 1;
        end if;
      end loop;
      if v_tied > 1 then v_winner := null; end if;
    end if;
    v_state := st || jsonb_build_object(
      'h', v_h, 'v', v_v, 'owners', v_owners, 'scores', v_scores,
      'turn', case when v_over or coalesce(array_length(v_closed, 1), 0) > 0
                   then coalesce((st->>'turn')::int, 0)
                   else (coalesce((st->>'turn')::int, 0) + 1) % jsonb_array_length(players) end,
      'over', v_over, 'winner', v_winner);

  -- rps lizard spock ------------------------------------------------------
  elsif g.kind = 'rpsls' then
    if act <> 'pick' then raise exception 'rpsls takes a pick'; end if;
    v_mine := p_action->>'choice';
    if v_mine not in ('rock','paper','scissors','lizard','spock') then raise exception 'bad pick'; end if;
    if coalesce(st->'picks', '{}'::jsonb) ? me then
      return st;
    end if;
    v_picks := coalesce(st->'picks', '{}'::jsonb) || jsonb_build_object(me, v_mine);
    if (select count(*) from jsonb_object_keys(v_picks)) < jsonb_array_length(players) then
      v_state := jsonb_set(st, '{picks}', v_picks);
    else
      v_other := case when players->>0 = me then players->>1 else players->>0 end;
      v_theirs := v_picks->>v_other;
      if v_mine = v_theirs then
        v_result := 'draw';
      elsif (v_mine = 'rock' and v_theirs in ('scissors','lizard'))
         or (v_mine = 'paper' and v_theirs in ('rock','spock'))
         or (v_mine = 'scissors' and v_theirs in ('paper','lizard'))
         or (v_mine = 'lizard' and v_theirs in ('spock','paper'))
         or (v_mine = 'spock' and v_theirs in ('scissors','rock')) then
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

  -- higher or lower -------------------------------------------------------
  elsif g.kind = 'hol' then
    if act <> 'guess' then raise exception 'higher or lower takes a guess'; end if;
    v_mine := p_action->>'choice';
    if v_mine not in ('higher','lower') then raise exception 'bad guess'; end if;
    if coalesce(st->'guesses', '{}'::jsonb) ? me then
      return st;
    end if;
    v_picks := coalesce(st->'guesses', '{}'::jsonb) || jsonb_build_object(me, v_mine);
    if (select count(*) from jsonb_object_keys(v_picks)) < jsonb_array_length(players) then
      v_state := jsonb_set(st, '{guesses}', v_picks);
    else
      v_int := coalesce((st->>'current')::int, 1);
      v_answer := coalesce((sec->>'next')::int, v_int);
      if v_answer = v_int then
        v_result := 'same';
      elsif v_answer > v_int then
        v_result := 'higher';
      else
        v_result := 'lower';
      end if;
      if v_result <> 'same' then
        if v_picks->>(players->>0) = v_result then
          v_scores := jsonb_set(v_scores, array[players->>0],
                                to_jsonb(coalesce((v_scores->>(players->>0))::int, 0) + 1));
        end if;
        if v_picks->>(players->>1) = v_result then
          v_scores := jsonb_set(v_scores, array[players->>1],
                                to_jsonb(coalesce((v_scores->>(players->>1))::int, 0) + 1));
        end if;
      end if;
      v_over := coalesce((v_scores->>(players->>0))::int, 0) >= 5
                or coalesce((v_scores->>(players->>1))::int, 0) >= 5;
      v_winner := null;
      if v_over then
        if coalesce((v_scores->>(players->>0))::int, 0) < 5 then v_winner := players->>1;
        elsif coalesce((v_scores->>(players->>1))::int, 0) < 5 then v_winner := players->>0;
        end if;  -- both at the target in one round: nobody wins, it is a draw
      end if;
      v_int := coalesce((st->>'round')::int, 1) + 1;
      v_state := st || jsonb_build_object(
        'scores', v_scores, 'current', v_answer, 'guesses', '{}'::jsonb, 'round', v_int,
        'last', jsonb_build_object('round', st->'round',
                                   'cards', jsonb_build_array((st->>'current')::int, v_answer),
                                   'outcome', v_result,
                                   'guesses', v_picks),
        'winner', v_winner,
        'over', v_over);
      update public.game_secrets
         set payload = jsonb_build_object('next', 1 + ((v_answer * 7 + v_int * 5) % 9))
       where game_id = p_game;
    end if;

  -- word chain ------------------------------------------------------------
  elsif g.kind = 'wc' then
    -- 60 seconds a turn, timed by the server clock: whoever is on the clock
    -- when the deadline passes loses, even if nobody typed anything.
    v_turn_player := players->>(coalesce((st->>'turn')::int, 0));
    v_deadline := coalesce((st->>'turnStart')::bigint, v_now) + 60;
    if coalesce((st->>'over')::boolean, false) then
      v_state := st;
    elsif v_now >= v_deadline then
      v_state := st || jsonb_build_object('over', true, 'reason', 'timeout',
        'loser', v_turn_player,
        'winner', case when v_turn_player = players->>0 then players->>1 else players->>0 end);
    elsif act = 'timeout' then
      -- an early nudge from a client: the turn is still live, nothing changes
      v_state := st;
    elsif act <> 'word' then raise exception 'word chain takes a word';
    else
      if v_turn_player <> me then raise exception 'not your turn'; end if;
      v_word := public.wc_norm(coalesce(p_action->>'choice', ''));
      if length(v_word) < 2 then raise exception 'that word is too short'; end if;
      if not exists (select 1 from public.wc_words where w = v_word) then raise exception 'not a word'; end if;
      if coalesce(st->'used', '[]'::jsonb) ? v_word or left(v_word, 1) <> coalesce(st->>'need', '') then
        v_state := st || jsonb_build_object('over', true, 'loser', me,
          'winner', case when players->>0 = me then players->>1 else players->>0 end,
          'last', jsonb_build_object('word', p_action->>'choice', 'by', me, 'ok', false));
      else
        v_state := st || jsonb_build_object(
          'chain', coalesce(st->'chain', '[]'::jsonb) || to_jsonb(p_action->>'choice'),
          'used', coalesce(st->'used', '[]'::jsonb) || to_jsonb(v_word),
          'need', right(v_word, 1),
          'turnStart', v_now,
          'turn', (coalesce((st->>'turn')::int, 0) + 1) % jsonb_array_length(players),
          'last', jsonb_build_object('word', p_action->>'choice', 'by', me, 'ok', true),
          'over', right(v_word, 1) !~ '^[ابتثجحخدذرزسشصضطظعغفقكلمنهوي]$',
          'reason', case when right(v_word, 1) !~ '^[ابتثجحخدذرزسشصضطظعغفقكلمنهوي]$' then 'stuck' end);
      end if;
    end if;

  -- story relay -----------------------------------------------------------
  elsif g.kind = 'sr' then
    if act <> 'line' then raise exception 'story relay takes a line'; end if;
    if players->>(coalesce((st->>'turn')::int, 0)) <> me then raise exception 'not your turn'; end if;
    v_word := btrim(coalesce(p_action->>'choice', ''));
    if length(v_word) = 0 then raise exception 'that line is empty'; end if;
    v_state := st || jsonb_build_object(
      'lines', coalesce(st->'lines', '[]'::jsonb) || to_jsonb(v_word),
      'turn', (coalesce((st->>'turn')::int, 0) + 1) % jsonb_array_length(players),
      'over', jsonb_array_length(coalesce(st->'lines', '[]'::jsonb)) + 1 >= 6);

  -- emoji guess ------------------------------------------------------------
  elsif g.kind = 'eg' then
    if act <> 'guess' then raise exception 'emoji guess takes a guess'; end if;
    v_mine := btrim(coalesce(p_action->>'choice', ''));
    if length(v_mine) = 0 then raise exception 'empty guess'; end if;
    if coalesce(st->'guesses', '{}'::jsonb) ? me then return st; end if;
    v_picks := coalesce(st->'guesses', '{}'::jsonb) || jsonb_build_object(me, v_mine);
    if (select count(*) from jsonb_object_keys(v_picks)) < jsonb_array_length(players) then
      v_state := jsonb_set(st, '{guesses}', v_picks);
    else
      v_target := public.wc_norm(coalesce(sec->>'answer', ''));
      if public.wc_norm(v_picks->>(players->>0)) = v_target then
        v_scores := jsonb_set(v_scores, array[players->>0],
                              to_jsonb(coalesce((v_scores->>(players->>0))::int, 0) + 1));
      end if;
      if public.wc_norm(v_picks->>(players->>1)) = v_target then
        v_scores := jsonb_set(v_scores, array[players->>1],
                              to_jsonb(coalesce((v_scores->>(players->>1))::int, 0) + 1));
      end if;
      v_winner := null;
      if coalesce((v_scores->>(players->>0))::int, 0) >= 3 then v_winner := players->>0; end if;
      if coalesce((v_scores->>(players->>1))::int, 0) >= 3 then v_winner := players->>1; end if;
      v_int := coalesce((st->>'round')::int, 1) + 1;
      select b[((v_int * 7 + 3) % array_length(b, 1)) + 1] into v_word from public.game_eg_bank() b;
      if split_part(v_word, '|', 1) = coalesce(st->>'clue', '') then
        select b[((((v_int * 7 + 3) % array_length(b, 1)) + 1) % array_length(b, 1)) + 1]
          into v_word from public.game_eg_bank() b;
      end if;
      v_state := st || jsonb_build_object(
        'scores', v_scores, 'clue', split_part(v_word, '|', 1), 'guesses', '{}'::jsonb,
        'round', v_int,
        'last', jsonb_build_object('round', st->'round', 'clue', st->'clue',
                                   'answer', sec->>'answer', 'guesses', v_picks),
        'winner', v_winner,
        'over', v_winner is not null);
      update public.game_secrets
         set payload = jsonb_build_object('answer', split_part(v_word, '|', 2))
       where game_id = p_game;
    end if;

  -- twenty questions ------------------------------------------------------
  elsif g.kind = 'tq' then
    v_int := (select (i - 1)::int from jsonb_array_elements_text(players) with ordinality t(p, i) where p = me);
    if v_int is null then raise exception 'you are not a player in this game'; end if;
    if act = 'ask' then
      if v_int = coalesce((st->>'answerer')::int, 0) then raise exception 'the answerer does not ask'; end if;
      if coalesce((st->>'turn')::int, 1) <> v_int then raise exception 'not your turn to ask'; end if;
      v_choice := coalesce(st->'asked', '[]'::jsonb);
      if jsonb_array_length(v_choice) > 0 and (v_choice->-1->>'a') is null then
        raise exception 'wait for the answer first';
      end if;
      v_word := btrim(coalesce(p_action->>'choice', ''));
      if length(v_word) = 0 then raise exception 'empty question'; end if;
      v_state := jsonb_set(st, '{asked}',
        v_choice || jsonb_build_array(jsonb_build_object('by', me, 'q', v_word, 'a', null)));
    elsif act = 'answer' then
      if v_int <> coalesce((st->>'answerer')::int, 0) then raise exception 'only the answerer answers'; end if;
      v_mine := p_action->>'choice';
      if v_mine not in ('yes', 'no') then raise exception 'answer yes or no'; end if;
      v_choice := coalesce(st->'asked', '[]'::jsonb);
      if jsonb_array_length(v_choice) = 0 then raise exception 'nothing to answer'; end if;
      if (v_choice->-1->>'a') is not null then raise exception 'that question is already answered'; end if;
      v_choice := jsonb_set(v_choice, array[(jsonb_array_length(v_choice) - 1)::text, 'a'], to_jsonb(v_mine));
      if jsonb_array_length(v_choice) >= 20 then
        v_state := st || jsonb_build_object('asked', v_choice, 'over', true,
                                            'reveal', sec->>'secret', 'winner', null);
      else
        v_int := (select (i - 1)::int from jsonb_array_elements_text(players) with ordinality t(p, i)
                   where p = (v_choice->-1->>'by'));
        v_int := (v_int + 1) % jsonb_array_length(players);
        if v_int = coalesce((st->>'answerer')::int, 0) then
          v_int := (v_int + 1) % jsonb_array_length(players);
        end if;
        v_state := st || jsonb_build_object('asked', v_choice, 'turn', v_int);
      end if;
    elsif act = 'guess' then
      if v_int = coalesce((st->>'answerer')::int, 0) then raise exception 'the answerer does not guess'; end if;
      v_word := btrim(coalesce(p_action->>'choice', ''));
      if length(v_word) = 0 then raise exception 'empty guess'; end if;
      if coalesce(st->'guesses', '{}'::jsonb) ? me then return st; end if;
      if public.wc_norm(v_word) = public.wc_norm(coalesce(sec->>'secret', '')) then
        v_state := st || jsonb_build_object('over', true, 'winner', me, 'reveal', sec->>'secret');
      else
        v_state := jsonb_set(st, '{guesses}',
          coalesce(st->'guesses', '{}'::jsonb) || jsonb_build_object(me, v_word));
      end if;
    else
      raise exception 'twenty questions takes ask, answer or guess';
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
end $function$
