-- WhatsApp-style group membership: system lines, past members, permissions,
-- invites, join requests and the RPCs that drive them.
-- TEST project only. Apply as one transaction.
--
-- Shape follows the peer's schema S1-S7 / J1-J5 / R1-R2:
--   S1 messages.system jsonb for server-written system lines
--   S2 only the server writes them, nobody edits or deletes them
--   S3 group_past_members keeps who left or was removed
--   S4 triggers on conversation_members / conversations write every line
--   S5 per-group permission columns and a member limit
--   S6 group_invites (link / qr share one token)
--   S7 group_join_requests (pending list + Review)

begin;

-- ---------------------------------------------------------------- S5 columns
alter table public.conversations
  add column if not exists description    text,
  add column if not exists add_members    text not null default 'all',
  add column if not exists edit_settings  text not null default 'all',
  add column if not exists send_messages  text not null default 'all',
  add column if not exists invite_link    text not null default 'all',
  add column if not exists approve_members boolean not null default false,
  add column if not exists member_limit   int  not null default 1024;

alter table public.conversations drop constraint if exists conversations_add_members_chk;
alter table public.conversations add constraint conversations_add_members_chk   check (add_members   in ('all','admins'));
alter table public.conversations drop constraint if exists conversations_edit_settings_chk;
alter table public.conversations add constraint conversations_edit_settings_chk check (edit_settings in ('all','admins'));
alter table public.conversations drop constraint if exists conversations_send_messages_chk;
alter table public.conversations add constraint conversations_send_messages_chk check (send_messages in ('all','admins'));
alter table public.conversations drop constraint if exists conversations_invite_link_chk;
alter table public.conversations add constraint conversations_invite_link_chk   check (invite_link   in ('all','admins'));
alter table public.conversations drop constraint if exists conversations_member_limit_chk;
alter table public.conversations add constraint conversations_member_limit_chk  check (member_limit between 2 and 1024);

-- ---------------------------------------------------------------- S1 messages
alter table public.messages alter column sender_id drop not null;
alter table public.messages add column if not exists system jsonb;

alter table public.messages drop constraint if exists messages_kind_shape;
alter table public.messages add constraint messages_kind_shape check (
  case when kind = 'system'
       then sender_id is null and system is not null and coalesce(body, '') = ''
       else sender_id is not null and system is null
  end
);

-- ---------------------------------------------------------------- S3 past members
create table if not exists public.group_past_members (
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id         uuid not null references public.profiles(id) on delete cascade,
  left_at         timestamptz not null default now(),
  left_kind       text not null check (left_kind in ('left','removed')),
  actor_id        uuid references public.profiles(id) on delete set null,
  primary key (conversation_id, user_id, left_at)
);
create index if not exists group_past_members_conv_idx on public.group_past_members (conversation_id, left_at desc);

alter table public.group_past_members enable row level security;
drop policy if exists past_members_read on public.group_past_members;
create policy past_members_read on public.group_past_members
  for select using (public.is_member(conversation_id));

-- ---------------------------------------------------------------- S6 invites
create table if not exists public.group_invites (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  token           text not null unique,
  kind            text not null default 'link' check (kind in ('link','qr')),
  created_by      uuid not null references public.profiles(id) on delete cascade,
  created_at      timestamptz not null default now(),
  expires_at      timestamptz,
  revoked_at      timestamptz,
  max_uses        int check (max_uses is null or max_uses > 0),
  uses            int not null default 0
);
create index if not exists group_invites_conv_idx on public.group_invites (conversation_id, created_at desc);

alter table public.group_invites enable row level security;
drop policy if exists invites_read on public.group_invites;
create policy invites_read on public.group_invites
  for select using (public.is_admin(conversation_id) or public.is_creator(conversation_id));

-- ---------------------------------------------------------------- S7 join requests
create table if not exists public.group_join_requests (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  user_id         uuid not null references public.profiles(id) on delete cascade,
  invite_id       uuid references public.group_invites(id) on delete set null,
  source          text not null default 'link' check (source in ('link','qr')),
  status          text not null default 'pending' check (status in ('pending','approved','rejected','canceled','expired')),
  message         text check (message is null or length(message) <= 200),
  requested_at    timestamptz not null default now(),
  decided_at      timestamptz,
  decided_by      uuid references public.profiles(id) on delete set null
);
create unique index if not exists group_join_requests_one_pending
  on public.group_join_requests (conversation_id, user_id) where status = 'pending';
