-- Lamma live schema dump - fresh-database source of truth
-- Project: ihrpcuwryvsozqrgzvsf (Supabase, free plan). Read from live catalogs on 2026-12-06,
-- after the 09:34 table-privilege revoke, the 09:37 default-privilege revoke, and the 10:48-11:20
-- rate-limiter window.
-- Generated from live catalogs only (pg_catalog), never from a repo file. Not executed anywhere.
--
-- This file both CREATES and RESTRICTS. A restore script that only adds grants is how a database
-- drifts back open, so it opens with the default-privilege revokes, then creates objects, then
-- strips every client privilege before granting back exactly what live has.
-- It is a build-from-empty script, not a migration: run against an existing database it does not
-- re-apply the baseline revokes to objects it did not create, and it will not close a table that
-- already exists with broader grants. On an existing database, read relacl per table instead.
--
-- ORDER, and why:
--   1  default-privilege baseline   must run before any object is created
--   2  extensions, types
--   3  sequences                    before the tables whose DEFAULTs call nextval()
--   4  tables, constraints, indexes
--   5  functions                    dependency-ordered, so a helper exists before its caller
--   6  triggers, RLS, policies      policies call the helper functions, so functions come first
--   7  baseline revokes             strip every client privilege from every table
--   8  grants, column grants, default privileges, ownership
--
-- WHAT THIS FILE DOES NOT REPRODUCE FAITHFULLY
-- 1. Supabase-managed roles and schemas are assumed to exist: postgres, supabase_admin, anon,
--    authenticated, service_role, agent_readonly; schemas public, auth, storage, vault, extensions.
--    agent_readonly is created out-of-band (nologin, granted to postgres) and its CREATE ROLE is not
--    in this file.
-- 2. The auth schema: auth.users, auth.uid(), auth.jwt(), Supabase's own auth triggers, RLS on auth
--    tables. Only our trigger on auth.users appears, at the end of the triggers section.
-- 3. supabase_admin's default privileges CANNOT be altered by postgres (ERROR 42501). They still grant
--    DELETE, INSERT, SELECT, UPDATE, TRUNCATE, REFERENCES, TRIGGER and MAINTAIN on tables to anon and
--    authenticated, EXECUTE on functions to anon, and SELECT/UPDATE/USAGE on sequences. Any table or
--    function created by supabase_admin therefore comes back open. The statements are included below
--    as comments, because running them as postgres fails.
-- 4. Eleven functions carry no explicit ACL and therefore inherit PostgreSQL's default EXECUTE to
--    PUBLIC (anon included): game_draw_sets, game_forbidden_sets, game_shuffle, game_trivia_bank, game_word_bank, game_wyr_questions, games_status_guard, guard_conversation_update, guard_member_insert, guard_member_update, guard_message_update. The trigger functions among them cannot be called directly; the
--    game_* helpers read no table data. Live is like this, so the dump is like this.
-- 5. No views exist in schema public on live, so there is no views section. profiles_public and
--    profiles_me exist only on TEST.
-- 6. Not included: table and column COMMENTs, sequence last_value, storage buckets and policies,
--    realtime publication membership, database settings, and grants outside schema public.
-- 7. Function bodies come from pg_get_functiondef (deploy-time text, including SECURITY DEFINER and
--    SET search_path); owners are restated after each.
-- 8. Constraint and index definitions come from pg_get_constraintdef/pg_get_indexdef, so references
--    inside them are unqualified: run with public in search_path.
-- 9. Rate limiting: rate_events, rate_take and rate_guard are here with their triggers on messages and
--    conversations. The media branch of rate_guard tests tg_table_name='objects', so it would need a
--    trigger on storage.objects, and live has none: the only two triggers there are storage's own
--    protect_objects_delete and update_objects_updated_at. Media uploads are NOT rate limited, and that
--    is a DECISION, not an oversight (main, 2026-12-06 10:57): no code of ours goes inside a
--    platform-managed table for a project this small - if the platform changes that schema the trigger
--    either vanishes silently or breaks uploads. If media abuse ever shows up, the fix is a bucket-level
--    policy or a server-side upload path, never a trigger on storage.objects.
-- 10. Connection logging is OFF and cannot be turned on from SQL: alter role postgres set
--    log_connections fails 55P02 (cannot be set after connection start) and alter system fails 42501.
--    DECISION (main, 2026-12-06 10:57): dropped - no support ticket, slow queries are the half that pays
--    for itself. Slow-query logging IS on: alter role postgres set log_min_duration_statement = '1s', and
--    it was proven to emit - a 1202.983 ms statement appeared in postgres_logs at 08:55:37Z on 2026-12-06.


-- ---------- default-privilege baseline (runs before anything is created)

-- A fresh Supabase database hands these to anon and authenticated on every new object.
-- Remove them for the role we can alter. Without this, every table created below would
-- silently come back with TRUNCATE, REFERENCES, TRIGGER and MAINTAIN for both client roles.
alter default privileges for role postgres in schema public revoke truncate, references, trigger, maintain on tables from anon, authenticated;
alter default privileges for role postgres in schema public revoke execute on functions from anon;
-- supabase_admin's defaults cannot be changed by postgres (ERROR 42501: permission denied to change
-- default privileges). Left here as documentation, not executable as postgres:
--   alter default privileges for role supabase_admin in schema public revoke truncate, references, trigger, maintain on tables from anon, authenticated;
--   alter default privileges for role supabase_admin in schema public revoke execute on functions from anon;

-- ---------- extensions

create extension if not exists pg_stat_statements with schema extensions version '1.11';
create extension if not exists pgcrypto with schema extensions version '1.3';
create extension if not exists plpgsql with schema pg_catalog version '1.0';
create extension if not exists supabase_vault with schema vault version '0.3.2';
create extension if not exists "uuid-ossp" with schema extensions version '1.1';

-- ---------- types


-- ---------- sequences

create sequence if not exists public.game_moves_id_seq;
alter sequence public.game_moves_id_seq owned by public.game_moves.id;
create sequence if not exists public.messages_id_seq;
alter sequence public.messages_id_seq owned by public.messages.id;
create sequence if not exists public.rate_events_id_seq;
alter sequence public.rate_events_id_seq owned by public.rate_events.id;

