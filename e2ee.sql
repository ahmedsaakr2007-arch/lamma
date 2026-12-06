-- End-to-end encryption for chats. Safe to run more than once.
-- The server stores public keys, passphrase-wrapped private keys and per-member
-- sealed chat keys. It never holds anything that opens a message.

alter table public.profiles add column if not exists public_key text;
alter table public.profiles drop constraint if exists profiles_public_key_len;
alter table public.profiles add constraint profiles_public_key_len
  check (public_key is null or char_length(public_key) between 40 and 64);

-- Profiles use column grants (see email_auth.sql): open this column too.
grant select (public_key) on public.profiles to authenticated;
grant update (public_key) on public.profiles to authenticated;

-- Only the owner can read or write their backup.
create table if not exists public.key_backups (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  wrapped jsonb not null,
  updated_at timestamptz not null default now(),
  constraint key_backups_len check (pg_column_size(wrapped) <= 2048)
);
alter table public.key_backups enable row level security;
drop policy if exists key_backups_owner on public.key_backups;
create policy key_backups_owner on public.key_backups for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- One row per (chat, key version, member): the chat key sealed to that member.
create table if not exists public.conversation_keys (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  version integer not null check (version >= 1 and version < 100000),
  user_id uuid not null references public.profiles(id) on delete cascade,
  sealed text not null check (char_length(sealed) between 60 and 400),
  created_by uuid not null default auth.uid() references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (conversation_id, version, user_id)
);
create index if not exists conversation_keys_user_idx on public.conversation_keys (user_id, conversation_id);
alter table public.conversation_keys enable row level security;

-- A member reads only the keys sealed to them.
drop policy if exists ckeys_read on public.conversation_keys;
create policy ckeys_read on public.conversation_keys for select to authenticated
  using (user_id = auth.uid());

-- A member can seal keys for other current members of the same chat.
-- Rows cannot be changed or replaced once written.
drop policy if exists ckeys_insert on public.conversation_keys;
create policy ckeys_insert on public.conversation_keys for insert to authenticated
  with check (
    created_by = auth.uid()
    and public.is_member(conversation_id)
    and exists (select 1 from public.conversation_members m
                where m.conversation_id = conversation_keys.conversation_id and m.user_id = conversation_keys.user_id)
  );

-- Encrypted text is longer than the plain text it hides.
alter table public.messages drop constraint if exists messages_body_len;
alter table public.messages add constraint messages_body_len
  check (body is null or length(body) <= 20000);

-- A member can delete the rows sealed to them (used when they reset their keys).
drop policy if exists ckeys_delete on public.conversation_keys;
create policy ckeys_delete on public.conversation_keys for delete to authenticated
  using (user_id = auth.uid());

-- Where the chat's keys stand, as seen by a member:
--   current_version  highest key version that exists (0 = none yet)
--   current_at       when that version was made
--   missing          current members who hold no row for it
--   stale            a row of the current version is sealed to someone who is no
--                    longer a member, so the key must be replaced
drop function if exists public.chat_key_status(uuid);
create or replace function public.chat_key_status(conv uuid)
returns table (current_version integer, current_at timestamptz, missing uuid[], stale boolean)
language sql stable security definer set search_path = public as $$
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
$$;
grant execute on function public.chat_key_status(uuid) to authenticated;