create index if not exists group_join_requests_conv_idx
  on public.group_join_requests (conversation_id, status, requested_at desc);

alter table public.group_join_requests enable row level security;
drop policy if exists join_requests_read on public.group_join_requests;
create policy join_requests_read on public.group_join_requests
  for select using (user_id = auth.uid() or public.is_admin(conversation_id) or public.is_creator(conversation_id));

do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime'
                       and schemaname = 'public' and tablename = 'group_join_requests') then
    alter publication supabase_realtime add table public.group_join_requests;
  end if;
end $$;

-- ---------------------------------------------------------------- S4 helper
-- Writes one system line. The config flag is what the message guard looks for.
create or replace function public.sys_line(conv uuid, payload jsonb)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if not exists (select 1 from public.conversations c where c.id = conv) then
    return;
  end if;
  perform set_config('lamma.internal', 'on', true);
  insert into public.messages (conversation_id, sender_id, client_id, kind, body, system, created_at)
  values (conv, null, gen_random_uuid(), 'system', '', payload, now());
  perform set_config('lamma.internal', 'off', true);
end $function$;

-- ---------------------------------------------------------------- S2 message guards
create or replace function public.guard_message_insert()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_send text;
  v_conv uuid := new.conversation_id;
begin
  if new.kind = 'system' and coalesce(current_setting('lamma.internal', true), '') <> 'on' then
    raise exception 'system lines are written by the server only';
  end if;
  if new.kind <> 'system' and auth.uid() is not null then
    select c.send_messages into v_send from public.conversations c where c.id = v_conv;
    if v_send = 'admins'
       and not (public.is_admin(v_conv) or public.is_creator(v_conv)) then
      raise exception 'only admins can send messages in this group';
    end if;
  end if;
  return new;
end $function$;

drop trigger if exists guard_message_insert on public.messages;
create trigger guard_message_insert before insert on public.messages
  for each row execute function public.guard_message_insert();

create or replace function public.guard_message_update()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if old.kind = 'system' or old.system is not null then
    raise exception 'a system line cannot be edited or deleted';
  end if;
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
end $function$;

-- ---------------------------------------------------------------- R1 guards
create or replace function public.guard_member_insert()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_creator uuid;
  v_add     text;
  v_limit   int;
  v_count   int;
begin
  select c.created_by, c.add_members, c.member_limit
    into v_creator, v_add, v_limit
    from public.conversations c where c.id = new.conversation_id;

  if new.role = 'admin' and auth.uid() is not null and v_creator is distinct from auth.uid() then
    raise exception 'only the chat creator can add an admin';
  end if;

  if coalesce(current_setting('lamma.internal', true), '') <> 'on' and auth.uid() is not null then
    if v_add = 'admins'
       and not (public.is_admin(new.conversation_id) or public.is_creator(new.conversation_id)) then
      raise exception 'only admins can add members to this group';
    end if;
    if not (public.is_member(new.conversation_id) or public.is_creator(new.conversation_id)) then
      raise exception 'not a member of this group';
    end if;
  end if;

  select count(*) into v_count from public.conversation_members m
   where m.conversation_id = new.conversation_id;
  if v_count >= v_limit then
    raise exception 'group_full';
  end if;

  return new;
end $function$;

create or replace function public.guard_member_update()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_creator uuid;
  v_actor   uuid := auth.uid();
begin
  if new.conversation_id is distinct from old.conversation_id
     or new.user_id is distinct from old.user_id then
    raise exception 'membership identity cannot change';
  end if;

  select c.created_by into v_creator from public.conversations c where c.id = old.conversation_id;

  if new.role is distinct from old.role then
    if coalesce(current_setting('lamma.internal', true), '') = 'on' then
      return new;
    end if;
    if old.user_id = v_creator then
      raise exception 'the creator keeps their role';
    end if;
    if old.user_id = v_actor then
      raise exception 'you cannot change your own role';
    end if;
    if v_actor = v_creator then
      return new;                                     -- creator may promote and dismiss
    end if;
    if public.is_admin(old.conversation_id) then
      if old.role = 'member' and new.role = 'admin' then
        return new;                                   -- an admin may promote a member
      end if;
      if old.role = 'admin' and new.role = 'member' then
        return new;                                   -- an admin may dismiss another admin
      end if;
    end if;
    raise exception 'only an admin can change roles';
  end if;
  return new;