-- ---------- tables

create table if not exists public.calls (
    id uuid default gen_random_uuid() not null,
    conversation_id uuid not null,
    started_by uuid,
    kind text not null,
    status text default 'ringing'::text not null,
    started_at timestamp with time zone default now() not null,
    ended_at timestamp with time zone
);
create table if not exists public.conversation_keys (
    conversation_id uuid not null,
    version integer not null,
    user_id uuid not null,
    sealed text not null,
    created_by uuid default auth.uid() not null,
    created_at timestamp with time zone default now() not null
);
create table if not exists public.conversation_members (
    conversation_id uuid not null,
    user_id uuid not null,
    role text default 'member'::text not null,
    joined_at timestamp with time zone default now() not null,
    last_read_message_id bigint default 0 not null,
    muted boolean default false not null,
    pinned boolean default false not null,
    archived boolean default false not null
);
create table if not exists public.conversations (
    id uuid default gen_random_uuid() not null,
    kind text not null,
    title text,
    avatar_url text,
    created_by uuid,
    created_at timestamp with time zone default now() not null,
    closed_at timestamp with time zone,
    closed_by uuid
);
create table if not exists public.deleted_messages (
    message_id bigint not null,
    user_id uuid not null
);
create table if not exists public.game_moves (
    id bigint default nextval('game_moves_id_seq'::regclass) not null,
    game_id uuid not null,
    user_id uuid not null,
    payload jsonb default '{}'::jsonb not null,
    created_at timestamp with time zone default now() not null
);
create table if not exists public.game_secrets (
    game_id uuid not null,
    owner uuid not null,
    payload jsonb default '{}'::jsonb not null,
    created_at timestamp with time zone default now() not null
);
create table if not exists public.games (
    id uuid default gen_random_uuid() not null,
    conversation_id uuid not null,
    kind text not null,
    state jsonb default '{}'::jsonb not null,
    turn_user uuid,
    status text default 'open'::text not null,
    created_by uuid,
    created_at timestamp with time zone default now() not null,
    updated_at timestamp with time zone default now() not null
);
create table if not exists public.key_backups (
    user_id uuid not null,
    wrapped jsonb not null,
    updated_at timestamp with time zone default now() not null
);
create table if not exists public.mail_senders (
    name text not null,
    priority integer not null,
    host text not null,
    port integer not null,
    smtp_user text,
    from_email text not null,
    secret_user_name text,
    secret_pass_name text not null,
    enabled boolean default true not null,
    sent_day date,
    sent_today integer default 0 not null,
    disabled_until timestamp with time zone,
    last_error_at timestamp with time zone
);
create table if not exists public.message_receipts (
    message_id bigint not null,
    user_id uuid not null,
    delivered_at timestamp with time zone,
    read_at timestamp with time zone
);
create table if not exists public.messages (
    id bigint default nextval('messages_id_seq'::regclass) not null,
    conversation_id uuid not null,
    sender_id uuid not null,
    client_id uuid default gen_random_uuid() not null,
    kind text default 'text'::text not null,
    body text default ''::text not null,
    media_path text,
    media_mime text,
    media_bytes bigint,
    duration_ms integer,
    reply_to_id bigint,
    forwarded_from uuid,
    deleted_for_all boolean default false not null,
    created_at timestamp with time zone default now() not null
);
create table if not exists public.profiles (
    id uuid not null,
    phone_e164 text,
    display_name text not null,
    avatar_url text,
    status_text text,
    last_seen_at timestamp with time zone default now() not null,
    created_at timestamp with time zone default now() not null,
    username text,
    public_key text
);
create table if not exists public.rate_events (
    id bigint default nextval('rate_events_id_seq'::regclass) not null,
    user_id uuid not null,
    action text not null,
    at timestamp with time zone default now() not null
);
create table if not exists public.reactions (
    message_id bigint not null,
    user_id uuid not null,
    emoji text not null,
    created_at timestamp with time zone default now() not null
);
create table if not exists public.scores (
    user_id uuid not null,
    game_kind text not null,
    wins integer default 0 not null,
    losses integer default 0 not null,
    draws integer default 0 not null
);
create table if not exists public.typing (
    conversation_id uuid not null,
    user_id uuid not null,
    updated_at timestamp with time zone default now() not null
);

-- ---------- constraints

