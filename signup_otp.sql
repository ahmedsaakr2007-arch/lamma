-- Passwordless first step (email code), then a "complete your account" page.
-- Run on TEST first. Rollback block at the end.

-- The phone typed on page 1 travels in the user metadata and is saved by the
-- sign-up trigger. It is NOT verified, so it must not be unique: otherwise the
-- first person to type a number would block its real owner. Nothing logs in or
-- searches by this column. Only the format is checked.
alter table public.profiles drop constraint if exists profiles_phone_e164_key;
drop index if exists public.profiles_phone_e164_key;
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare ph text := nullif(trim(new.raw_user_meta_data->>'phone'), '');
begin
  if ph is not null and ph !~ '^\+[0-9]{8,15}$' then
    ph := null;
  end if;
  insert into public.profiles (id, display_name, phone_e164)
  values (new.id,
          left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''),
                        nullif(split_part(coalesce(new.email, ''), '@', 1), ''), 'user'), 60),
          ph)
  on conflict (id) do nothing;
  return new;
end $$;

-- Nightly clean-up of sign-ups that never finished page 2: real-email
-- accounts older than 24 h with no username and no chats (decided from server
-- data only, never from user-writable metadata). Old phone accounts and anything with a chat are never touched.
create or replace function public.cleanup_incomplete_accounts()
returns integer language plpgsql security definer set search_path = public, auth as $$
declare n integer;
begin
  with gone as (
    delete from auth.users u
     where u.created_at < now() - interval '24 hours'
       and u.email not like '%@phone.lamma.app'
       and not exists (select 1 from public.profiles p where p.id = u.id and p.username is not null)
       and not exists (select 1 from public.conversation_members m where m.user_id = u.id)
       and not exists (select 1 from public.messages g where g.sender_id = u.id)
    returning 1)
  select count(*) into n from gone;
  return n;
end $$;
revoke all on function public.cleanup_incomplete_accounts() from public, anon, authenticated;

/* ROLLBACK
create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path = public as $f$
begin
  insert into public.profiles (id, display_name)
  values (new.id, left(coalesce(nullif(trim(new.raw_user_meta_data->>'name'), ''), nullif(split_part(coalesce(new.email, ''), '@', 1), ''), 'user'), 60))
  on conflict (id) do nothing;
  return new;
end $f$;
drop function if exists public.cleanup_incomplete_accounts();
-- (the unique index on phone_e164 was dropped on purpose; re-create it only if every phone is unique)
*/
