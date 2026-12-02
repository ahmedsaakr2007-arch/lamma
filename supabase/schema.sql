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
drop policy if exists games_read on public.games;
create policy games_read on public.games for select to authenticated using (public.is_member(conversation_id));
drop policy if exists games_insert on public.games;
create policy games_insert on public.games for insert to authenticated with check (created_by = auth.uid() and public.is_member(conversation_id));
drop policy if exists games_update on public.games;
create policy games_update on public.games for update to authenticated using (public.is_member(conversation_id));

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
