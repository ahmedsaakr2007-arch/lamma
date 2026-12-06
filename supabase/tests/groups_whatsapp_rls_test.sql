-- RLS-level checks for S2: a normal member's kind='system' insert must be
-- refused by the insert policy itself, not only by the BEFORE trigger.
-- The trigger is disabled for the decisive checks so the policy is what answers.
begin;

create temp table if not exists test_log (n serial, step text, ok boolean, detail text);
truncate test_log;

create or replace function pg_temp.log(step text, ok boolean, detail text default null)
returns void language sql security definer set search_path to pg_temp, public
as $$ insert into pg_temp.test_log(step, ok, detail) values (step, ok, detail); $$;

create or replace function pg_temp.as_user(u uuid) returns void language plpgsql as $$
begin
  execute 'reset role';
  execute 'set local role authenticated';
  perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
end $$;

create or replace function pg_temp.as_service() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claims', '', true);
end $$;

delete from auth.users where email like 'grp_test3_%@example.invalid';
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
                        raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
 ('b1111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test3_creator@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('b2222222-2222-2222-2222-222222222222','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test3_member@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now());
update public.profiles set display_name='G3 Creator', username='grp3_creator' where id='b1111111-1111-1111-1111-111111111111';
update public.profiles set display_name='G3 Member',  username='grp3_member'  where id='b2222222-2222-2222-2222-222222222222';

select pg_temp.as_user('b1111111-1111-1111-1111-111111111111');
insert into public.conversations (id, kind, title, created_by)
values ('66666666-6666-6666-6666-666666666666','group','G3 group','b1111111-1111-1111-1111-111111111111');
insert into public.conversation_members (conversation_id, user_id, role)
values ('66666666-6666-6666-6666-666666666666','b1111111-1111-1111-1111-111111111111','admin'),
       ('66666666-6666-6666-6666-666666666666','b2222222-2222-2222-2222-222222222222','member');

select pg_temp.as_service();
select pg_temp.log('server-written lines exist for this group (triggers work under the new policy)',
  (select count(*) from public.messages where conversation_id='66666666-6666-6666-6666-666666666666'
     and kind='system') >= 2,
  'lines=' || (select count(*) from public.messages where conversation_id='66666666-6666-6666-6666-666666666666' and kind='system'));

-- the decisive check: trigger off, so only the policy can refuse
select pg_temp.as_service();
alter table public.messages disable trigger guard_message_insert;
select pg_temp.as_user('b2222222-2222-2222-2222-222222222222');
do $$
begin
  insert into public.messages (conversation_id, sender_id, client_id, kind, body, system)
  values ('66666666-6666-6666-6666-666666666666', null, gen_random_uuid(), 'system', '', '{"event":"member_removed","targets":["b1111111-1111-1111-1111-111111111111"]}'::jsonb);
  perform pg_temp.log('POLICY member kind=system rejected with trigger off', false, 'insert went through');
exception when others then
  perform pg_temp.log('POLICY member kind=system rejected with trigger off', sqlstate = '42501', sqlstate || ' ' || sqlerrm);
end $$;

do $$
begin
  insert into public.messages (conversation_id, sender_id, client_id, kind, body)
  values ('66666666-6666-6666-6666-666666666666','b1111111-1111-1111-1111-111111111111',gen_random_uuid(),'text','forged as the creator');
  perform pg_temp.log('POLICY member cannot post as another sender', false, 'insert went through');
exception when others then
  perform pg_temp.log('POLICY member cannot post as another sender', sqlstate = '42501', sqlstate || ' ' || sqlerrm);
end $$;

-- a normal member message must still pass with the trigger off
do $$
begin
  insert into public.messages (conversation_id, sender_id, client_id, kind, body)
  values ('66666666-6666-6666-6666-666666666666','b2222222-2222-2222-2222-222222222222',gen_random_uuid(),'text','hello');
  perform pg_temp.log('POLICY normal member text still allowed', true, null);
exception when others then
  perform pg_temp.log('POLICY normal member text still allowed', false, sqlerrm);
end $$;

-- send_messages = admins is a policy rule as well
select pg_temp.as_service();
update public.conversations set send_messages = 'admins' where id='66666666-6666-6666-6666-666666666666';
select pg_temp.as_user('b2222222-2222-2222-2222-222222222222');
do $$
begin
  insert into public.messages (conversation_id, sender_id, client_id, kind, body)
  values ('66666666-6666-6666-6666-666666666666','b2222222-2222-2222-2222-222222222222',gen_random_uuid(),'text','blocked');
  perform pg_temp.log('POLICY send_messages=admins rejects a plain member with trigger off', false, 'insert went through');
exception when others then
  perform pg_temp.log('POLICY send_messages=admins rejects a plain member with trigger off', sqlstate = '42501', sqlstate || ' ' || sqlerrm);
end $$;

-- with the trigger back on, the same forged system line is still refused
select pg_temp.as_service();
alter table public.messages enable trigger guard_message_insert;
select pg_temp.as_user('b2222222-2222-2222-2222-222222222222');
do $$
begin
  insert into public.messages (conversation_id, sender_id, client_id, kind, body, system)
  values ('66666666-6666-6666-6666-666666666666', null, gen_random_uuid(), 'system', '', '{"event":"admin_promoted","targets":["b2222222-2222-2222-2222-222222222222"]}'::jsonb);
  perform pg_temp.log('trigger on: member kind=system still refused', false, 'insert went through');
exception when others then
  perform pg_temp.log('trigger on: member kind=system still refused', true, sqlstate || ' ' || sqlerrm);
end $$;


select pg_temp.as_service();
delete from public.conversations where id = '66666666-6666-6666-6666-666666666666';
delete from auth.users where email like 'grp_test3_%@example.invalid';

select n, step, case when ok then 'PASS' else 'FAIL' end as result, detail from test_log order by n;
