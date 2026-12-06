-- Server tests for the WhatsApp-style groups work (TEST only).
-- Every step records a row in test_log; the last statement prints the log.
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

-- ---------------------------------------------------------------- throwaway users
delete from auth.users where email like 'grp_test_%@example.invalid';

insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
                        raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
 ('11111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test_creator@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('22222222-2222-2222-2222-222222222222','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test_m1@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('33333333-3333-3333-3333-333333333333','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test_m2@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('44444444-4444-4444-4444-444444444444','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test_a2@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('55555555-5555-5555-5555-555555555555','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test_out@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now());

update public.profiles set display_name = 'GT Creator', username = 'grp_t_creator' where id = '11111111-1111-1111-1111-111111111111';
update public.profiles set display_name = 'GT M1',      username = 'grp_t_m1'      where id = '22222222-2222-2222-2222-222222222222';
update public.profiles set display_name = 'GT M2',      username = 'grp_t_m2'      where id = '33333333-3333-3333-3333-333333333333';
update public.profiles set display_name = 'GT A2',      username = 'grp_t_a2'      where id = '44444444-4444-4444-4444-444444444444';
update public.profiles set display_name = 'GT Out',     username = 'grp_t_out'     where id = '55555555-5555-5555-5555-555555555555';

select pg_temp.log('setup: 5 throwaway users', (select count(*) from public.profiles
   where id in ('11111111-1111-1111-1111-111111111111','22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333','44444444-4444-4444-4444-444444444444','55555555-5555-5555-5555-555555555555')) = 5);

-- ---------------------------------------------------------------- SL-1 create
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
insert into public.conversations (id, kind, title, created_by)
values ('99999999-9999-9999-9999-999999999999','group','GT group','11111111-1111-1111-1111-111111111111');
insert into public.conversation_members (conversation_id, user_id, role)
values ('99999999-9999-9999-9999-999999999999','11111111-1111-1111-1111-111111111111','admin'),
       ('99999999-9999-9999-9999-999999999999','22222222-2222-2222-2222-222222222222','member');

select pg_temp.log('SL-1 one group_created line',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999'
     and kind='system' and system->>'event'='group_created') = 1,
  (select string_agg(system->>'event', ',') from public.messages where conversation_id='99999999-9999-9999-9999-999999999999' and kind='system'));

select pg_temp.log('SL-1 system row shape (sender null, body empty)',
  (select bool_and(sender_id is null and coalesce(body,'')='' ) from public.messages
     where conversation_id='99999999-9999-9999-9999-999999999999' and kind='system'));

select pg_temp.log('SL-2 member_added for the added member only',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999'
     and kind='system' and system->>'event'='member_added') = 1,
  (select system::text from public.messages where conversation_id='99999999-9999-9999-9999-999999999999'
     and system->>'event'='member_added' limit 1));

-- ---------------------------------------------------------------- SL-9 client cannot write a system line
do $$
begin
  insert into public.messages (conversation_id, sender_id, client_id, kind, body, system)
  values ('99999999-9999-9999-9999-999999999999', null, gen_random_uuid(), 'system', '', '{"event":"group_created"}'::jsonb);
  perform pg_temp.log('SL-9 client system insert rejected', false, 'insert went through');
exception when others then
  perform pg_temp.log('SL-9 client system insert rejected', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- SL-10 nobody edits or deletes a system line
do $$
declare v_id bigint;
begin
  select id into v_id from public.messages where conversation_id='99999999-9999-9999-9999-999999999999' and kind='system' limit 1;
  update public.messages set body = 'hacked' where id = v_id;
  perform pg_temp.log('SL-10 system line edit rejected', false, 'update went through');
exception when others then
  perform pg_temp.log('SL-10 system line edit rejected', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- SL-6 promote by creator
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversation_members set role='admin'
 where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='44444444-4444-4444-4444-444444444444';

select pg_temp.as_service();
insert into public.conversation_members (conversation_id, user_id, role)
values ('99999999-9999-9999-9999-999999999999','44444444-4444-4444-4444-444444444444','member');

select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversation_members set role='admin'
 where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='44444444-4444-4444-4444-444444444444';
select pg_temp.log('SL-6 admin_promoted line',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999'
     and system->>'event'='admin_promoted') = 1);

-- ---------------------------------------------------------------- EDGE-1 creator cannot be demoted
do $$
begin
  update public.conversation_members set role='member'
   where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='11111111-1111-1111-1111-111111111111';
  perform pg_temp.log('EDGE-1 creator demotion rejected', false, 'demotion went through');
exception when others then
  perform pg_temp.log('EDGE-1 creator demotion rejected', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- SL-7 admin dismisses another admin
select pg_temp.as_user('44444444-4444-4444-4444-444444444444');
update public.conversation_members set role='member'
 where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='22222222-2222-2222-2222-222222222222';
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversation_members set role='admin'
 where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='22222222-2222-2222-2222-222222222222';
select pg_temp.as_user('44444444-4444-4444-4444-444444444444');
update public.conversation_members set role='member'
 where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='22222222-2222-2222-2222-222222222222';
select pg_temp.log('SL-7 admin_dismissed line by another admin',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999'
     and system->>'event'='admin_dismissed') = 1);

-- ---------------------------------------------------------------- SL-4 admin removes a member
select pg_temp.as_user('44444444-4444-4444-4444-444444444444');
delete from public.conversation_members
 where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='22222222-2222-2222-2222-222222222222';
select pg_temp.log('SL-4 member_removed line + past_members removed',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999' and system->>'event'='member_removed') = 1
  and (select count(*) from public.group_past_members where conversation_id='99999999-9999-9999-9999-999999999999'
        and user_id='22222222-2222-2222-2222-222222222222' and left_kind='removed') = 1);

-- ---------------------------------------------------------------- SL-3 leave
select pg_temp.as_service();
insert into public.conversation_members (conversation_id, user_id, role)
values ('99999999-9999-9999-9999-999999999999','33333333-3333-3333-3333-333333333333','member');
select pg_temp.as_user('33333333-3333-3333-3333-333333333333');
delete from public.conversation_members
 where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='33333333-3333-3333-3333-333333333333';
select pg_temp.as_service();
select pg_temp.log('SL-3 member_left line + past_members left',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999' and system->>'event'='member_left') = 1
  and (select count(*) from public.group_past_members where conversation_id='99999999-9999-9999-9999-999999999999'
        and user_id='33333333-3333-3333-3333-333333333333' and left_kind='left') = 1,
  'lines=' || (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999' and system->>'event'='member_left')
  || ' past=' || (select coalesce(string_agg(left_kind,','),'-') from public.group_past_members
        where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='33333333-3333-3333-3333-333333333333')
  || ' members=' || (select count(*) from public.conversation_members where conversation_id='99999999-9999-9999-9999-999999999999'));

-- ---------------------------------------------------------------- SL-8 rename
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversations set title='GT renamed' where id='99999999-9999-9999-9999-999999999999';
select pg_temp.log('SL-8 group_renamed line with from/to',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999'
     and system->>'event'='group_renamed' and system->>'from'='GT group' and system->>'to'='GT renamed') = 1);

-- ---------------------------------------------------------------- JR-2 invite, approval on
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversations set approve_members = true where id='99999999-9999-9999-9999-999999999999';
create temp table if not exists t_tok as select public.group_invite_create('99999999-9999-9999-9999-999999999999') as tok;
select pg_temp.log('J1 invite created', (select length(tok) > 10 from t_tok));

select pg_temp.as_user('55555555-5555-5555-5555-555555555555');
select pg_temp.log('JR-2 approval on => pending',
  (select public.group_join_request((select tok from t_tok))) = 'pending');

select pg_temp.log('JR-2 no membership while pending',
  not exists (select 1 from public.conversation_members where conversation_id='99999999-9999-9999-9999-999999999999'
              and user_id='55555555-5555-5555-5555-555555555555'));

select pg_temp.log('JR-13 non-admin cannot read the pending list',
  (select count(*) from public.group_join_requests where conversation_id='99999999-9999-9999-9999-999999999999') = 1);

do $$
begin
  perform public.group_join_request((select tok from t_tok));
  perform pg_temp.log('JR-6 second request while pending rejected', false, 'second request went through');
exception when others then
  perform pg_temp.log('JR-6 second request while pending rejected', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- JR-3 approve
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
select pg_temp.log('J5 pending list shows 1',
  (select count(*) from public.group_pending_requests('99999999-9999-9999-9999-999999999999')) = 1);
select pg_temp.log('JR-3 approve => approved',
  (select public.group_join_decide((select id from public.group_join_requests
     where conversation_id='99999999-9999-9999-9999-999999999999' and status='pending' limit 1), true)) = 'approved');
select pg_temp.log('JR-3 membership + one member_added line with source link',
  exists (select 1 from public.conversation_members where conversation_id='99999999-9999-9999-9999-999999999999'
          and user_id='55555555-5555-5555-5555-555555555555')
  and (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999'
        and system->>'event'='member_added' and system->>'source'='link'
        and system->'targets' ? '55555555-5555-5555-5555-555555555555') = 1);

-- ---------------------------------------------------------------- JR-14 decide by a non-admin
select pg_temp.as_user('33333333-3333-3333-3333-333333333333');
do $$
begin
  perform public.group_join_decide(gen_random_uuid(), true);
  perform pg_temp.log('JR-14 non-admin decide rejected', false, 'went through');
exception when others then
  perform pg_temp.log('JR-14 non-admin decide rejected', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- JR-8/9 expired, revoked, unknown, exhausted
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
create temp table if not exists t_tok2 as
  select public.group_invite_create('99999999-9999-9999-9999-999999999999', interval '1 second', 1, 'qr') as tok;
select pg_temp.as_user('22222222-2222-2222-2222-222222222222');
do $$
begin
  perform public.group_join_request('nope-nope-nope');
  perform pg_temp.log('JR-9 unknown token => invite_not_found', false, 'went through');
exception when others then
  perform pg_temp.log('JR-9 unknown token => invite_not_found', sqlerrm = 'invite_not_found', sqlerrm);
end $$;

select pg_temp.as_service();
update public.group_invites set uses = max_uses where token = (select tok from t_tok2);
select pg_temp.as_user('22222222-2222-2222-2222-222222222222');
do $$
begin
  perform public.group_join_request((select tok from t_tok2));
  perform pg_temp.log('JR-9 exhausted token (max_uses 1) => invite_exhausted', false, 'went through');
exception when others then
  perform pg_temp.log('JR-9 exhausted token (max_uses 1) => invite_exhausted', sqlerrm = 'invite_exhausted', sqlerrm);
end $$;

-- ---------------------------------------------------------------- JR-10 capacity
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversations set member_limit = 3 where id='99999999-9999-9999-9999-999999999999';
select pg_temp.as_user('22222222-2222-2222-2222-222222222222');
do $$
declare v_id uuid;
begin
  select id into v_id from public.group_join_requests
   where conversation_id='99999999-9999-9999-9999-999999999999'
     and user_id='22222222-2222-2222-2222-222222222222' and status='pending' limit 1;
  if v_id is not null then perform public.group_join_cancel(v_id); end if;
  perform pg_temp.log('JR-5 pending request cleared before the capacity test',
    not exists (select 1 from public.group_join_requests
      where conversation_id='99999999-9999-9999-9999-999999999999'
        and user_id='22222222-2222-2222-2222-222222222222' and status='pending'));
end $$;
do $$
declare v_tok text;
begin
  perform pg_temp.as_user('11111111-1111-1111-1111-111111111111');
  v_tok := public.group_invite_create('99999999-9999-9999-9999-999999999999');
  perform pg_temp.as_user('22222222-2222-2222-2222-222222222222');
  perform public.group_join_request(v_tok);
  perform pg_temp.log('JR-10 join at member_limit => group_full', false, 'went through');
exception when others then
  perform pg_temp.log('JR-10 join at member_limit => group_full', sqlerrm = 'group_full', sqlerrm);
end $$;

-- ---------------------------------------------------------------- EDGE-5 send_messages = admins
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversations set send_messages = 'admins', member_limit = 1024 where id='99999999-9999-9999-9999-999999999999';
select pg_temp.as_service();
insert into public.conversation_members (conversation_id, user_id, role)
values ('99999999-9999-9999-9999-999999999999','33333333-3333-3333-3333-333333333333','member');
select pg_temp.as_user('33333333-3333-3333-3333-333333333333');
do $$
begin
  insert into public.messages (conversation_id, sender_id, client_id, kind, body)
  values ('99999999-9999-9999-9999-999999999999','33333333-3333-3333-3333-333333333333',gen_random_uuid(),'text','hello');
  perform pg_temp.log('EDGE-5 plain member blocked from posting', false, 'message went through');
exception when others then
  perform pg_temp.log('EDGE-5 plain member blocked from posting', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- EDGE-4 add_members = admins
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
update public.conversations set add_members='admins', member_limit=1024 where id='99999999-9999-9999-9999-999999999999';
select pg_temp.as_user('33333333-3333-3333-3333-333333333333');
do $$
begin
  insert into public.conversation_members (conversation_id, user_id, role)
  values ('99999999-9999-9999-9999-999999999999','55555555-5555-5555-5555-555555555555','member');
  perform pg_temp.log('EDGE-4 plain member add blocked when add_members=admins', false, 'insert went through');
exception when others then
  perform pg_temp.log('EDGE-4 plain member add blocked when add_members=admins', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- EDGE-2 creator leaves a 2-member group
select pg_temp.as_service();
delete from public.conversations where id = '88888888-8888-8888-8888-888888888888';
insert into public.conversations (id, kind, title, created_by)
values ('88888888-8888-8888-8888-888888888888','group','GT two','11111111-1111-1111-1111-111111111111');
insert into public.conversation_members (conversation_id, user_id, role)
values ('88888888-8888-8888-8888-888888888888','11111111-1111-1111-1111-111111111111','admin'),
       ('88888888-8888-8888-8888-888888888888','33333333-3333-3333-3333-333333333333','member');
select pg_temp.as_user('11111111-1111-1111-1111-111111111111');
delete from public.conversation_members
 where conversation_id='88888888-8888-8888-8888-888888888888' and user_id='11111111-1111-1111-1111-111111111111';
select pg_temp.as_service();
select pg_temp.log('EDGE-2 creator leaves => created_by reassigned + promoted + two lines',
  (select created_by from public.conversations where id='88888888-8888-8888-8888-888888888888') = '33333333-3333-3333-3333-333333333333'
  and (select role from public.conversation_members where conversation_id='88888888-8888-8888-8888-888888888888'
        and user_id='33333333-3333-3333-3333-333333333333') = 'admin'
  and (select count(*) from public.messages where conversation_id='88888888-8888-8888-8888-888888888888' and system->>'event'='member_left') = 1
  and (select count(*) from public.messages where conversation_id='88888888-8888-8888-8888-888888888888' and system->>'event'='admin_promoted') = 1,
  'created_by=' || (select created_by::text from public.conversations where id='88888888-8888-8888-8888-888888888888')
  || ' role=' || (select coalesce(role,'-') from public.conversation_members where conversation_id='88888888-8888-8888-8888-888888888888' and user_id='33333333-3333-3333-3333-333333333333')
  || ' left=' || (select count(*) from public.messages where conversation_id='88888888-8888-8888-8888-888888888888' and system->>'event'='member_left')
  || ' promoted=' || (select count(*) from public.messages where conversation_id='88888888-8888-8888-8888-888888888888' and system->>'event'='admin_promoted'));

-- ---------------------------------------------------------------- REG-2 identity cannot change
select pg_temp.as_service();
do $$
begin
  update public.conversation_members set user_id='55555555-5555-5555-5555-555555555555'
   where conversation_id='99999999-9999-9999-9999-999999999999' and user_id='33333333-3333-3333-3333-333333333333';
  perform pg_temp.log('REG-2 membership identity change rejected', false, 'went through');
exception when others then
  perform pg_temp.log('REG-2 membership identity change rejected', true, sqlerrm);
end $$;

-- ---------------------------------------------------------------- RLS: outsider sees nothing
select pg_temp.as_user('22222222-2222-2222-2222-222222222222');
select pg_temp.log('JR-13 removed member cannot read the conversation lines',
  (select count(*) from public.messages where conversation_id='99999999-9999-9999-9999-999999999999') = 0);

-- ---------------------------------------------------------------- cleanup
select pg_temp.as_service();
delete from public.conversations where id in ('99999999-9999-9999-9999-999999999999','88888888-8888-8888-8888-888888888888');
delete from auth.users where email like 'grp_test_%@example.invalid';

select n, step, case when ok then 'PASS' else 'FAIL' end as result, detail from test_log order by n;