alter table calls add constraint calls_pkey PRIMARY KEY (id);
alter table calls add constraint calls_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE;
alter table calls add constraint calls_started_by_fkey FOREIGN KEY (started_by) REFERENCES profiles(id) ON DELETE SET NULL;
alter table calls add constraint calls_kind_check CHECK ((kind = ANY (ARRAY['audio'::text, 'video'::text])));
alter table calls add constraint calls_status_check CHECK ((status = ANY (ARRAY['ringing'::text, 'accepted'::text, 'declined'::text, 'missed'::text, 'ended'::text])));
alter table conversation_keys add constraint conversation_keys_pkey PRIMARY KEY (conversation_id, version, user_id);
alter table conversation_keys add constraint conversation_keys_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE;
alter table conversation_keys add constraint conversation_keys_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE CASCADE;
alter table conversation_keys add constraint conversation_keys_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table conversation_keys add constraint conversation_keys_sealed_check CHECK (((char_length(sealed) >= 60) AND (char_length(sealed) <= 400)));
alter table conversation_keys add constraint conversation_keys_version_check CHECK (((version >= 1) AND (version < 100000)));
alter table conversation_members add constraint conversation_members_pkey PRIMARY KEY (conversation_id, user_id);
alter table conversation_members add constraint conversation_members_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE;
alter table conversation_members add constraint conversation_members_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table conversation_members add constraint conversation_members_role_check CHECK ((role = ANY (ARRAY['member'::text, 'admin'::text])));
alter table conversations add constraint conversations_pkey PRIMARY KEY (id);
alter table conversations add constraint conversations_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL;
alter table conversations add constraint conversations_kind_check CHECK ((kind = ANY (ARRAY['direct'::text, 'group'::text])));
alter table conversations add constraint conversations_len CHECK ((((title IS NULL) OR (char_length(title) <= 80)) AND ((avatar_url IS NULL) OR (char_length(avatar_url) <= 500))));
alter table deleted_messages add constraint deleted_messages_pkey PRIMARY KEY (message_id, user_id);
alter table deleted_messages add constraint deleted_messages_message_id_fkey FOREIGN KEY (message_id) REFERENCES messages(id) ON DELETE CASCADE;
alter table deleted_messages add constraint deleted_messages_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table game_moves add constraint game_moves_pkey PRIMARY KEY (id);
alter table game_moves add constraint game_moves_game_id_fkey FOREIGN KEY (game_id) REFERENCES games(id) ON DELETE CASCADE;
alter table game_moves add constraint game_moves_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table game_moves add constraint moves_payload_len CHECK ((pg_column_size(payload) <= 65536));
alter table game_secrets add constraint game_secrets_pkey PRIMARY KEY (game_id);
alter table game_secrets add constraint game_secrets_game_id_fkey FOREIGN KEY (game_id) REFERENCES games(id) ON DELETE CASCADE;
alter table game_secrets add constraint game_secrets_owner_fkey FOREIGN KEY (owner) REFERENCES profiles(id) ON DELETE CASCADE;
alter table game_secrets add constraint secrets_payload_len CHECK ((pg_column_size(payload) <= 65536));
alter table games add constraint games_pkey PRIMARY KEY (id);
alter table games add constraint games_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE;
alter table games add constraint games_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL;
alter table games add constraint games_turn_user_fkey FOREIGN KEY (turn_user) REFERENCES profiles(id) ON DELETE SET NULL;
alter table games add constraint games_state_len CHECK ((pg_column_size(state) <= 65536));
alter table games add constraint games_status_check CHECK ((status = ANY (ARRAY['open'::text, 'finished'::text, 'abandoned'::text])));
alter table key_backups add constraint key_backups_pkey PRIMARY KEY (user_id);
alter table key_backups add constraint key_backups_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table key_backups add constraint key_backups_len CHECK ((pg_column_size(wrapped) <= 2048));
alter table mail_senders add constraint mail_senders_pkey PRIMARY KEY (name);
alter table message_receipts add constraint message_receipts_pkey PRIMARY KEY (message_id, user_id);
alter table message_receipts add constraint message_receipts_message_id_fkey FOREIGN KEY (message_id) REFERENCES messages(id) ON DELETE CASCADE;
alter table message_receipts add constraint message_receipts_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table messages add constraint messages_pkey PRIMARY KEY (id);
alter table messages add constraint messages_sender_id_client_id_key UNIQUE (sender_id, client_id);
alter table messages add constraint messages_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE;
alter table messages add constraint messages_forwarded_from_fkey FOREIGN KEY (forwarded_from) REFERENCES profiles(id) ON DELETE SET NULL;
alter table messages add constraint messages_reply_to_id_fkey FOREIGN KEY (reply_to_id) REFERENCES messages(id) ON DELETE SET NULL;
alter table messages add constraint messages_sender_id_fkey FOREIGN KEY (sender_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table messages add constraint messages_body_len CHECK (((body IS NULL) OR (length(body) <= 20000)));
alter table messages add constraint messages_kind_check CHECK ((kind = ANY (ARRAY['text'::text, 'image'::text, 'video'::text, 'voice'::text, 'file'::text, 'sticker'::text, 'game'::text, 'system'::text])));
alter table messages add constraint messages_media_len CHECK ((((media_path IS NULL) OR (char_length(media_path) <= 300)) AND ((media_mime IS NULL) OR (char_length(media_mime) <= 100))));
alter table profiles add constraint profiles_pkey PRIMARY KEY (id);
alter table profiles add constraint profiles_phone_e164_key UNIQUE (phone_e164);
alter table profiles add constraint profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;
alter table profiles add constraint profiles_len CHECK ((((display_name IS NULL) OR (char_length(display_name) <= 60)) AND ((status_text IS NULL) OR (char_length(status_text) <= 140)) AND ((phone_e164 IS NULL) OR (char_length(phone_e164) <= 20)) AND ((avatar_url IS NULL) OR (char_length(avatar_url) <= 500))));
alter table profiles add constraint profiles_public_key_len CHECK (((public_key IS NULL) OR ((char_length(public_key) >= 40) AND (char_length(public_key) <= 64))));
alter table profiles add constraint profiles_username_fmt CHECK (((username IS NULL) OR (username ~ '^[a-z0-9_]{3,20}$'::text)));
alter table rate_events add constraint rate_events_pkey PRIMARY KEY (id);
alter table reactions add constraint reactions_pkey PRIMARY KEY (message_id, user_id, emoji);
alter table reactions add constraint reactions_message_id_fkey FOREIGN KEY (message_id) REFERENCES messages(id) ON DELETE CASCADE;
alter table reactions add constraint reactions_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table reactions add constraint reactions_emoji_len CHECK ((char_length(emoji) <= 16));
alter table scores add constraint scores_pkey PRIMARY KEY (user_id, game_kind);
alter table scores add constraint scores_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;
alter table typing add constraint typing_pkey PRIMARY KEY (conversation_id, user_id);
alter table typing add constraint typing_conversation_id_fkey FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE;
alter table typing add constraint typing_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE;

-- ---------- indexes

CREATE INDEX conversation_keys_user_idx ON public.conversation_keys USING btree (user_id, conversation_id);
CREATE INDEX messages_conversation_idx ON public.messages USING btree (conversation_id, id DESC);
CREATE UNIQUE INDEX profiles_username_key ON public.profiles USING btree (username);
CREATE INDEX rate_events_lookup ON public.rate_events USING btree (user_id, action, at DESC);

-- ---------- functions (dependency order: helper before caller)

CREATE OR REPLACE FUNCTION public.game_draw_sets()
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select '[
    ["شمس","قمر","بحر","جبل"],
    ["بيت","باب","شجرة","عربية"],
    ["قطة","كلب","عصفور","سمكة"],
    ["تفاحة","موزة","برتقان","عنب"]
  ]'::jsonb;
