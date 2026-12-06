create table if not exists public.mail_senders(
  name text primary key, priority int not null, host text not null, port int not null,
  smtp_user text, from_email text not null, secret_user_name text, secret_pass_name text not null,
  enabled boolean not null default true, sent_day date, sent_today int not null default 0,
  disabled_until timestamptz, last_error_at timestamptz);
alter table public.mail_senders enable row level security;
revoke all on public.mail_senders from anon, authenticated;
create or replace function public.mail_pick(p_day date, p_cap int) returns setof public.mail_senders
language plpgsql security definer set search_path=public as $$
begin
  update mail_senders set sent_today=0, sent_day=p_day where sent_day is distinct from p_day;
  return query select * from mail_senders where enabled and (disabled_until is null or disabled_until<now()) and sent_today<p_cap order by priority;
end $$;
create or replace function public.mail_ok(p_name text, p_day date) returns void language sql security definer set search_path=public as
$$ update mail_senders set sent_today=sent_today+1, sent_day=p_day where name=p_name $$;
create or replace function public.mail_fail(p_name text) returns void language sql security definer set search_path=public as
$$ update mail_senders set disabled_until=now()+interval '1 hour', last_error_at=now() where name=p_name $$;
revoke all on function public.mail_pick, public.mail_ok, public.mail_fail from public, anon, authenticated;
grant execute on function public.mail_pick, public.mail_ok, public.mail_fail to service_role;
insert into public.mail_senders(name,priority,host,port,smtp_user,from_email,secret_user_name,secret_pass_name) values
('gmail-primary',1,'smtp.gmail.com',587,'sakrmuhammed94@gmail.com','sakrmuhammed94@gmail.com',null,'GMAIL1_PASS'),
('brevo',9,'smtp-relay.brevo.com',587,'c6b3e7001@smtp-brevo.com','sakrmuhammed94@gmail.com',null,'BREVO_PASS')
on conflict(name) do nothing;
