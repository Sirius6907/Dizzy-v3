-- ============================================================================
-- RLS + trigger tests for 20261210_social_chat_100x.sql
-- 2026-12-07
--
-- Run against a LOCAL / throwaway database ONLY, inside the surrounding
-- transaction (the file ends in ROLLBACK — nothing is committed):
--
--   supabase db reset            # local stack, migration applied
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 \
--        -f supabase/tests/20261210_social_chat_100x_test.sql
--
-- NOT executed by the Phase 2 session (no local Postgres / Docker daemon on
-- the machine). Treat every assertion here as unverified until run.
-- ============================================================================

begin;

-- ── fixtures (inserted as the superuser, before switching role) ─────────────
-- Two adult accounts, one kids-only account, one blocked pair, one stranger.
insert into auth.users (id, aud, role, email, created_at, updated_at)
values
  ('00000000-0000-0000-0000-0000000000a1','authenticated','authenticated','a1@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000a2','authenticated','authenticated','a2@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000a3','authenticated','authenticated','a3@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000b1','authenticated','authenticated','blocked@test.local', now(), now())
on conflict (id) do nothing;

insert into public.usernames (user_id, username) values
  ('00000000-0000-0000-0000-0000000000a1','alice'),
  ('00000000-0000-0000-0000-0000000000a2','bob'),
  ('00000000-0000-0000-0000-0000000000a3','kidravi'),
  ('00000000-0000-0000-0000-0000000000b1','blocker')
on conflict (user_id) do nothing;

insert into public.profiles (profile_id, user_id, name, is_kids) values
  ('p-a1','00000000-0000-0000-0000-0000000000a1','Alice', false),
  ('p-a2','00000000-0000-0000-0000-0000000000a2','Bob',   false),
  ('p-a3','00000000-0000-0000-0000-0000000000a3','Ravi',  true),
  ('p-b1','00000000-0000-0000-0000-0000000000b1','Block', false)
on conflict (user_id, profile_id) do nothing;

insert into public.dm_threads (thread_id, user1_id, user2_id) values
  ('dm:a1a2','00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000a2'),
  ('dm:a1b1','00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000b1'),
  ('dm:a1a3','00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000a3')
on conflict (thread_id) do nothing;

-- accepted friendship a1<->a2; blocked a1<->b1
insert into public.friendships (requester_id, addressee_id, status) values
  ('00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000a2','accepted'),
  ('00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000b1','blocked')
on conflict (requester_id, addressee_id) do update set status = excluded.status;