$function$
;
alter function game_draw_sets() owner to postgres;
CREATE OR REPLACE FUNCTION public.game_forbidden_sets()
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select '[
    {"target":"شمس","options":["شمس","قمر","نجم","سحابة","مصباح","نار"],"forbidden":"نار",
     "clues":["نور","سما","حرارة","صيف","أصفر","فجر","ضوء","شروق"]},
    {"target":"بحر","options":["بحر","نهر","مسبح","مطر","سفينة","ملح"],"forbidden":"ملح",
     "clues":["موج","أزرق","سمك","رمل","غرق","مياه","مركب","شاطئ"]},
    {"target":"قطة","options":["قطة","كلب","فأر","أسد","أرنب","عصفور"],"forbidden":"كلب",
     "clues":["مواء","فراء","ذيل","مخالب","بيت","حليب","ناعم","عين"]}
  ]'::jsonb;
$function$
;
alter function game_forbidden_sets() owner to postgres;
CREATE OR REPLACE FUNCTION public.game_shuffle(p jsonb)
 RETURNS jsonb
 LANGUAGE sql
AS $function$
  select coalesce(jsonb_agg(value order by random()), '[]'::jsonb) from jsonb_array_elements(p);
$function$
;
alter function game_shuffle(jsonb) owner to postgres;
CREATE OR REPLACE FUNCTION public.game_trivia_bank()
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select '[
    {"q":"أكبر كوكب في المجموعة الشمسية؟","options":["المشتري","زحل","الأرض","نبتون"],"answer":0},
    {"q":"عاصمة مصر؟","options":["الإسكندرية","القاهرة","أسوان","طنطا"],"answer":1},
    {"q":"كم عدد أيام السنة الميلادية؟","options":["364","365","366","360"],"answer":1},
    {"q":"أي حيوان يُعرف بسفينة الصحراء؟","options":["الحصان","الجمل","الفيل","الأسد"],"answer":1},
    {"q":"ما أطول نهر في العالم؟","options":["النيل","الأمازون","المسيسيبي","الدانوب"],"answer":0},
    {"q":"كم عدد قارات العالم؟","options":["5","6","7","8"],"answer":2}
  ]'::jsonb;
$function$
;
alter function game_trivia_bank() owner to postgres;
CREATE OR REPLACE FUNCTION public.game_word_bank()
 RETURNS text[]
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select array['مدرسة','قهوة','شمس','كتاب','بحر','صديق','لعبة','قمر',
               'باب','سماء','حاسوب','شجرة','ملعب','عصفور','مفتاح','سحابة']::text[];
$function$
;
alter function game_word_bank() owner to postgres;
CREATE OR REPLACE FUNCTION public.game_wyr_questions()
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select '[
    ["قهوة","شاي"], ["بحر","جبل"], ["فطار","عشا"],
    ["ليل","نهار"], ["كتاب","فيلم"], ["قعدة البيت","خروجة"]
  ]'::jsonb;
$function$
;
alter function game_wyr_questions() owner to postgres;
CREATE OR REPLACE FUNCTION public.games_status_guard()
 RETURNS trigger
 LANGUAGE plpgsql
AS $function$
begin
  if coalesce((new.state->>'over')::boolean, false) then
    if coalesce((new.state->>'abandoned')::boolean, false) then
      -- a deliberately closed game is never left open
      if new.status = 'open' then new.status := 'abandoned'; end if;
    elsif new.status <> 'abandoned' then
      -- and a closed game is never resurrected as finished by a stale client
      new.status := 'finished';
    end if;
  end if;
  return new;
end $function$
;
alter function games_status_guard() owner to postgres;
CREATE OR REPLACE FUNCTION public.guard_conversation_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  -- created_by may only become null through the foreign key cascade when a
  -- profile is deleted, which runs without a signed-in user
  if new.created_by is distinct from old.created_by
     and (new.created_by is not null or auth.uid() is not null) then
    raise exception 'the chat creator cannot change';
  end if;
  if new.id is distinct from old.id or new.kind is distinct from old.kind then
    raise exception 'a chat id and kind cannot change';
  end if;
  return new;
end $function$
;
alter function guard_conversation_update() owner to postgres;
CREATE OR REPLACE FUNCTION public.guard_member_insert()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.role = 'admin'
     and not exists (select 1 from public.conversations c
                     where c.id = new.conversation_id and c.created_by = auth.uid()) then
    raise exception 'only the chat creator can add an admin';
  end if;
  return new;
end $function$
;
alter function guard_member_insert() owner to postgres;
CREATE OR REPLACE FUNCTION public.guard_member_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_creator uuid;
begin
  if new.conversation_id is distinct from old.conversation_id
     or new.user_id is distinct from old.user_id then
    raise exception 'membership identity cannot change';
  end if;
  if new.role is distinct from old.role then
    select c.created_by into v_creator from public.conversations c where c.id = old.conversation_id;
    if v_creator is distinct from auth.uid() then
      raise exception 'only the chat creator can change roles';
    end if;
    if old.user_id = v_creator then
      raise exception 'the creator keeps their role';
    end if;
  end if;
  return new;
end $function$
;
alter function guard_member_update() owner to postgres;
CREATE OR REPLACE FUNCTION public.guard_message_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  if auth.uid() is distinct from old.sender_id then
    if new.deleted_for_all is not true
       or coalesce(new.body, '') <> ''
       or new.media_path is not null
       or new.media_mime is not null
       or new.media_bytes is not null then
      raise exception 'only the sender can edit a message';
    end if;
  end if;
  return new;
end $function$
;
alter function guard_message_update() owner to postgres;
CREATE OR REPLACE FUNCTION public.handle_new_user()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  insert into public.profiles (id, display_name)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''),
                                nullif(split_part(coalesce(new.email, ''), '@', 1), ''), 'user'), 60))
  on conflict (id) do nothing;
  return new;
