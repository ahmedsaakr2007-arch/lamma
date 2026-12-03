-- Lamma chat schema
-- Identity is a phone number typed by the user. It is NOT verified by SMS
-- (that costs money); this is recorded here and shown in the app's about screen.

create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  phone_e164 text not null unique,
  display_name text not null,
  avatar_url text,
  status_text text,
  last_seen_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('direct','group')),
  title text,
  avatar_url text,
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.conversation_members (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role text not null default 'member' check (role in ('member','admin')),
  joined_at timestamptz not null default now(),
  last_read_message_id bigint not null default 0,
  muted boolean not null default false,
  pinned boolean not null default false,
  archived boolean not null default false,
  primary key (conversation_id, user_id)
);

create table if not exists public.messages (
  id bigserial primary key,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  sender_id uuid not null references public.profiles(id) on delete cascade,
  client_id uuid not null default gen_random_uuid(),
  kind text not null default 'text'
    check (kind in ('text','image','video','voice','file','sticker','game','system')),
  body text not null default '',
  media_path text,
  media_mime text,
  media_bytes bigint,
  duration_ms integer,
  reply_to_id bigint references public.messages(id) on delete set null,
  forwarded_from uuid references public.profiles(id) on delete set null,
  deleted_for_all boolean not null default false,
  created_at timestamptz not null default now(),
  unique (sender_id, client_id)
);

create index if not exists messages_conversation_idx on public.messages (conversation_id, id desc);

create table if not exists public.message_receipts (
  message_id bigint not null references public.messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  delivered_at timestamptz,
  read_at timestamptz,
  primary key (message_id, user_id)
);

create table if not exists public.reactions (
  message_id bigint not null references public.messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  emoji text not null,
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, emoji)
);