end $function$;

create or replace function public.guard_conversation_update()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if new.id is distinct from old.id or new.kind is distinct from old.kind then
    raise exception 'a chat id and kind cannot change';
  end if;
  if coalesce(current_setting('lamma.internal', true), '') = 'on' then
    return new;
  end if;
  if new.created_by is distinct from old.created_by
     and (new.created_by is not null or auth.uid() is not null) then
    raise exception 'the chat creator cannot change';
  end if;
  if old.edit_settings = 'admins' and auth.uid() is not null
     and not (public.is_admin(old.id) or public.is_creator(old.id)) then
    raise exception 'only admins can change this group settings';
  end if;
  return new;
end $function$;

-- ---------------------------------------------------------------- S4 triggers
create or replace function public.on_member_change()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_conv    uuid;
  v_actor   uuid := auth.uid();
  v_creator uuid;
  v_source  text := nullif(current_setting('lamma.join_source', true), '');
  v_new_admin uuid;
begin
  v_conv := coalesce(new.conversation_id, old.conversation_id);
  select c.created_by into v_creator from public.conversations c where c.id = v_conv;
  if v_creator is null then
    return null;                        -- the chat itself is going away
  end if;

  if tg_op = 'INSERT' then
    if new.user_id <> v_creator then
      perform public.sys_line(v_conv, jsonb_build_object(
        'event', 'member_added',
        'actor', v_actor,
        'targets', jsonb_build_array(new.user_id),
        'source', v_source));
    end if;
    return null;
  end if;

  if tg_op = 'UPDATE' then
    if new.role is distinct from old.role then
      perform public.sys_line(v_conv, jsonb_build_object(
        'event', case when new.role = 'admin' then 'admin_promoted' else 'admin_dismissed' end,
        'actor', v_actor,
        'targets', jsonb_build_array(new.user_id)));
    end if;
    return null;
  end if;

  -- DELETE: a leave or a removal
  insert into public.group_past_members (conversation_id, user_id, left_at, left_kind, actor_id)
  values (v_conv, old.user_id, clock_timestamp(),
          case when v_actor = old.user_id then 'left' else 'removed' end, v_actor)
  on conflict (conversation_id, user_id, left_at) do nothing;

  perform public.sys_line(v_conv, jsonb_build_object(
    'event', case when v_actor = old.user_id then 'member_left' else 'member_removed' end,
    'actor', v_actor,
    'targets', jsonb_build_array(old.user_id)));

  -- the creator left: hand the group over in the same transaction
  if old.user_id = v_creator then
    select m.user_id into v_new_admin
      from public.conversation_members m
     where m.conversation_id = v_conv
     order by (m.role = 'admin') desc, m.joined_at asc
     limit 1;
    if v_new_admin is not null then
      perform set_config('lamma.internal', 'on', true);
      update public.conversations set created_by = v_new_admin where id = v_conv;
      update public.conversation_members set role = 'admin'
        where conversation_id = v_conv and user_id = v_new_admin;
      perform set_config('lamma.internal', 'off', true);
    end if;
  end if;
  return null;
end $function$;

drop trigger if exists on_member_change on public.conversation_members;
create trigger on_member_change after insert or update or delete on public.conversation_members
  for each row execute function public.on_member_change();

create or replace function public.on_conversation_change()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_actor uuid := auth.uid();
begin
  if tg_op = 'INSERT' then
    perform public.sys_line(new.id, jsonb_build_object(
      'event', 'group_created', 'actor', v_actor));
    return null;
  end if;
  if new.title is distinct from old.title then
    perform public.sys_line(new.id, jsonb_build_object(
      'event', 'group_renamed', 'actor', v_actor, 'from', old.title, 'to', new.title));
  end if;
  if new.avatar_url is distinct from old.avatar_url then
    perform public.sys_line(new.id, jsonb_build_object(
      'event', 'group_icon_changed', 'actor', v_actor, 'from', old.avatar_url, 'to', new.avatar_url));
  end if;
  return null;
