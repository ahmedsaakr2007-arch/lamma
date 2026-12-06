create table if not exists public.email_codes (
  id uuid primary key default gen_random_uuid(),
  email text not null,
  purpose text not null,
  code_hash text not null,
  meta jsonb not null default '{}'::jsonb,
  user_id uuid,
  ip text,
  attempts int not null default 0,
  used boolean not null default false,
  expires_at timestamptz not null,
  created_at timestamptz not null default now()
);
create index if not exists email_codes_email_idx on public.email_codes (email, created_at desc);
alter table public.email_codes enable row level security;
revoke all on public.email_codes from anon, authenticated;

-- One atomic check: locks the newest unused code, counts the try, kills it at 5.
create or replace function public.auth_code_check(p_email text, p_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare r public.email_codes;
begin
  select * into r from public.email_codes
   where email = p_email and used = false
   order by created_at desc limit 1 for update;
  if not found then return jsonb_build_object('s','none'); end if;
  if r.expires_at < now() then
    update public.email_codes set used = true where id = r.id;
    return jsonb_build_object('s','expired');
  end if;
  if r.attempts >= 5 then
    update public.email_codes set used = true where id = r.id;
    return jsonb_build_object('s','locked');
  end if;
  if r.code_hash = p_hash then
    update public.email_codes set used = true where id = r.id;
    return jsonb_build_object('s','ok','purpose',r.purpose,'meta',r.meta,'user_id',r.user_id);
  end if;
  update public.email_codes set attempts = attempts + 1,
         used = (attempts + 1 >= 5) where id = r.id;
  if r.attempts + 1 >= 5 then return jsonb_build_object('s','locked'); end if;
  return jsonb_build_object('s','bad','left',5 - (r.attempts + 1));
end $$;
revoke all on function public.auth_code_check(text,text) from public, anon, authenticated;

create or replace function public.auth_user_id_by_email(p_email text)
returns uuid language sql security definer set search_path = public, auth as $$
  select id from auth.users where lower(email) = lower(p_email) limit 1 $$;
revoke all on function public.auth_user_id_by_email(text) from public, anon, authenticated;

create or replace function public.auth_code_rate(p_email text, p_ip text)
returns jsonb language sql security definer set search_path = public as $$
  select jsonb_build_object(
    'minute', (select count(*) from public.email_codes where email = p_email and created_at > now() - interval '1 minute'),
    'hour',   (select count(*) from public.email_codes where email = p_email and created_at > now() - interval '1 hour'),
    'ip',     (select count(*) from public.email_codes where ip = p_ip and created_at > now() - interval '1 hour')) $$;
revoke all on function public.auth_code_rate(text,text) from public, anon, authenticated;
