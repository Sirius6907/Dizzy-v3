-- ============================================================================
-- Tests for 20261212_phase45_social_completion.sql (Phase 4/5 completion)
-- Roll-into the local stack chain: harness -> 20261210 -> grants ->
-- 20261211 -> 20261212 -> this file. Ends in ROLLBACK; safe to re-run.
-- ============================================================================

begin;

-- ── fixtures ────────────────────────────────────────────────────────────────
-- c1 me · c2 friend · c3 taste peer · c4 friend-of-friend · c5 group member
-- c6 blocked taste peer · c7 kids taste account
insert into auth.users (id, aud, role, email, created_at, updated_at)
values
  ('00000000-0000-0000-0000-0000000000c1','authenticated','authenticated','c1@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000c2','authenticated','authenticated','c2@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000c3','authenticated','authenticated','c3@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000c4','authenticated','authenticated','c4@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000c5','authenticated','authenticated','c5@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000c6','authenticated','authenticated','c6@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000c7','authenticated','authenticated','c7@test.local', now(), now())
on conflict (id) do nothing;

insert into public.usernames (user_id, username) values
  ('00000000-0000-0000-0000-0000000000c1','meera'),
  ('00000000-0000-0000-0000-0000000000c2','farhan'),
  ('00000000-0000-0000-0000-0000000000c3','tara'),
  ('00000000-0000-0000-0000-0000000000c4','xavier'),
  ('00000000-0000-0000-0000-0000000000c5','member7'),
  ('00000000-0000-0000-0000-0000000000c6','blocked6'),
  ('00000000-0000-0000-0000-0000000000c7','kid7')
on conflict (user_id) do nothing;

insert into public.profiles (profile_id, user_id, name, is_kids) values
  ('p-c1','00000000-0000-0000-0000-0000000000c1','Meera', false),
  ('p-c2','00000000-0000-0000-0000-0000000000c2','Farhan', false),
  ('p-c3','00000000-0000-0000-0000-0000000000c3','Tara', false),
  ('p-c4','00000000-0000-0000-0000-0000000000c4','Xavier', false),
  ('p-c5','00000000-0000-0000-0000-0000000000c5','Member', false),
  ('p-c6','00000000-0000-0000-0000-0000000000c6','Blocked', false),
  ('p-c7','00000000-0000-0000-0000-0000000000c7','Kid', true)
on conflict (user_id, profile_id) do nothing;

-- social_profiles rows are synced from profiles by the 20261210 trigger;
-- make sure every fixture user has one, then tune flags.
insert into public.social_profiles (user_id, display_name, taste_public, avatar_path, pinned_titles)
select u.user_id, u.username, false, null, '[]'::jsonb
from public.usernames u
where u.user_id::text like '00000000-0000-0000-0000-0000000000c%'
on conflict (user_id) do nothing;

update public.social_profiles set taste_public = true
where user_id in ('00000000-0000-0000-0000-0000000000c3',
                  '00000000-0000-0000-0000-0000000000c6',
                  '00000000-0000-0000-0000-0000000000c7',
                  '00000000-0000-0000-0000-0000000000c2');
update public.social_profiles
set pinned_titles = '[{"title":"Arrival","poster":"p1"}]'::jsonb,
    avatar_path = '00000000-0000-0000-0000-0000000000c3/42.jpg'
where user_id = '00000000-0000-0000-0000-0000000000c3';

insert into public.friendships (requester_id, addressee_id, status) values
  ('00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000c2','accepted'),
  ('00000000-0000-0000-0000-0000000000c2','00000000-0000-0000-0000-0000000000c4','accepted'),
  ('00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000c6','blocked')
on conflict (requester_id, addressee_id) do update set status = excluded.status;