create table if not exists public.deleted_messages (
  message_id bigint not null references public.messages(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  primary key (message_id, user_id)
);

create table if not exists public.typing (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  updated_at timestamptz not null default now(),
  primary key (conversation_id, user_id)
);

create table if not exists public.games (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  kind text not null,
  state jsonb not null default '{}'::jsonb,
  turn_user uuid references public.profiles(id) on delete set null,
  status text not null default 'open' check (status in ('open','finished','abandoned')),
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.game_moves (
  id bigserial primary key,
  game_id uuid not null references public.games(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

-- Private answers for the three guessing games (word, draw, forbidden). The
-- row both players stream never carries the answer; only the player who set it
-- can read this table, and guesses are checked by game_guess below.
create table if not exists public.game_secrets (
  game_id uuid primary key references public.games(id) on delete cascade,
  owner uuid not null references public.profiles(id) on delete cascade,
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create table if not exists public.scores (
  user_id uuid not null references public.profiles(id) on delete cascade,
  game_kind text not null,
  wins integer not null default 0,
  losses integer not null default 0,
  draws integer not null default 0,
  primary key (user_id, game_kind)
);

-- Room for stage 4 (calls). Nothing writes here yet.
create table if not exists public.calls (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  started_by uuid references public.profiles(id) on delete set null,
  kind text not null check (kind in ('audio','video')),
  status text not null default 'ringing' check (status in ('ringing','accepted','declined','missed','ended')),
  started_at timestamptz not null default now(),
  ended_at timestamptz
);

-- helpers
create or replace function public.is_member(conv uuid)
returns boolean language sql security definer stable as $$
  select exists (select 1 from public.conversation_members m
                 where m.conversation_id = conv and m.user_id = auth.uid());
$$;

create or replace function public.is_admin(conv uuid)
returns boolean language sql security definer stable as $$
  select exists (select 1 from public.conversation_members m
                 where m.conversation_id = conv and m.user_id = auth.uid() and m.role = 'admin');
$$;

-- row level security
alter table public.profiles enable row level security;
alter table public.conversations enable row level security;
alter table public.conversation_members enable row level security;
alter table public.messages enable row level security;
alter table public.message_receipts enable row level security;
alter table public.reactions enable row level security;
alter table public.deleted_messages enable row level security;
alter table public.typing enable row level security;
alter table public.games enable row level security;
alter table public.game_moves enable row level security;
alter table public.scores enable row level security;
alter table public.calls enable row level security;

-- profiles: anyone signed in can find anyone (classmates), you edit only your own
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated using (true);
drop policy if exists profiles_write on public.profiles;
create policy profiles_write on public.profiles for update to authenticated using (id = auth.uid()) with check (id = auth.uid());
drop policy if exists profiles_insert on public.profiles;
create policy profiles_insert on public.profiles for insert to authenticated with check (id = auth.uid());

-- conversations
drop policy if exists conversations_read on public.conversations;
create policy conversations_read on public.conversations for select to authenticated using (public.is_member(id) or created_by = auth.uid());
drop policy if exists conversations_insert on public.conversations;
create policy conversations_insert on public.conversations for insert to authenticated with check (created_by = auth.uid());
drop policy if exists conversations_update on public.conversations;
create policy conversations_update on public.conversations for update to authenticated using (public.is_admin(id) or created_by = auth.uid());

-- members
drop policy if exists members_read on public.conversation_members;
create policy members_read on public.conversation_members for select to authenticated using (public.is_member(conversation_id));
drop policy if exists members_insert on public.conversation_members;
create policy members_insert on public.conversation_members for insert to authenticated with check (public.is_admin(conversation_id) or user_id = auth.uid());
drop policy if exists members_update on public.conversation_members;
create policy members_update on public.conversation_members for update to authenticated using (user_id = auth.uid() or public.is_admin(conversation_id));
drop policy if exists members_delete on public.conversation_members;
create policy members_delete on public.conversation_members for delete to authenticated using (user_id = auth.uid() or public.is_admin(conversation_id));

-- messages
drop policy if exists messages_read on public.messages;
create policy messages_read on public.messages for select to authenticated using (public.is_member(conversation_id));
drop policy if exists messages_insert on public.messages;
create policy messages_insert on public.messages for insert to authenticated with check (sender_id = auth.uid() and public.is_member(conversation_id));
drop policy if exists messages_update on public.messages;
create policy messages_update on public.messages for update to authenticated using (sender_id = auth.uid() or public.is_admin(conversation_id));

-- receipts
drop policy if exists receipts_read on public.message_receipts;
create policy receipts_read on public.message_receipts for select to authenticated using (
  exists (select 1 from public.messages m where m.id = message_id and public.is_member(m.conversation_id)));
drop policy if exists receipts_write on public.message_receipts;
create policy receipts_write on public.message_receipts for insert to authenticated with check (user_id = auth.uid());
drop policy if exists receipts_update on public.message_receipts;
create policy receipts_update on public.message_receipts for update to authenticated using (user_id = auth.uid());

-- reactions
drop policy if exists reactions_read on public.reactions;
create policy reactions_read on public.reactions for select to authenticated using (
  exists (select 1 from public.messages m where m.id = message_id and public.is_member(m.conversation_id)));
drop policy if exists reactions_write on public.reactions;
create policy reactions_write on public.reactions for insert to authenticated with check (user_id = auth.uid());
drop policy if exists reactions_delete on public.reactions;
create policy reactions_delete on public.reactions for delete to authenticated using (user_id = auth.uid());

-- deleted for me
drop policy if exists deleted_own on public.deleted_messages;
create policy deleted_own on public.deleted_messages for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- typing
drop policy if exists typing_read on public.typing;
create policy typing_read on public.typing for select to authenticated using (public.is_member(conversation_id));
drop policy if exists typing_write on public.typing;
create policy typing_write on public.typing for insert to authenticated with check (user_id = auth.uid() and public.is_member(conversation_id));
drop policy if exists typing_update on public.typing;
create policy typing_update on public.typing for update to authenticated using (user_id = auth.uid());

-- games
alter table public.game_secrets enable row level security;
drop policy if exists game_secrets_owner on public.game_secrets;
create policy game_secrets_owner on public.game_secrets for all to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());

drop policy if exists games_read on public.games;
create policy games_read on public.games for select to authenticated using (public.is_member(conversation_id));
drop policy if exists games_insert on public.games;
create policy games_insert on public.games for insert to authenticated with check (created_by = auth.uid() and public.is_member(conversation_id));
drop policy if exists games_update on public.games;
create policy games_update on public.games for update to authenticated
using (
  public.is_member(conversation_id)
  and coalesce(state->'players', '[]'::jsonb) ? auth.uid()::text
);

drop policy if exists moves_read on public.game_moves;
create policy moves_read on public.game_moves for select to authenticated using (
  exists (select 1 from public.games g where g.id = game_id and public.is_member(g.conversation_id)));
drop policy if exists moves_insert on public.game_moves;
create policy moves_insert on public.game_moves for insert to authenticated with check (user_id = auth.uid());

-- scores: everyone can read, you write your own row
drop policy if exists scores_read on public.scores;
create policy scores_read on public.scores for select to authenticated using (true);
drop policy if exists scores_write on public.scores;
create policy scores_write on public.scores for insert to authenticated with check (user_id = auth.uid());
drop policy if exists scores_update on public.scores;
create policy scores_update on public.scores for update to authenticated using (user_id = auth.uid());

-- calls (stage 4)
drop policy if exists calls_read on public.calls;
create policy calls_read on public.calls for select to authenticated using (public.is_member(conversation_id));
drop policy if exists calls_insert on public.calls;
create policy calls_insert on public.calls for insert to authenticated with check (started_by = auth.uid() and public.is_member(conversation_id));

-- storage: private bucket for chat media
insert into storage.buckets (id, name, public, file_size_limit)
values ('media', 'media', false, 26214400)
on conflict (id) do update set file_size_limit = 26214400, public = false;

drop policy if exists media_read on storage.objects;
create policy media_read on storage.objects for select to authenticated using (bucket_id = 'media');
drop policy if exists media_write on storage.objects;
create policy media_write on storage.objects for insert to authenticated with check (bucket_id = 'media');

-- realtime: publish the tables the client subscribes to
alter publication supabase_realtime add table public.messages;
alter publication supabase_realtime add table public.typing;
alter publication supabase_realtime add table public.games;
alter publication supabase_realtime add table public.reactions;
alter publication supabase_realtime add table public.conversation_members;

-- hardening: membership and message guards, per-conversation storage (peer review, stage 2)
create or replace function public.guard_member_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.role = 'admin'
     and not public.is_admin(new.conversation_id)
     and not exists (select 1 from public.conversations c
                     where c.id = new.conversation_id and c.created_by = auth.uid()) then
    raise exception 'only an admin can add an admin';
  end if;
  return new;
end $$;

drop trigger if exists members_insert_guard on public.conversation_members;
create trigger members_insert_guard before insert on public.conversation_members
for each row execute function public.guard_member_insert();

create or replace function public.guard_member_update() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.conversation_id is distinct from old.conversation_id
     or new.user_id is distinct from old.user_id then
    raise exception 'membership identity cannot change';
  end if;
  if new.role is distinct from old.role and not public.is_admin(old.conversation_id) then
    raise exception 'only an admin can change a role';
  end if;
  return new;
end $$;

drop trigger if exists members_update_guard on public.conversation_members;
create trigger members_update_guard before update on public.conversation_members
for each row execute function public.guard_member_update();

drop policy if exists messages_update on public.messages;
create policy messages_update on public.messages for update to authenticated
  using (sender_id = auth.uid())
  with check (sender_id = auth.uid());

create or replace function public.guard_message_update() returns trigger
language plpgsql as $$
begin
  if new.id is distinct from old.id
     or new.conversation_id is distinct from old.conversation_id
     or new.sender_id is distinct from old.sender_id
     or new.client_id is distinct from old.client_id
     or new.kind is distinct from old.kind
     or new.created_at is distinct from old.created_at
     or new.reply_to_id is distinct from old.reply_to_id
     or new.forwarded_from is distinct from old.forwarded_from
     or new.duration_ms is distinct from old.duration_ms then
    raise exception 'only the message body, media and deletion state can change';
  end if;
  return new;
end $$;

drop trigger if exists messages_update_guard on public.messages;
create trigger messages_update_guard before update on public.messages
for each row execute function public.guard_message_update();

drop policy if exists media_read on storage.objects;
create policy media_read on storage.objects for select to authenticated
using (
  bucket_id = 'media' and (
    name like 'avatars/%'
    or (split_part(name,'/',1) ~ '^[0-9a-fA-F-]{36}$'
        and public.is_member((split_part(name,'/',1))::uuid))
  )
);

drop policy if exists media_write on storage.objects;
create policy media_write on storage.objects for insert to authenticated
with check (
  bucket_id = 'media' and (
    name like 'avatars/%'
    or (split_part(name,'/',1) ~ '^[0-9a-fA-F-]{36}$'
        and public.is_member((split_part(name,'/',1))::uuid))
  )
);

drop policy if exists media_delete on storage.objects;
create policy media_delete on storage.objects for delete to authenticated
using (bucket_id = 'media' and owner = auth.uid());

drop policy if exists media_update on storage.objects;
create policy media_update on storage.objects for update to authenticated
using (bucket_id = 'media' and owner = auth.uid());

-- Checks one guess of a guessing game against the private answer, so the
-- answer never has to reach the guesser's phone. Returns the new game state.
create or replace function public.game_guess(p_game uuid, p_choice jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  g public.games;
  st jsonb;
  sec jsonb;
  players jsonb;
  me text := auth.uid()::text;
  v_found jsonb;
  v_wrong jsonb;
  v_options jsonb;
  v_word text;
  v_target text;
  v_forbidden text;
  v_answer int;
  v_letter text;
  v_idx int;
  v_picked text;
  v_correct boolean;
  v_over boolean := false;
  v_winner text;
  v_state jsonb;
begin
  select * into g from public.games where id = p_game;
  if g.id is null then
    raise exception 'game not found';
  end if;
  if not public.is_member(g.conversation_id) then
    raise exception 'not a member of this conversation';
  end if;
  if g.status <> 'open' then
    return g.state;
  end if;
  st := g.state;
  players := coalesce(st->'players', '[]'::jsonb);
  if jsonb_array_length(players) < 2 or (players->>1) <> me then
    raise exception 'not your turn';
  end if;
  select payload into sec from public.game_secrets where game_id = p_game;
  sec := coalesce(sec, '{}'::jsonb);

  if g.kind = 'word' then
    v_word := sec->>'word';
    v_letter := p_choice #>> '{}';
    if v_word is null or v_letter is null or v_letter = '' then
      raise exception 'bad move';
    end if;
    v_found := coalesce(st->'found', '[]'::jsonb);
    v_wrong := coalesce(st->'wrong', '[]'::jsonb);
    if v_found ? v_letter or v_wrong ? v_letter then
      return st;
    end if;
    if position(v_letter in v_word) > 0 then
      v_found := v_found || to_jsonb(v_letter);
      v_over := not exists (
        select 1 from regexp_split_to_table(v_word, '') as c
        where c <> ' ' and not v_found ? c
      );
      v_state := st || jsonb_build_object('found', v_found, 'over', v_over,
        'winner', case when v_over then me else null end);
    else
      v_wrong := v_wrong || to_jsonb(v_letter);
      v_over := jsonb_array_length(v_wrong) >= coalesce((st->>'maxWrong')::int, 6);
      v_state := st || jsonb_build_object('wrong', v_wrong, 'over', v_over,
        'winner', case when v_over then players->>0 else null end);
    end if;
    if v_over then
      v_state := v_state || jsonb_build_object('reveal', v_word);
    end if;

  elsif g.kind = 'draw' then
    v_target := sec->>'target';
    v_answer := coalesce((sec->>'answer')::int, -1);
    v_idx := coalesce((p_choice #>> '{}')::int, -1);
    v_correct := v_idx = v_answer;
    v_state := st || jsonb_build_object('guess', v_idx, 'over', true,
      'winner', case when v_correct then me else players->>0 end,
      'reveal', v_target);

  elsif g.kind = 'forbidden' then
    v_target := sec->>'target';
    v_forbidden := sec->>'forbidden';
    v_options := coalesce(st->'options', '[]'::jsonb);
    v_idx := coalesce((p_choice #>> '{}')::int, -1);
    if v_idx < 0 or v_idx >= jsonb_array_length(v_options) then
      raise exception 'bad move';
    end if;
    if jsonb_array_length(coalesce(st->'picked', '[]'::jsonb)) < 3 then
      raise exception 'clues not picked yet';
    end if;
    v_picked := v_options->>v_idx;
    v_correct := v_picked = v_target;
    v_state := st || jsonb_build_object('guess', v_idx, 'over', true,
      'hitForbidden', v_picked = v_forbidden,
      'winner', case when v_correct then me else players->>0 end,
      'reveal', v_target);

  else
    raise exception 'this game is not checked on the server';
  end if;

  update public.games set state = v_state,
    status = case when coalesce((v_state->>'over')::boolean, false) then 'finished' else 'open' end,
    updated_at = now() where id = p_game;
  return v_state;
end;
$$;

grant select, insert, update, delete on public.game_secrets to authenticated;
grant execute on function public.game_guess(uuid, jsonb) to authenticated;

-- hardening round 2 (peer security review, run after the sections above)
-- 1. A move can only be added to a game in a conversation you belong to.
drop policy if exists moves_insert on public.game_moves;
create policy moves_insert on public.game_moves for insert to authenticated
with check (
  user_id = auth.uid()
  and exists (select 1 from public.games g where g.id = game_id and public.is_member(g.conversation_id))
);

-- 2. game_guess is for signed-in players only; the anon role cannot call it.
revoke execute on function public.game_guess(uuid, jsonb) from public, anon;
grant execute on function public.game_guess(uuid, jsonb) to authenticated;

-- 3. Message text size limit (10000 characters, as on the live database). NOT VALID keeps old rows untouched.
alter table public.messages drop constraint if exists messages_body_len;
alter table public.messages add constraint messages_body_len check (char_length(body) <= 10000) not valid;

-- hardening round 3 (same classes of defect, checked across the whole schema)
-- 1. Joining a chat: only an admin of it, or the person who created it, can add members.
--    (Before, anyone signed in could add themselves to any chat they knew the id of.)
drop policy if exists members_insert on public.conversation_members;
create policy members_insert on public.conversation_members for insert to authenticated
with check (
  public.is_admin(conversation_id)
  or exists (select 1 from public.conversations c where c.id = conversation_id and c.created_by = auth.uid())
);

-- 2. Receipts and reactions only on messages of chats you belong to.
drop policy if exists receipts_write on public.message_receipts;
create policy receipts_write on public.message_receipts for insert to authenticated with check (
  user_id = auth.uid()
  and exists (select 1 from public.messages m where m.id = message_id and public.is_member(m.conversation_id)));
drop policy if exists reactions_write on public.reactions;
create policy reactions_write on public.reactions for insert to authenticated with check (
  user_id = auth.uid()
  and exists (select 1 from public.messages m where m.id = message_id and public.is_member(m.conversation_id)));

-- 3. A game's private answer can only be created by the player who sets it (first player of the game).
drop policy if exists game_secrets_owner on public.game_secrets;
drop policy if exists game_secrets_read on public.game_secrets;
create policy game_secrets_read on public.game_secrets for select to authenticated using (owner = auth.uid());
drop policy if exists game_secrets_insert on public.game_secrets;
create policy game_secrets_insert on public.game_secrets for insert to authenticated with check (
  owner = auth.uid()
  and exists (select 1 from public.games g
              where g.id = game_id and public.is_member(g.conversation_id)
                and g.state->'players'->>0 = auth.uid()::text));
drop policy if exists game_secrets_update on public.game_secrets;
create policy game_secrets_update on public.game_secrets for update to authenticated
  using (owner = auth.uid()) with check (owner = auth.uid());
drop policy if exists game_secrets_delete on public.game_secrets;
create policy game_secrets_delete on public.game_secrets for delete to authenticated using (owner = auth.uid());

-- 4. Helper functions are for signed-in users only.
revoke execute on function public.is_member(uuid) from public, anon;
revoke execute on function public.is_admin(uuid) from public, anon;
grant execute on function public.is_member(uuid) to authenticated;
grant execute on function public.is_admin(uuid) to authenticated;

-- 5. A game whose state says it is over is always closed, whoever wrote the state,
--    except a game a player deliberately closed (the app writes over=true,
--    abandoned=true for that), which keeps status abandoned.
create or replace function public.games_status_guard() returns trigger
language plpgsql as $$
begin
  if coalesce((new.state->>'over')::boolean, false) then
    if coalesce((new.state->>'abandoned')::boolean, false) then
      -- a deliberately closed game is never left open
      if new.status = 'open' then new.status := 'abandoned'; end if;
    elsif new.status <> 'abandoned' then
      new.status := 'finished';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists games_close_finished on public.games;
drop trigger if exists games_status_guard on public.games;
create trigger games_status_guard before insert or update on public.games
for each row execute function public.games_status_guard();

-- 6. Length caps on the other free-text and json columns (NOT VALID: old rows are left alone).
alter table public.profiles drop constraint if exists profiles_len;
alter table public.profiles add constraint profiles_len check (
  (display_name is null or char_length(display_name) <= 60)
  and (status_text is null or char_length(status_text) <= 140)
  and (phone_e164 is null or char_length(phone_e164) <= 20)
  and (avatar_url is null or char_length(avatar_url) <= 500)) not valid;
alter table public.conversations drop constraint if exists conversations_len;
alter table public.conversations add constraint conversations_len check (
  char_length(coalesce(title, '')) <= 80 and char_length(coalesce(avatar_url, '')) <= 500) not valid;
alter table public.reactions drop constraint if exists reactions_emoji_len;
alter table public.reactions add constraint reactions_emoji_len check (char_length(emoji) <= 16) not valid;
alter table public.messages drop constraint if exists messages_media_len;
alter table public.messages add constraint messages_media_len check (
  (media_path is null or char_length(media_path) <= 300)
  and (media_mime is null or char_length(media_mime) <= 100)) not valid;
alter table public.games drop constraint if exists games_state_len;
alter table public.games add constraint games_state_len check (pg_column_size(state) <= 65536) not valid;
alter table public.game_moves drop constraint if exists game_moves_size;
alter table public.game_moves drop constraint if exists moves_payload_len;
alter table public.game_moves add constraint moves_payload_len check (pg_column_size(payload) <= 65536) not valid;
alter table public.game_secrets drop constraint if exists game_secrets_size;
alter table public.game_secrets drop constraint if exists secrets_payload_len;
alter table public.game_secrets add constraint secrets_payload_len check (pg_column_size(payload) <= 65536) not valid;