-- ── helper: assume a user for auth.uid() ────────────────────────────────────
create or replace function public._test_as(p_uid uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_uid::text, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
end $$;

-- ── 1. non-participant cannot read reactions / receipts / state ────────────
-- A real state row for Alice on a thread Bob is not in, so the read check is
-- meaningful (an empty table would pass trivially).
insert into public.dm_thread_state (thread_id, user_id, last_read_at)
values ('dm:a1b1','00000000-0000-0000-0000-0000000000a1', now())
on conflict (thread_id, user_id) do nothing;

set local role authenticated;
select public._test_as('00000000-0000-0000-0000-0000000000a2');

do $$
begin
  -- Bob is not in dm:a1b1, so he must not read its read-state rows.
  if exists (select 1 from public.dm_thread_state where thread_id = 'dm:a1b1') then
    raise exception 'FAIL: non-participant read dm_thread_state';
  end if;
end $$;

do $$
begin
  begin
    perform public.dm_thread_receipts('dm:a1b1');
    raise exception 'FAIL: dm_thread_receipts allowed a non-participant';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
    -- expected 'not a participant'
  end;
end $$;

-- ── 2. edit after 15 minutes rejected; recent edit allowed ──────────────────
select public._test_as('00000000-0000-0000-0000-0000000000a1');
reset role;

insert into public.dm_messages (id, thread_id, sender_id, client_msg_id, kind, body, created_at)
values
  ('00000000-0000-0000-0000-00000000c001','dm:a1a2','00000000-0000-0000-0000-0000000000a1',
   '00000000-0000-0000-0000-000000000901','text','fresh', now()),
  ('00000000-0000-0000-0000-00000000c002','dm:a1a2','00000000-0000-0000-0000-0000000000a1',
   '00000000-0000-0000-0000-000000000902','text','stale', now() - interval '20 minutes')
on conflict (id) do nothing;

set local role authenticated;
select public._test_as('00000000-0000-0000-0000-0000000000a1');

-- recent edit succeeds
update public.dm_messages set body = 'fresh edited'
  where id = '00000000-0000-0000-0000-00000000c001';

do $$
begin
  if (select body from public.dm_messages where id = '00000000-0000-0000-0000-00000000c001') <> 'fresh edited' then
    raise exception 'FAIL: recent edit did not apply';
  end if;
  if (select edited_at from public.dm_messages where id = '00000000-0000-0000-0000-00000000c001') is null then
    raise exception 'FAIL: edited_at not set';
  end if;
end $$;

-- stale edit rejected by the trigger
do $$
begin
  begin
    update public.dm_messages set body = 'too late'
      where id = '00000000-0000-0000-0000-00000000c002';
    raise exception 'FAIL: stale edit was accepted';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
    -- expected 'edit window closed'
  end;
end $$;

-- ── 3. tombstone scrubs body; live empty body still rejected ───────────────
update public.dm_messages set deleted_at = now()
  where id = '00000000-0000-0000-0000-00000000c001';
do $$
begin
  if (select body from public.dm_messages where id = '00000000-0000-0000-0000-00000000c001') is not null then
    raise exception 'FAIL: tombstone did not scrub body';
  end if;
end $$;

do $$
begin
  begin
    insert into public.dm_messages (thread_id, sender_id, client_msg_id, kind, body)
    values ('dm:a1a2','00000000-0000-0000-0000-0000000000a1',
            '00000000-0000-0000-0000-000000000903','text','');
    raise exception 'FAIL: live empty body was accepted';
  exception when check_violation then
    null; -- expected
  end;
end $$;

-- ── 4. blocked pair INSERT raises (block guard fires first) ────────────────
select public._test_as('00000000-0000-0000-0000-0000000000a1');
do $$
begin
  begin
    insert into public.dm_messages (thread_id, sender_id, client_msg_id, kind, body)
    values ('dm:a1b1','00000000-0000-0000-0000-0000000000a1',
            '00000000-0000-0000-0000-000000000904','text','should not land');
    raise exception 'FAIL: blocked pair insert was accepted';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
    if sqlerrm not like '%blocked%' then
      raise exception 'FAIL: blocked insert raised wrong error: %', sqlerrm;
    end if;
  end;
end $$;

-- ── 5. kids-only account cannot be a DM participant ────────────────────────
do $$
begin
  begin
    insert into public.dm_messages (thread_id, sender_id, client_msg_id, kind, body)
    values ('dm:a1a3','00000000-0000-0000-0000-0000000000a1',
            '00000000-0000-0000-0000-000000000905','text','kids dm');
    raise exception 'FAIL: kids DM insert was accepted';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
    if sqlerrm not like '%kids%' then
      raise exception 'FAIL: kids guard raised wrong error: %', sqlerrm;
    end if;
  end;
end $$;

-- ── 6. request guard: pending only for non-friend pair ─────────────────────
-- a1 -> a3 is non-friend but kids-blocked; use a fresh non-friend adult below.
reset role;
insert into auth.users (id, aud, role, email, created_at, updated_at)
values ('00000000-0000-0000-0000-0000000000d1','authenticated','authenticated','d1@test.local', now(), now())
on conflict (id) do nothing;
insert into public.usernames (user_id, username) values
  ('00000000-0000-0000-0000-0000000000d1','dana') on conflict (user_id) do nothing;
insert into public.profiles (profile_id, user_id, name, is_kids) values
  ('p-d1','00000000-0000-0000-0000-0000000000d1','Dana', false) on conflict (user_id, profile_id) do nothing;
insert into public.dm_threads (thread_id, user1_id, user2_id) values
  ('dm:a1d1','00000000-0000-0000-0000-0000000000a1','00000000-0000-0000-0000-0000000000d1')
on conflict (thread_id) do nothing;

set local role authenticated;
select public._test_as('00000000-0000-0000-0000-0000000000a1');

insert into public.dm_messages (thread_id, sender_id, client_msg_id, kind, body)
values ('dm:a1d1','00000000-0000-0000-0000-0000000000a1',
        '00000000-0000-0000-0000-000000000906','text','hi stranger');

do $$
begin
  if (select state from public.dm_requests where thread_id = 'dm:a1d1') <> 'pending' then
    raise exception 'FAIL: stranger DM did not create a pending request';
  end if;
end $$;

-- friend pair skips the request row
insert into public.dm_messages (thread_id, sender_id, client_msg_id, kind, body)
values ('dm:a1a2','00000000-0000-0000-0000-0000000000a1',
        '00000000-0000-0000-0000-000000000907','text','hey friend');
do $$
begin
  if exists (select 1 from public.dm_requests where thread_id = 'dm:a1a2') then
    raise exception 'FAIL: friend DM created a request row';
  end if;
end $$;

-- ── 7. search_users never returns a kids-only profile ──────────────────────
do $$
begin
  if exists (
    select 1 from public.search_users('kid', 10)
    where username = 'kidravi'
  ) then
    raise exception 'FAIL: kids profile appeared in search_users';
  end if;
end $$;

-- ── 7b. storage: private bucket objects reject non-participant reads ──────
reset role;
insert into storage.objects (id, bucket_id, name, owner) values
  ('00000000-0000-0000-0000-00000000b001','dm-media','dm:a1a2/pic.jpg','00000000-0000-0000-0000-0000000000a1')
on conflict (id) do nothing;

set local role authenticated;
select public._test_as('00000000-0000-0000-0000-0000000000b1');
do $$
begin
  if exists (select 1 from storage.objects
             where bucket_id = 'dm-media' and name = 'dm:a1a2/pic.jpg') then
    raise exception 'FAIL: non-participant read a private dm-media object';
  end if;
end $$;

-- the actual participant can read it
select public._test_as('00000000-0000-0000-0000-0000000000a1');
do $$
begin
  if not exists (select 1 from storage.objects
                 where bucket_id = 'dm-media' and name = 'dm:a1a2/pic.jpg') then
    raise exception 'FAIL: participant could not read their own dm-media object';
  end if;
end $$;

-- none of the media/avatar buckets may be public
do $$
begin
  if exists (select 1 from storage.buckets
             where id in ('dm-media','group-media','avatars') and public) then
    raise exception 'FAIL: a media/avatar bucket is public';
  end if;
end $$;

-- ── 8. social_profile_get hides kids, shows adults ────────────────────────
do $$
begin
  if public.social_profile_get('00000000-0000-0000-0000-0000000000a3') is not null then
    raise exception 'FAIL: kids profile was readable via social_profile_get';
  end if;
  if public.social_profile_get('00000000-0000-0000-0000-0000000000a2') is null then
    raise exception 'FAIL: adult profile was hidden';
  end if;
end $$;

rollback;