insert into public.taste_profiles (user_id, top_genres, top_langs, top_titles, event_count) values
  ('00000000-0000-0000-0000-0000000000c1','["Action","Drama"]'::jsonb,'["Hindi"]'::jsonb,'[]'::jsonb, 20),
  ('00000000-0000-0000-0000-0000000000c2','["Action","Drama"]'::jsonb,'["Hindi"]'::jsonb,'[]'::jsonb, 15),
  ('00000000-0000-0000-0000-0000000000c3','["Action","Drama","Comedy"]'::jsonb,'["Hindi","English"]'::jsonb,'[]'::jsonb, 12),
  ('00000000-0000-0000-0000-0000000000c6','["Action"]'::jsonb,'["Hindi"]'::jsonb,'[]'::jsonb, 9),
  ('00000000-0000-0000-0000-0000000000c7','["Action","Drama"]'::jsonb,'["Hindi"]'::jsonb,'[]'::jsonb, 9)
on conflict (user_id) do update set
  top_genres = excluded.top_genres, top_langs = excluded.top_langs, event_count = excluded.event_count;

insert into public.dm_threads (thread_id, user1_id, user2_id) values
  ('dm:c1c2','00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000c2'),
  ('dm:c1c6','00000000-0000-0000-0000-0000000000c1','00000000-0000-0000-0000-0000000000c6')
on conflict (thread_id) do nothing;

insert into public.group_threads (group_id, name, owner_id) values
  ('grp:phase45t','Phase45 Room','00000000-0000-0000-0000-0000000000c1')
on conflict (group_id) do nothing;

insert into public.group_members (group_id, user_id, role) values
  ('grp:phase45t','00000000-0000-0000-0000-0000000000c1','owner'),
  ('grp:phase45t','00000000-0000-0000-0000-0000000000c5','member')
on conflict (group_id, user_id) do nothing;

insert into public.devices (user_id, device_code, hwid_hash, sid, platform, app_version, last_seen_at)
values
  ('00000000-0000-0000-0000-0000000000c2','DEVCS01','hw-c2','sid-c2','android','1.3.9', now() - interval '10 minutes')
on conflict (sid) do nothing;