end $function$;

drop trigger if exists on_conversation_change on public.conversations;
create trigger on_conversation_change after insert or update on public.conversations
  for each row execute function public.on_conversation_change();

-- ---------------------------------------------------------------- policies
-- members may add people when the group allows it; the guard does the checking
drop policy if exists members_insert on public.conversation_members;
create policy members_insert on public.conversation_members
  for insert with check (public.is_member(conversation_id) or public.is_creator(conversation_id));

-- ---------------------------------------------------------------- messages_insert policy
-- S2 is enforced here, in the policy itself, not only in the trigger: a normal
-- member's insert with kind='system' can never pass, and send_messages='admins'
-- is a policy rule too.
drop policy if exists messages_insert on public.messages;
create policy messages_insert on public.messages
  for insert with check (
    sender_id = auth.uid()
    and kind <> 'system'
    and public.is_member(conversation_id)
    and exists (select 1 from public.conversations c
                 where c.id = messages.conversation_id and c.closed_at is null)
    and ((select c.send_messages from public.conversations c where c.id = messages.conversation_id) = 'all'
         or public.is_admin(conversation_id) or public.is_creator(conversation_id))
  );

-- ---------------------------------------------------------------- J1 invites
create or replace function public.group_invite_create(
  conv uuid,
  expires_in interval default interval '7 days',
  max_uses int default null,
  kind_in text default 'link')
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_token text;
  v_link  text;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;
  select c.invite_link into v_link from public.conversations c where c.id = conv;
  if v_link is null then raise exception 'group_not_found'; end if;
  if not (public.is_admin(conv) or public.is_creator(conv)) then
    if v_link = 'admins' or not public.is_member(conv) then
      raise exception 'not_allowed';
    end if;
  end if;
  v_token := replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', '');
  insert into public.group_invites (conversation_id, token, kind, created_by, expires_at, max_uses)
  values (conv, v_token, case when kind_in = 'qr' then 'qr' else 'link' end, auth.uid(),
          case when expires_in is null then null else now() + expires_in end, max_uses);
  return v_token;
end $function$;

-- ---------------------------------------------------------------- J2 join
create or replace function public.group_join_request(token_in text)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_inv    public.group_invites%rowtype;
  v_conv   uuid;
  v_count  int;
  v_limit  int;
  v_closed timestamptz;
  v_approve boolean;
  v_uses   int;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;

  select * into v_inv from public.group_invites where token = token_in;
  if not found then raise exception 'invite_not_found'; end if;
  if v_inv.revoked_at is not null then raise exception 'invite_revoked'; end if;
  if v_inv.expires_at is not null and v_inv.expires_at <= now() then raise exception 'invite_expired'; end if;
  if v_inv.max_uses is not null and v_inv.uses >= v_inv.max_uses then raise exception 'invite_exhausted'; end if;

  v_conv := v_inv.conversation_id;
  select c.closed_at, c.member_limit, c.approve_members
    into v_closed, v_limit, v_approve
    from public.conversations c where c.id = v_conv;
  if v_closed is not null then raise exception 'group_closed'; end if;

  if exists (select 1 from public.conversation_members m
              where m.conversation_id = v_conv and m.user_id = auth.uid()) then
    raise exception 'already_member';
  end if;

  if exists (select 1 from public.group_join_requests r
              where r.conversation_id = v_conv and r.user_id = auth.uid() and r.status = 'pending') then
    raise exception 'request_pending';
  end if;

  select count(*) into v_count from public.conversation_members m where m.conversation_id = v_conv;
  if v_count >= v_limit then raise exception 'group_full'; end if;

  if v_approve then
    insert into public.group_join_requests (conversation_id, user_id, invite_id, source, status)
    values (v_conv, auth.uid(), v_inv.id, v_inv.kind, 'pending');
    return 'pending';
  end if;

  perform set_config('lamma.join_source', v_inv.kind, true);
  perform set_config('lamma.internal', 'on', true);
  insert into public.conversation_members (conversation_id, user_id, role)
  values (v_conv, auth.uid(), 'member');
  perform set_config('lamma.internal', 'off', true);
  perform set_config('lamma.join_source', '', true);

  update public.group_invites set uses = uses + 1 where id = v_inv.id returning uses into v_uses;
  return 'joined';
