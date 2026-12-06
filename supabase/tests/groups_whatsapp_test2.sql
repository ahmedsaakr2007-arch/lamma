-- Server tests, second pass: the remaining join-request and role cases.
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

delete from auth.users where email like 'grp_test2_%@example.invalid';
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
                        raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
values
 ('a1111111-1111-1111-1111-111111111111','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test2_creator@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('a2222222-2222-2222-2222-222222222222','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test2_m1@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('a3333333-3333-3333-3333-333333333333','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test2_m2@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now()),
 ('a4444444-4444-4444-4444-444444444444','00000000-0000-0000-0000-000000000000','authenticated','authenticated','grp_test2_out@example.invalid',crypt('x',gen_salt('bf')),now(),'{"provider":"email","providers":["email"]}','{}',now(),now());
update public.profiles set display_name='G2 Creator', username='grp2_creator' where id='a1111111-1111-1111-1111-111111111111';
update public.profiles set display_name='G2 M1',      username='grp2_m1'      where id='a2222222-2222-2222-2222-222222222222';
update public.profiles set display_name='G2 M2',      username='grp2_m2'      where id='a3333333-3333-3333-3333-333333333333';
update public.profiles set display_name='G2 Out',     username='grp2_out'     where id='a4444444-4444-4444-4444-444444444444';

select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
insert into public.conversations (id, kind, title, created_by)
values ('77777777-7777-7777-7777-777777777777','group','G2 group','a1111111-1111-1111-1111-111111111111');
insert into public.conversation_members (conversation_id, user_id, role)
values ('77777777-7777-7777-7777-777777777777','a1111111-1111-1111-1111-111111111111','admin'),
       ('77777777-7777-7777-7777-777777777777','a2222222-2222-2222-2222-222222222222','admin'),
       ('77777777-7777-7777-7777-777777777777','a3333333-3333-3333-3333-333333333333','member');

-- SL-5 creator removes an admin
select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
delete from public.conversation_members
 where conversation_id='77777777-7777-7777-7777-777777777777' and user_id='a2222222-2222-2222-2222-222222222222';
select pg_temp.as_service();
select pg_temp.log('SL-5 creator removes an admin => one member_removed',
  (select count(*) from public.messages where conversation_id='77777777-7777-7777-7777-777777777777'
     and system->>'event'='member_removed' and system->'targets' ? 'a2222222-2222-2222-2222-222222222222') = 1);

-- EDGE-3 removing a non-member writes nothing
select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
delete from public.conversation_members
 where conversation_id='77777777-7777-7777-7777-777777777777' and user_id='a4444444-4444-4444-4444-444444444444';
select pg_temp.as_service();
select pg_temp.log('EDGE-3 removing a non-member writes no line',
  (select count(*) from public.messages where conversation_id='77777777-7777-7777-7777-777777777777'
     and system->>'event'='member_removed') = 1);

-- JR-1 approval off => joins straight away
select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
update public.conversations set approve_members = false where id='77777777-7777-7777-7777-777777777777';
create temp table if not exists t2_tok as select public.group_invite_create('77777777-7777-7777-7777-777777777777') as tok;
select pg_temp.as_user('a4444444-4444-4444-4444-444444444444');
select pg_temp.log('JR-1 approval off => joined',
  (select public.group_join_request((select tok from t2_tok))) = 'joined');
select pg_temp.as_service();
select pg_temp.log('JR-1 membership + one member_added with source link + uses incremented',
  exists (select 1 from public.conversation_members where conversation_id='77777777-7777-7777-7777-777777777777'
          and user_id='a4444444-4444-4444-4444-444444444444')
  and (select count(*) from public.messages where conversation_id='77777777-7777-7777-7777-777777777777'
        and system->>'event'='member_added' and system->>'source'='link'
        and system->'targets' ? 'a4444444-4444-4444-4444-444444444444') = 1
  and (select uses from public.group_invites where token=(select tok from t2_tok)) = 1);

-- JR-7 already a member
select pg_temp.as_user('a4444444-4444-4444-4444-444444444444');
do $$
begin
  perform public.group_join_request((select tok from t2_tok));
  perform pg_temp.log('JR-7 already member => already_member', false, 'went through');
exception when others then
  perform pg_temp.log('JR-7 already member => already_member', sqlerrm = 'already_member', sqlerrm);
end $$;

-- JR-8 expired invite
select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
create temp table if not exists t2_old as
  select public.group_invite_create('77777777-7777-7777-7777-777777777777', interval '1 second') as tok;
select pg_temp.as_service();
update public.group_invites set expires_at = now() - interval '1 minute' where token = (select tok from t2_old);
select pg_temp.as_user('a2222222-2222-2222-2222-222222222222');
do $$
begin
  perform public.group_join_request((select tok from t2_old));
  perform pg_temp.log('JR-8 expired => invite_expired', false, 'went through');
exception when others then
  perform pg_temp.log('JR-8 expired => invite_expired', sqlerrm = 'invite_expired', sqlerrm);
end $$;

-- JR-11 closed group
select pg_temp.as_service();
update public.conversations set closed_at = now() where id='77777777-7777-7777-7777-777777777777';
select pg_temp.as_user('a2222222-2222-2222-2222-222222222222');
do $$
begin
  perform public.group_join_request((select tok from t2_tok));
  perform pg_temp.log('JR-11 closed group => group_closed', false, 'went through');
exception when others then
  perform pg_temp.log('JR-11 closed group => group_closed', sqlerrm = 'group_closed', sqlerrm);
end $$;
select pg_temp.as_service();
update public.conversations set closed_at = null where id='77777777-7777-7777-7777-777777777777';

-- JR-4 reject leaves no membership and no line, and a second request is allowed
select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
update public.conversations set approve_members = true where id='77777777-7777-7777-7777-777777777777';
create temp table if not exists t2_before as
  select (select count(*) from public.messages
           where conversation_id='77777777-7777-7777-7777-777777777777'
             and system->>'event'='member_added'
             and system->'targets' ? 'a2222222-2222-2222-2222-222222222222') as n;
select pg_temp.as_user('a2222222-2222-2222-2222-222222222222');
select public.group_join_request((select tok from t2_tok));
select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
select pg_temp.log('JR-4 reject => rejected',
  (select public.group_join_decide((select id from public.group_join_requests
     where conversation_id='77777777-7777-7777-7777-777777777777' and status='pending' limit 1), false)) = 'rejected');
select pg_temp.as_service();
select pg_temp.log('JR-4 rejected request leaves no membership and no line',
  not exists (select 1 from public.conversation_members where conversation_id='77777777-7777-7777-7777-777777777777'
              and user_id='a2222222-2222-2222-2222-222222222222')
  and (select count(*) from public.messages where conversation_id='77777777-7777-7777-7777-777777777777'
        and system->>'event'='member_added' and system->'targets' ? 'a2222222-2222-2222-2222-222222222222')
      = (select n from t2_before));

select pg_temp.as_user('a2222222-2222-2222-2222-222222222222');
select pg_temp.log('JR-4 can request again after a rejection',
  (select public.group_join_request((select tok from t2_tok))) = 'pending');

-- JR-12 a removed member may re-request, old past_members row stays
select pg_temp.as_user('a1111111-1111-1111-1111-111111111111');
select public.group_join_decide((select id from public.group_join_requests
  where conversation_id='77777777-7777-7777-7777-777777777777' and status='pending' limit 1), true);
delete from public.conversation_members
 where conversation_id='77777777-7777-7777-7777-777777777777' and user_id='a2222222-2222-2222-2222-222222222222';
select pg_temp.as_user('a2222222-2222-2222-2222-222222222222');
select pg_temp.log('JR-12 removed member re-requests',
  (select public.group_join_request((select tok from t2_tok))) = 'pending');
select pg_temp.as_service();
select pg_temp.log('JR-12 past_members keeps the removal row',
  (select count(*) from public.group_past_members where conversation_id='77777777-7777-7777-7777-777777777777'
     and user_id='a2222222-2222-2222-2222-222222222222' and left_kind='removed') >= 1);

-- EDGE-7 past members list keeps the leaver and drops the current member
select pg_temp.log('EDGE-7 past members are not counted as current',
  not exists (select 1 from public.conversation_members where conversation_id='77777777-7777-7777-7777-777777777777'
              and user_id='a2222222-2222-2222-2222-222222222222')
  and (select count(*) from public.group_past_members where conversation_id='77777777-7777-7777-7777-777777777777') >= 1);

-- cleanup
select pg_temp.as_service();
delete from public.conversations where id = '77777777-7777-7777-7777-777777777777';
delete from auth.users where email like 'grp_test2_%@example.invalid';

select n, step, case when ok then 'PASS' else 'FAIL' end as result, detail from test_log order by n;