create or replace function public._test_as(p_uid uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_uid::text, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
end $$;

set local role authenticated;
select public._test_as('00000000-0000-0000-0000-0000000000c1');

-- ── 1. peer_last_seen returns the heartbeat instant ─────────────────────────
do $$
declare v_seen timestamptz;
begin
  v_seen := public.peer_last_seen('00000000-0000-0000-0000-0000000000c2');
  if v_seen is null or v_seen < now() - interval '11 minutes' or v_seen > now() then
    raise exception 'FAIL: peer_last_seen wrong value %', v_seen;
  end if;
  if public.peer_last_seen('00000000-0000-0000-0000-0000000000c4') is not null then
    raise exception 'FAIL: peer_last_seen should be null with no devices';
  end if;
end $$;

-- ── 2. social_profile_get: pinned + taste block, kids hidden ────────────────
do $$
declare v jsonb;
begin
  v := public.social_profile_get('00000000-0000-0000-0000-0000000000c3');
  if v->>'avatar_path' is distinct from '00000000-0000-0000-0000-0000000000c3/42.jpg' then
    raise exception 'FAIL: avatar_path missing in profile_get';
  end if;
  if not (v->'pinned_titles' @> '[{"title":"Arrival","poster":"p1"}]'::jsonb) then
    raise exception 'FAIL: pinned_titles missing in profile_get';
  end if;
  if v->'taste'->>'events' is distinct from '12' then
    raise exception 'FAIL: taste block missing/wrong in profile_get';
  end if;
  if public.social_profile_get('00000000-0000-0000-0000-0000000000c7') is not null then
    raise exception 'FAIL: kids profile must stay hidden';
  end if;
end $$;

-- ── 3. taste discovery: peer in, friend/kids/blocked out ────────────────────
do $$
declare v_ids uuid[];
begin
  select array_agg(user_id) into v_ids from public.discover_taste_peers(10);
  if not ('00000000-0000-0000-0000-0000000000c3' = any (v_ids)) then
    raise exception 'FAIL: taste peer c3 not discovered';
  end if;
  if '00000000-0000-0000-0000-0000000000c2' = any (v_ids) then
    raise exception 'FAIL: existing friend in taste discovery';
  end if;
  if '00000000-0000-0000-0000-0000000000c6' = any (v_ids) then
    raise exception 'FAIL: blocked user in taste discovery';
  end if;
  if '00000000-0000-0000-0000-0000000000c7' = any (v_ids) then
    raise exception 'FAIL: kids user in taste discovery';
  end if;
end $$;

-- ── 4. friends-of-friends ───────────────────────────────────────────────────
do $$
declare v_ids uuid[];
begin
  select array_agg(user_id) into v_ids from public.discover_friends_of_friends(10);
  if not ('00000000-0000-0000-0000-0000000000c4' = any (v_ids)) then
    raise exception 'FAIL: friend-of-friend c4 not discovered';
  end if;
  if '00000000-0000-0000-0000-0000000000c2' = any (v_ids) then
    raise exception 'FAIL: direct friend in FoF discovery';
  end if;
  if '00000000-0000-0000-0000-0000000000c1' = any (v_ids) then
    raise exception 'FAIL: self in FoF discovery';
  end if;
end $$;

-- ── 5. send_dm_message: happy path + idempotency + blocked guard ────────────
do $$
declare v_id uuid; v_again uuid;
begin
  v_id := public.send_dm_message('dm:c1c2', gen_random_uuid(), 'text', 'hello c2', null);
  if v_id is null then raise exception 'FAIL: send_dm_message returned null'; end if;
  if not exists (select 1 from public.dm_messages where id = v_id and body = 'hello c2') then
    raise exception 'FAIL: sent row not stored';
  end if;

  begin
    perform public.send_dm_message('dm:c1c6', gen_random_uuid(), 'text', 'to blocked', null);
    raise exception 'FAIL: blocked pair send allowed';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
    -- expected: block guard (or request/kids guard chain) raises
  end;
end $$;

-- ── 6. send throttling: 30/min bucket refuses the 31st ──────────────────────
do $$
declare i int; v_ok int := 0;
begin
  for i in 1..31 loop
    begin
      perform public.send_dm_message('dm:c1c2', gen_random_uuid(), 'text', 'burst ' || i, null);
      v_ok := v_ok + 1;
    exception when others then
      if sqlerrm <> 'rate_limited' then raise; end if;
    end;
  end loop;
  -- 1 spent in block 5 + 31 attempts against a 30-token bucket (fresh refill
  -- inside the same tx second is negligible): at most 30 may pass total.
  if v_ok > 29 then
    raise exception 'FAIL: throttle allowed % burst sends', v_ok;
  end if;
end $$;

-- ── 7. group transfer: non-owner refused, owner succeeds, roles swap ────────
do $$
begin
  perform public._test_as('00000000-0000-0000-0000-0000000000c5');
  begin
    perform public.group_transfer_ownership('grp:phase45t','00000000-0000-0000-0000-0000000000c1');
    raise exception 'FAIL: non-owner transfer allowed';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;

  perform public._test_as('00000000-0000-0000-0000-0000000000c1');
  perform public.group_transfer_ownership('grp:phase45t','00000000-0000-0000-0000-0000000000c5');

  if not exists (select 1 from public.group_threads where group_id = 'grp:phase45t' and owner_id = '00000000-0000-0000-0000-0000000000c5') then
    raise exception 'FAIL: owner not transferred';
  end if;
end $$;

-- Role asserts run as superuser: the harness roster policy is own-row only
-- (the real 20261117 policy lets co-members read), so an authenticated
-- SELECT cannot see the other member's row here.
reset role;
do $$
begin
  if not exists (select 1 from public.group_members where group_id = 'grp:phase45t' and user_id = '00000000-0000-0000-0000-0000000000c5' and role = 'owner') then
    raise exception 'FAIL: new owner role not set';
  end if;
  if not exists (select 1 from public.group_members where group_id = 'grp:phase45t' and user_id = '00000000-0000-0000-0000-0000000000c1' and role = 'member') then
    raise exception 'FAIL: old owner not demoted to member';
  end if;
end $$;

rollback;