end $function$;

-- ---------------------------------------------------------------- J3 decide
create or replace function public.group_join_decide(request_id uuid, approve boolean)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_req   public.group_join_requests%rowtype;
  v_count int;
  v_limit int;
  v_inv   uuid;
begin
  if auth.uid() is null then raise exception 'not_signed_in'; end if;

  select * into v_req from public.group_join_requests where id = request_id;
  if not found then raise exception 'request_not_found'; end if;
  if not (public.is_admin(v_req.conversation_id) or public.is_creator(v_req.conversation_id)) then
    raise exception 'not_allowed';
  end if;
  if v_req.status <> 'pending' then raise exception 'not_pending'; end if;

  if not approve then
    update public.group_join_requests
       set status = 'rejected', decided_at = now(), decided_by = auth.uid()
     where id = request_id;
    return 'rejected';
  end if;

  select c.member_limit into v_limit from public.conversations c where c.id = v_req.conversation_id;
  select count(*) into v_count from public.conversation_members m
   where m.conversation_id = v_req.conversation_id;
  if v_count >= v_limit then raise exception 'group_full'; end if;

  if exists (select 1 from public.conversation_members m
              where m.conversation_id = v_req.conversation_id and m.user_id = v_req.user_id) then
    raise exception 'already_member';
  end if;

  perform set_config('lamma.join_source', v_req.source, true);
  perform set_config('lamma.internal', 'on', true);
  insert into public.conversation_members (conversation_id, user_id, role)
  values (v_req.conversation_id, v_req.user_id, 'member');
  perform set_config('lamma.internal', 'off', true);
  perform set_config('lamma.join_source', '', true);

  update public.group_join_requests
     set status = 'approved', decided_at = now(), decided_by = auth.uid()
   where id = request_id;

  select invite_id into v_inv from public.group_join_requests where id = request_id;
  if v_inv is not null then
    update public.group_invites set uses = uses + 1 where id = v_inv;
  end if;
  return 'approved';
end $function$;

-- ---------------------------------------------------------------- J4 cancel
create or replace function public.group_join_cancel(request_id uuid)
returns text
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_req public.group_join_requests%rowtype;
begin
  select * into v_req from public.group_join_requests where id = request_id;
  if not found then raise exception 'request_not_found'; end if;
  if v_req.user_id <> auth.uid() then raise exception 'not_allowed'; end if;
  if v_req.status <> 'pending' then raise exception 'not_pending'; end if;
  update public.group_join_requests set status = 'canceled', decided_at = now()
   where id = request_id;
  return 'canceled';
end $function$;

-- ---------------------------------------------------------------- J5 list
create or replace function public.group_pending_requests(conv uuid)
returns table (id uuid, user_id uuid, display_name text, username text, avatar_url text,
               message text, source text, requested_at timestamptz)
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if not (public.is_admin(conv) or public.is_creator(conv)) then
    raise exception 'not_allowed';
  end if;
  return query
    select r.id, r.user_id, p.display_name, p.username, p.avatar_url,
           r.message, r.source, r.requested_at
      from public.group_join_requests r
      join public.profiles p on p.id = r.user_id
     where r.conversation_id = conv and r.status = 'pending'
     order by r.requested_at asc;
end $function$;

-- ---------------------------------------------------------------- grants
revoke all on function public.group_invite_create(uuid, interval, int, text) from public, anon;
revoke all on function public.group_join_request(text) from public, anon;
revoke all on function public.group_join_decide(uuid, boolean) from public, anon;
revoke all on function public.group_join_cancel(uuid) from public, anon;
revoke all on function public.group_pending_requests(uuid) from public, anon;
grant execute on function public.group_invite_create(uuid, interval, int, text) to authenticated;
grant execute on function public.group_join_request(text) to authenticated;
grant execute on function public.group_join_decide(uuid, boolean) to authenticated;
grant execute on function public.group_join_cancel(uuid) to authenticated;
grant execute on function public.group_pending_requests(uuid) to authenticated;

commit;
