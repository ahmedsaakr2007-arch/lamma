-- Lamma: email + password accounts with a username.
-- Additive and reversible: phone_e164 stays in the table (now optional), nothing is dropped.
-- Rollback: see the end of this file.

alter table public.profiles alter column phone_e164 drop not null;
alter table public.profiles add column if not exists username text;
alter table public.profiles drop constraint if exists profiles_username_fmt;
alter table public.profiles add constraint profiles_username_fmt
  check (username is null or username ~ '^[a-z0-9_]{3,20}$');
create unique index if not exists profiles_username_key on public.profiles (username);

-- every new auth user gets a profile row; the username is chosen later in the app
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''),
                                nullif(split_part(coalesce(new.email, ''), '@', 1), ''), 'user'), 60))
  on conflict (id) do nothing;
  return new;
end $$;
revoke all on function public.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- phone numbers are readable by the server only: clients get every other column
revoke select on public.profiles from authenticated, anon;
grant select (id, display_name, avatar_url, status_text, last_seen_at, created_at, username)
  on public.profiles to authenticated;

-- rollback (run by hand if needed):
--   drop trigger on_auth_user_created on auth.users;
--   drop function public.handle_new_user();
--   alter table public.profiles drop column username;
--   (phone_e164 not null can only be restored once every row has a phone)
--   grant select on public.profiles to authenticated;  -- (undo the column grant)

-- profiles are visible only to yourself and people you share a chat with;
-- everyone else is found by exact username through find_by_username (no listing)
create or replace function public.shares_chat(other uuid)
returns boolean language sql security definer stable set search_path = public as $$
  select exists (select 1 from public.conversation_members a
                 join public.conversation_members b on a.conversation_id = b.conversation_id
                 where a.user_id = auth.uid() and b.user_id = other);
$$;
revoke all on function public.shares_chat(uuid) from public, anon;
grant execute on function public.shares_chat(uuid) to authenticated;

drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated
  using (id = auth.uid() or public.shares_chat(id));

create or replace function public.find_by_username(name text)
returns table (id uuid, display_name text, avatar_url text, status_text text,
               last_seen_at timestamptz, created_at timestamptz, username text)
language sql security definer stable set search_path = public as $$
  select p.id, p.display_name, p.avatar_url, p.status_text, p.last_seen_at, p.created_at, p.username
  from public.profiles p where p.username = lower(trim(name)) and p.id <> auth.uid() limit 1;
$$;
revoke all on function public.find_by_username(text) from public, anon;
grant execute on function public.find_by_username(text) to authenticated;

-- clients can never write phone_e164 (only the server can); anon writes nothing
revoke insert, update, delete on public.profiles from anon;
revoke insert, update on public.profiles from authenticated;
-- username and public_key are in the INSERT grant on purpose: the app writes
-- both on the profile row it creates. Postgres reports a missing column
-- privilege as a bare "permission denied for table profiles", which reads like
-- a broken app rather than a missing grant - TEST lost exactly these two on
-- 2026-12-07 and the sign-up page stalled on it.
grant insert (id, display_name, username, public_key) on public.profiles to authenticated;
grant update (display_name, avatar_url, status_text, last_seen_at, username) on public.profiles to authenticated;