end $function$
;
alter function handle_new_user() owner to postgres;
CREATE OR REPLACE FUNCTION public.is_admin(conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
AS $function$
  select exists (select 1 from public.conversation_members m
                 where m.conversation_id = conv and m.user_id = auth.uid() and m.role = 'admin');
$function$
;
alter function is_admin(uuid) owner to postgres;
CREATE OR REPLACE FUNCTION public.is_creator(conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.conversations c where c.id = conv and c.created_by = auth.uid());
$function$
;
alter function is_creator(uuid) owner to postgres;
CREATE OR REPLACE FUNCTION public.is_member(conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
AS $function$
  select exists (select 1 from public.conversation_members m
                 where m.conversation_id = conv and m.user_id = auth.uid());
$function$
;
alter function is_member(uuid) owner to postgres;
CREATE OR REPLACE FUNCTION public.mail_fail(p_name text)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ update mail_senders set disabled_until=now()+interval '1 hour', last_error_at=now() where name=p_name $function$
;
alter function mail_fail(text) owner to postgres;
CREATE OR REPLACE FUNCTION public.mail_ok(p_name text, p_day date)
 RETURNS void
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ update mail_senders set sent_today=sent_today+1, sent_day=p_day where name=p_name $function$
;
alter function mail_ok(text,date) owner to postgres;
CREATE OR REPLACE FUNCTION public.mail_pick(p_day date, p_cap integer)
 RETURNS SETOF mail_senders
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  update mail_senders set sent_today=0, sent_day=p_day where sent_day is distinct from p_day;
  return query select * from mail_senders where enabled and (disabled_until is null or disabled_until<now()) and sent_today<p_cap order by priority;
end $function$
;
alter function mail_pick(date,integer) owner to postgres;
CREATE OR REPLACE FUNCTION public.rate_take(p_action text, p_limit integer, p_window interval)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_key text := p_action || '|' || p_window::text;
  v_count integer;
begin
  if v_uid is null then
    return;
  end if;
  select count(*) into v_count from public.rate_events
   where user_id = v_uid and action = v_key and at > now() - p_window;
  if v_count >= p_limit then
    raise exception 'rate_limited' using errcode = 'PT429',
      detail = format('%s per %s', p_limit, p_window), hint = p_action;
  end if;
  insert into public.rate_events (user_id, action) values (v_uid, v_key);
  if random() < 0.01 then
    delete from public.rate_events where at < now() - interval '2 days';
  end if;
end $function$
;
alter function rate_take(text,integer,interval) owner to postgres;
CREATE OR REPLACE FUNCTION public.shares_chat(other uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.conversation_members a
                 join public.conversation_members b on a.conversation_id = b.conversation_id
                 where a.user_id = auth.uid() and b.user_id = other);
$function$
;
alter function shares_chat(uuid) owner to postgres;
CREATE OR REPLACE FUNCTION public.chat_key_status(conv uuid)
 RETURNS TABLE(current_version integer, current_at timestamp with time zone, missing uuid[], stale boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select v.ver,
         (select min(k.created_at) from public.conversation_keys k where k.conversation_id = conv and k.version = v.ver),
         coalesce((select array_agg(m.user_id) from public.conversation_members m
                   where m.conversation_id = conv
                     and not exists (select 1 from public.conversation_keys k
                                     where k.conversation_id = conv and k.version = v.ver and k.user_id = m.user_id)), '{}'),
         exists (select 1 from public.conversation_keys k
                 where k.conversation_id = conv and k.version = v.ver
                   and not exists (select 1 from public.conversation_members m
                                   where m.conversation_id = conv and m.user_id = k.user_id))
  from (select coalesce(max(version), 0) as ver from public.conversation_keys where conversation_id = conv) v
  where public.is_member(conv);
$function$
;
alter function chat_key_status(uuid) owner to postgres;
CREATE OR REPLACE FUNCTION public.find_by_username(name text)
 RETURNS TABLE(id uuid, display_name text, avatar_url text, status_text text, last_seen_at timestamp with time zone, created_at timestamp with time zone, username text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  perform public.rate_take('find_username', 120, interval '1 hour');
  return query
    select p.id, p.display_name, p.avatar_url, p.status_text, p.last_seen_at, p.created_at, p.username
    from public.profiles p
    where p.username = lower(trim(name)) and p.id <> auth.uid()
    limit 1;
end $function$
;
alter function find_by_username(text) owner to postgres;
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
end $function$
;
alter function game_move(uuid,jsonb) owner to postgres;
CREATE OR REPLACE FUNCTION public.game_start(p_conversation uuid, p_kind text, p_players uuid[] DEFAULT NULL::uuid[])
 RETURNS games
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;
alter function game_start(uuid,text,uuid[]) owner to postgres;
CREATE OR REPLACE FUNCTION public.rate_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_table_name = 'messages' then
    perform public.rate_take('message', 120, interval '1 minute');
    perform public.rate_take('message', 1500, interval '1 hour');
  elsif tg_table_name = 'conversations' then
    perform public.rate_take('conversation', 10, interval '1 hour');
    perform public.rate_take('conversation', 40, interval '1 day');
  elsif tg_table_name = 'objects' and new.bucket_id = 'media' then
    perform public.rate_take('media', 20, interval '5 minutes');
    perform public.rate_take('media', 100, interval '1 hour');
  end if;
  return new;
end $function$
;
alter function rate_guard() owner to postgres;
CREATE OR REPLACE FUNCTION public.game_guess(p_game uuid, p_choice jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;
alter function game_guess(uuid,jsonb) owner to postgres;

-- ---------- triggers

CREATE TRIGGER members_insert_guard BEFORE INSERT ON public.conversation_members FOR EACH ROW EXECUTE FUNCTION guard_member_insert();
CREATE TRIGGER members_update_guard BEFORE UPDATE ON public.conversation_members FOR EACH ROW EXECUTE FUNCTION guard_member_update();
CREATE TRIGGER conversations_update_guard BEFORE UPDATE ON public.conversations FOR EACH ROW EXECUTE FUNCTION guard_conversation_update();
CREATE TRIGGER rate_guard_conversations BEFORE INSERT ON public.conversations FOR EACH ROW EXECUTE FUNCTION rate_guard();
CREATE TRIGGER games_status_guard BEFORE INSERT OR UPDATE ON public.games FOR EACH ROW EXECUTE FUNCTION games_status_guard();
CREATE TRIGGER messages_update_guard BEFORE UPDATE ON public.messages FOR EACH ROW EXECUTE FUNCTION guard_message_update();
CREATE TRIGGER rate_guard_messages BEFORE INSERT ON public.messages FOR EACH ROW EXECUTE FUNCTION rate_guard();

-- on the Supabase-managed auth schema, for reference only:
CREATE TRIGGER on_auth_user_created AFTER INSERT ON auth.users FOR EACH ROW EXECUTE FUNCTION handle_new_user();

-- ---------- row level security

alter table public.calls enable row level security;
alter table public.conversation_keys enable row level security;
alter table public.conversation_members enable row level security;
alter table public.conversations enable row level security;
alter table public.deleted_messages enable row level security;
alter table public.game_moves enable row level security;
alter table public.game_secrets enable row level security;
alter table public.games enable row level security;
alter table public.key_backups enable row level security;
alter table public.mail_senders enable row level security;
alter table public.message_receipts enable row level security;
alter table public.messages enable row level security;
alter table public.profiles enable row level security;
alter table public.rate_events enable row level security;
alter table public.reactions enable row level security;
alter table public.scores enable row level security;
alter table public.typing enable row level security;

-- ---------- policies

create policy calls_insert on public.calls as PERMISSIVE for INSERT to authenticated with check (((started_by = auth.uid()) AND is_member(conversation_id)));
create policy calls_read on public.calls as PERMISSIVE for SELECT to authenticated using (is_member(conversation_id));
create policy ckeys_delete on public.conversation_keys as PERMISSIVE for DELETE to authenticated using ((user_id = auth.uid()));
create policy ckeys_insert on public.conversation_keys as PERMISSIVE for INSERT to authenticated with check (((created_by = auth.uid()) AND is_member(conversation_id) AND (EXISTS ( SELECT 1
   FROM conversation_members m
  WHERE ((m.conversation_id = conversation_keys.conversation_id) AND (m.user_id = conversation_keys.user_id))))));
create policy ckeys_read on public.conversation_keys as PERMISSIVE for SELECT to authenticated using ((user_id = auth.uid()));
create policy members_delete on public.conversation_members as PERMISSIVE for DELETE to authenticated using (((user_id = auth.uid()) OR is_creator(conversation_id) OR (is_admin(conversation_id) AND (role = 'member'::text) AND (NOT (EXISTS ( SELECT 1
   FROM conversations c
  WHERE ((c.id = conversation_members.conversation_id) AND (c.created_by = conversation_members.user_id))))))));
create policy members_insert on public.conversation_members as PERMISSIVE for INSERT to authenticated with check (((EXISTS ( SELECT 1
   FROM conversations c
  WHERE ((c.id = conversation_members.conversation_id) AND (c.created_by = auth.uid())))) OR is_admin(conversation_id)));
create policy members_read on public.conversation_members as PERMISSIVE for SELECT to authenticated using (is_member(conversation_id));
create policy members_update on public.conversation_members as PERMISSIVE for UPDATE to authenticated using (((user_id = auth.uid()) OR is_admin(conversation_id) OR is_creator(conversation_id))) with check (((user_id = auth.uid()) OR is_admin(conversation_id) OR is_creator(conversation_id)));
create policy conversations_insert on public.conversations as PERMISSIVE for INSERT to authenticated with check ((created_by = auth.uid()));
create policy conversations_read on public.conversations as PERMISSIVE for SELECT to authenticated using ((is_member(id) OR (created_by = auth.uid())));
create policy conversations_update on public.conversations as PERMISSIVE for UPDATE to authenticated using ((is_admin(id) OR (created_by = auth.uid())));
create policy deleted_own on public.deleted_messages as PERMISSIVE for ALL to authenticated using ((user_id = auth.uid())) with check ((user_id = auth.uid()));
create policy moves_read on public.game_moves as PERMISSIVE for SELECT to authenticated using ((EXISTS ( SELECT 1
   FROM games g
  WHERE ((g.id = game_moves.game_id) AND is_member(g.conversation_id)))));
create policy games_read on public.games as PERMISSIVE for SELECT to authenticated using (is_member(conversation_id));
create policy key_backups_owner on public.key_backups as PERMISSIVE for ALL to authenticated using ((user_id = auth.uid())) with check ((user_id = auth.uid()));
create policy receipts_read on public.message_receipts as PERMISSIVE for SELECT to authenticated using ((EXISTS ( SELECT 1
   FROM messages m
  WHERE ((m.id = message_receipts.message_id) AND is_member(m.conversation_id)))));
create policy receipts_update on public.message_receipts as PERMISSIVE for UPDATE to authenticated using ((user_id = auth.uid()));
create policy receipts_write on public.message_receipts as PERMISSIVE for INSERT to authenticated with check (((user_id = auth.uid()) AND (EXISTS ( SELECT 1
   FROM messages m
  WHERE ((m.id = message_receipts.message_id) AND is_member(m.conversation_id))))));
create policy messages_insert on public.messages as PERMISSIVE for INSERT to authenticated with check (((sender_id = auth.uid()) AND is_member(conversation_id) AND (EXISTS ( SELECT 1
   FROM conversations c
  WHERE ((c.id = messages.conversation_id) AND (c.closed_at IS NULL))))));
create policy messages_read on public.messages as PERMISSIVE for SELECT to authenticated using (is_member(conversation_id));
create policy messages_update on public.messages as PERMISSIVE for UPDATE to authenticated using (((sender_id = auth.uid()) OR is_admin(conversation_id) OR is_creator(conversation_id))) with check (((sender_id = auth.uid()) OR is_admin(conversation_id) OR is_creator(conversation_id)));
create policy profiles_insert on public.profiles as PERMISSIVE for INSERT to authenticated with check ((id = auth.uid()));
create policy profiles_read on public.profiles as PERMISSIVE for SELECT to authenticated using (((id = auth.uid()) OR shares_chat(id)));
create policy profiles_write on public.profiles as PERMISSIVE for UPDATE to authenticated using ((id = auth.uid())) with check ((id = auth.uid()));
create policy reactions_delete on public.reactions as PERMISSIVE for DELETE to authenticated using ((user_id = auth.uid()));
create policy reactions_read on public.reactions as PERMISSIVE for SELECT to authenticated using ((EXISTS ( SELECT 1
   FROM messages m
  WHERE ((m.id = reactions.message_id) AND is_member(m.conversation_id)))));
create policy reactions_write on public.reactions as PERMISSIVE for INSERT to authenticated with check (((user_id = auth.uid()) AND (EXISTS ( SELECT 1
   FROM messages m
  WHERE ((m.id = reactions.message_id) AND is_member(m.conversation_id))))));
create policy scores_read on public.scores as PERMISSIVE for SELECT to authenticated using (true);
create policy typing_read on public.typing as PERMISSIVE for SELECT to authenticated using (is_member(conversation_id));
create policy typing_update on public.typing as PERMISSIVE for UPDATE to authenticated using ((user_id = auth.uid()));
create policy typing_write on public.typing as PERMISSIVE for INSERT to authenticated with check (((user_id = auth.uid()) AND is_member(conversation_id)));

-- ---------- baseline revokes (strip every client privilege, table grants and column grants together)

revoke all on table public.calls from anon, authenticated, agent_readonly;
revoke all on table public.conversation_keys from anon, authenticated, agent_readonly;
revoke all on table public.conversation_members from anon, authenticated, agent_readonly;
revoke all on table public.conversations from anon, authenticated, agent_readonly;
revoke all on table public.deleted_messages from anon, authenticated, agent_readonly;
revoke all on table public.game_moves from anon, authenticated, agent_readonly;
revoke all on table public.game_secrets from anon, authenticated, agent_readonly;
revoke all on table public.games from anon, authenticated, agent_readonly;
revoke all on table public.key_backups from anon, authenticated, agent_readonly;
revoke all on table public.mail_senders from anon, authenticated, agent_readonly;
revoke all on table public.message_receipts from anon, authenticated, agent_readonly;
revoke all on table public.messages from anon, authenticated, agent_readonly;
revoke all on table public.profiles from anon, authenticated, agent_readonly;
revoke all on table public.rate_events from anon, authenticated, agent_readonly;
revoke all on table public.reactions from anon, authenticated, agent_readonly;
revoke all on table public.scores from anon, authenticated, agent_readonly;
revoke all on table public.typing from anon, authenticated, agent_readonly;

-- ---------- schema, table and function grants

grant USAGE on schema public to agent_readonly;
grant SELECT on table public.calls to agent_readonly;
grant SELECT on table public.conversation_keys to agent_readonly;
grant SELECT on table public.conversation_members to agent_readonly;
grant SELECT on table public.conversations to agent_readonly;
grant SELECT on table public.deleted_messages to agent_readonly;
grant SELECT on table public.game_moves to agent_readonly;
grant SELECT on table public.game_secrets to agent_readonly;
grant SELECT on table public.games to agent_readonly;
grant SELECT on table public.key_backups to agent_readonly;
grant SELECT on table public.mail_senders to agent_readonly;
grant SELECT on table public.message_receipts to agent_readonly;
grant SELECT on table public.messages to agent_readonly;
grant SELECT on table public.rate_events to agent_readonly;
grant SELECT on table public.reactions to agent_readonly;
grant SELECT on table public.scores to agent_readonly;
grant SELECT on table public.typing to agent_readonly;
grant USAGE on schema public to anon;
grant EXECUTE on function chat_key_status(uuid) to authenticated;
grant EXECUTE on function find_by_username(text) to authenticated;
grant EXECUTE on function game_guess(uuid,jsonb) to authenticated;
grant EXECUTE on function game_move(uuid,jsonb) to authenticated;
grant EXECUTE on function game_start(uuid,text,uuid[]) to authenticated;
grant EXECUTE on function is_admin(uuid) to authenticated;
grant EXECUTE on function is_creator(uuid) to authenticated;
grant EXECUTE on function is_member(uuid) to authenticated;
grant EXECUTE on function shares_chat(uuid) to authenticated;
grant USAGE on schema public to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.calls to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.conversation_keys to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.conversation_members to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.conversations to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.deleted_messages to authenticated;
grant SELECT on table public.game_moves to authenticated;
grant SELECT on table public.game_secrets to authenticated;
grant SELECT on table public.games to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.key_backups to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.message_receipts to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.messages to authenticated;
grant DELETE on table public.profiles to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.reactions to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.scores to authenticated;
grant DELETE, INSERT, SELECT, UPDATE on table public.typing to authenticated;
grant CREATE, USAGE on schema public to pg_database_owner;
grant EXECUTE on function chat_key_status(uuid) to postgres;
grant EXECUTE on function find_by_username(text) to postgres;
grant EXECUTE on function game_guess(uuid,jsonb) to postgres;
grant EXECUTE on function game_move(uuid,jsonb) to postgres;
grant EXECUTE on function game_start(uuid,text,uuid[]) to postgres;
grant EXECUTE on function handle_new_user() to postgres;
grant EXECUTE on function is_admin(uuid) to postgres;
grant EXECUTE on function is_creator(uuid) to postgres;
grant EXECUTE on function is_member(uuid) to postgres;
grant EXECUTE on function mail_fail(text) to postgres;
grant EXECUTE on function mail_ok(text,date) to postgres;
grant EXECUTE on function mail_pick(date,integer) to postgres;
grant EXECUTE on function shares_chat(uuid) to postgres;
grant USAGE on schema public to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.calls to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.conversation_keys to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.conversation_members to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.conversations to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.deleted_messages to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.game_moves to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.game_secrets to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.games to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.key_backups to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.mail_senders to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.message_receipts to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.messages to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.profiles to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.rate_events to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.reactions to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.scores to postgres;
grant DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE on table public.typing to postgres;
grant EXECUTE on function mail_fail(text) to service_role;
grant EXECUTE on function mail_ok(text,date) to service_role;
grant EXECUTE on function mail_pick(date,integer) to service_role;
grant USAGE on schema public to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.calls to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.conversation_keys to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.conversation_members to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.conversations to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.deleted_messages to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.game_moves to service_role;
grant MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE on table public.game_secrets to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.games to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.key_backups to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.mail_senders to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.message_receipts to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.messages to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.profiles to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.rate_events to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.reactions to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.scores to service_role;
grant MAINTAIN, REFERENCES, TRIGGER, TRUNCATE on table public.typing to service_role;

-- ---------- column grants

grant SELECT (avatar_url, created_at, display_name, id, last_seen_at, public_key, status_text, username) on table public.profiles to agent_readonly;
grant INSERT (display_name, id, public_key, username) on table public.profiles to authenticated;
grant SELECT (avatar_url, created_at, display_name, id, last_seen_at, public_key, status_text, username) on table public.profiles to authenticated;
grant UPDATE (avatar_url, display_name, last_seen_at, public_key, status_text, username) on table public.profiles to authenticated;

-- ---------- default privileges as they now stand

alter default privileges for role postgres in schema public grant DELETE on tables to postgres;
alter default privileges for role postgres in schema public grant EXECUTE on functions to postgres;
alter default privileges for role postgres in schema public grant INSERT on tables to postgres;
alter default privileges for role postgres in schema public grant MAINTAIN on tables to postgres;
alter default privileges for role postgres in schema public grant MAINTAIN on tables to service_role;
alter default privileges for role postgres in schema public grant REFERENCES on tables to service_role;
alter default privileges for role postgres in schema public grant REFERENCES on tables to postgres;
alter default privileges for role postgres in schema public grant SELECT on tables to agent_readonly;
alter default privileges for role postgres in schema public grant SELECT on sequences to postgres;
alter default privileges for role postgres in schema public grant SELECT on tables to postgres;
alter default privileges for role postgres in schema public grant TRIGGER on tables to service_role;
alter default privileges for role postgres in schema public grant TRIGGER on tables to postgres;
alter default privileges for role postgres in schema public grant TRUNCATE on tables to postgres;
alter default privileges for role postgres in schema public grant TRUNCATE on tables to service_role;
alter default privileges for role postgres in schema public grant UPDATE on sequences to postgres;
alter default privileges for role postgres in schema public grant UPDATE on tables to postgres;
alter default privileges for role postgres in schema public grant USAGE on sequences to postgres;
alter default privileges for role supabase_admin in schema public grant DELETE on tables to postgres;
alter default privileges for role supabase_admin in schema public grant DELETE on tables to service_role;
alter default privileges for role supabase_admin in schema public grant DELETE on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant DELETE on tables to anon;
alter default privileges for role supabase_admin in schema public grant EXECUTE on functions to authenticated;
alter default privileges for role supabase_admin in schema public grant EXECUTE on functions to postgres;
alter default privileges for role supabase_admin in schema public grant EXECUTE on functions to service_role;
alter default privileges for role supabase_admin in schema public grant EXECUTE on functions to anon;
alter default privileges for role supabase_admin in schema public grant INSERT on tables to service_role;
alter default privileges for role supabase_admin in schema public grant INSERT on tables to postgres;
alter default privileges for role supabase_admin in schema public grant INSERT on tables to anon;
alter default privileges for role supabase_admin in schema public grant INSERT on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant MAINTAIN on tables to postgres;
alter default privileges for role supabase_admin in schema public grant MAINTAIN on tables to service_role;
alter default privileges for role supabase_admin in schema public grant MAINTAIN on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant MAINTAIN on tables to anon;
alter default privileges for role supabase_admin in schema public grant REFERENCES on tables to anon;
alter default privileges for role supabase_admin in schema public grant REFERENCES on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant REFERENCES on tables to service_role;
alter default privileges for role supabase_admin in schema public grant REFERENCES on tables to postgres;
alter default privileges for role supabase_admin in schema public grant SELECT on sequences to authenticated;
alter default privileges for role supabase_admin in schema public grant SELECT on sequences to anon;
alter default privileges for role supabase_admin in schema public grant SELECT on tables to service_role;
alter default privileges for role supabase_admin in schema public grant SELECT on tables to anon;
alter default privileges for role supabase_admin in schema public grant SELECT on sequences to postgres;
alter default privileges for role supabase_admin in schema public grant SELECT on tables to postgres;
alter default privileges for role supabase_admin in schema public grant SELECT on sequences to service_role;
alter default privileges for role supabase_admin in schema public grant SELECT on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant TRIGGER on tables to anon;
alter default privileges for role supabase_admin in schema public grant TRIGGER on tables to service_role;
alter default privileges for role supabase_admin in schema public grant TRIGGER on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant TRIGGER on tables to postgres;
alter default privileges for role supabase_admin in schema public grant TRUNCATE on tables to service_role;
alter default privileges for role supabase_admin in schema public grant TRUNCATE on tables to postgres;
alter default privileges for role supabase_admin in schema public grant TRUNCATE on tables to anon;
alter default privileges for role supabase_admin in schema public grant TRUNCATE on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant UPDATE on tables to service_role;
alter default privileges for role supabase_admin in schema public grant UPDATE on tables to authenticated;
alter default privileges for role supabase_admin in schema public grant UPDATE on tables to anon;
alter default privileges for role supabase_admin in schema public grant UPDATE on tables to postgres;
alter default privileges for role supabase_admin in schema public grant UPDATE on sequences to service_role;
alter default privileges for role supabase_admin in schema public grant UPDATE on sequences to authenticated;
alter default privileges for role supabase_admin in schema public grant UPDATE on sequences to anon;
alter default privileges for role supabase_admin in schema public grant UPDATE on sequences to postgres;
alter default privileges for role supabase_admin in schema public grant USAGE on sequences to service_role;
alter default privileges for role supabase_admin in schema public grant USAGE on sequences to anon;
alter default privileges for role supabase_admin in schema public grant USAGE on sequences to authenticated;
alter default privileges for role supabase_admin in schema public grant USAGE on sequences to postgres;

-- ---------- ownership

alter table public.calls owner to postgres;
alter table public.conversation_keys owner to postgres;
alter table public.conversation_members owner to postgres;
alter table public.conversations owner to postgres;
alter table public.deleted_messages owner to postgres;
alter table public.game_moves owner to postgres;
alter sequence public.game_moves_id_seq owner to postgres;
alter table public.game_secrets owner to postgres;
alter table public.games owner to postgres;
alter table public.key_backups owner to postgres;
alter table public.mail_senders owner to postgres;
alter table public.message_receipts owner to postgres;
alter table public.messages owner to postgres;
alter sequence public.messages_id_seq owner to postgres;
alter table public.profiles owner to postgres;
alter table public.rate_events owner to postgres;
alter sequence public.rate_events_id_seq owner to postgres;
alter table public.reactions owner to postgres;
alter table public.scores owner to postgres;
alter table public.typing owner to postgres;
