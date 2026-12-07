-- ============================================================================
-- Functional tests for 20261211_admin_phase5_social.sql
-- Chain: harness -> 20261210 -> grants -> 20261211 -> this file.
-- Rolled back at the end; safe to re-run. Written 2026-12-07 (takeover):
-- the migration had applied cleanly but its RPCs were never executed.
-- ============================================================================

begin;

insert into auth.users (id, aud, role, email, created_at, updated_at)
values
  ('00000000-0000-0000-0000-0000000000d1','authenticated','authenticated','admin@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000d2','authenticated','authenticated','req@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000d3','authenticated','authenticated','rcp@test.local', now(), now())
on conflict (id) do nothing;

insert into public.admins (user_id) values
  ('00000000-0000-0000-0000-0000000000d1')
on conflict (user_id) do nothing;

insert into public.usernames (user_id, username) values
  ('00000000-0000-0000-0000-0000000000d2','requester9'),
  ('00000000-0000-0000-0000-0000000000d3','recipient9')
on conflict (user_id) do nothing;

insert into public.profiles (profile_id, user_id, name, is_kids) values
  ('p-d2','00000000-0000-0000-0000-0000000000d2','Requester', false),
  ('p-d3','00000000-0000-0000-0000-0000000000d3','Recipient', false)
on conflict (user_id, profile_id) do nothing;

insert into public.social_profiles (user_id, display_name, bio, link, avatar_path)
values ('00000000-0000-0000-0000-0000000000d2','Req Nine','hello bio','https://example.com','00000000-0000-0000-0000-0000000000d2/7.jpg')
on conflict (user_id) do update set
  display_name = excluded.display_name, bio = excluded.bio,
  link = excluded.link, avatar_path = excluded.avatar_path;

insert into public.dm_threads (thread_id, user1_id, user2_id) values
  ('dm:d2d3','00000000-0000-0000-0000-0000000000d2','00000000-0000-0000-0000-0000000000d3')
on conflict (thread_id) do nothing;

insert into public.dm_requests (thread_id, requester_id, recipient_id, state)
values ('dm:d2d3','00000000-0000-0000-0000-0000000000d2','00000000-0000-0000-0000-0000000000d3','pending')
on conflict (thread_id) do update set state = 'pending';

insert into public.dm_messages (thread_id, sender_id, client_msg_id, kind, body)
values ('dm:d2d3','00000000-0000-0000-0000-0000000000d2', gen_random_uuid(), 'text', 'hi there first contact')
on conflict (client_msg_id) do nothing;

insert into public.social_push_guard (kind, sender_id, recipient_id, entity_id, status)
values
  ('dm','00000000-0000-0000-0000-0000000000d2','00000000-0000-0000-0000-0000000000d3','dm:d2d3','queued'),
  ('mention','00000000-0000-0000-0000-0000000000d2','00000000-0000-0000-0000-0000000000d3','dm:d2d3','failed')
on conflict do nothing;

create or replace function public._test_as(p_uid uuid) returns void
language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    json_build_object('sub', p_uid::text, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_uid::text, true);
end $$;

set local role authenticated;

-- ── 1. non-admin is refused everywhere ──────────────────────────────────────
select public._test_as('00000000-0000-0000-0000-0000000000d2');
do $$
begin
  begin
    perform public.admin_dm_requests(10, 'pending');
    raise exception 'FAIL: non-admin listed dm requests';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
  begin
    perform public.admin_social_push_counts(7);
    raise exception 'FAIL: non-admin read push counts';
  exception when others then
    if sqlerrm like 'FAIL:%' then raise; end if;
  end;
end $$;

-- ── 2. admin lists the request with preview ─────────────────────────────────
select public._test_as('00000000-0000-0000-0000-0000000000d1');
do $$
declare v_count int; v_body text;
begin
  select count(*), max(last_body) into v_count, v_body
  from public.admin_dm_requests(10, 'pending');
  if v_count < 1 then raise exception 'FAIL: admin saw no pending requests'; end if;
  if v_body is distinct from 'hi there first contact' then
    raise exception 'FAIL: request preview wrong: %', v_body;
  end if;
end $$;

-- ── 3. admin accept writes state + audit ────────────────────────────────────
do $$
declare v jsonb;
begin
  v := public.admin_dm_request_decide('dm:d2d3', 'accept');
  if v->>'state' is distinct from 'accepted' then
    raise exception 'FAIL: decide did not accept';
  end if;
  -- dm_requests is participant-only RLS and the admin is not a participant,
  -- so state is checked back through the admin reader, not the table.
  if not exists (select 1 from public.admin_dm_requests(10, 'accepted') where thread_id = 'dm:d2d3') then
    raise exception 'FAIL: request state not updated';
  end if;
end $$;

-- ── 4. social profiles list + clear bio/link/avatar/all ────────────────────
do $$
begin
  if not exists (select 1 from public.admin_social_profiles(10, 'requester9')) then
    raise exception 'FAIL: profile search missed requester9';
  end if;
  perform public.admin_social_profile_clear('00000000-0000-0000-0000-0000000000d2', 'bio');
  -- Assert through the admin reader: social_profiles is owner-only RLS, so
  -- a direct authenticated SELECT by the admin sees no rows at all.
  if exists (select 1 from public.admin_social_profiles(10, 'requester9')
             where bio is not null) then
    raise exception 'FAIL: bio not cleared';
  end if;
  if not exists (select 1 from public.admin_social_profiles(10, 'requester9')
                 where link is not null) then
    raise exception 'FAIL: clear bio must not touch link';
  end if;
end $$;

-- ── 5. push counts by kind ──────────────────────────────────────────────────
do $$
declare v_dm int; v_mention_failed int;
begin
  select total into v_dm from public.admin_social_push_counts(7) where kind = 'dm';
  select failed into v_mention_failed from public.admin_social_push_counts(7) where kind = 'mention';
  if coalesce(v_dm, 0) < 1 then raise exception 'FAIL: dm push count missing'; end if;
  if coalesce(v_mention_failed, 0) < 1 then raise exception 'FAIL: mention failed count missing'; end if;
end $$;

-- ── 6. audit row exists (superuser view; admin_audit is RPC-only) ───────────
reset role;
do $$
begin
  if not exists (select 1 from public.admin_audit where action = 'dm_request_accept' and target = 'dm:d2d3') then
    raise exception 'FAIL: audit row missing';
  end if;
  if not exists (select 1 from public.admin_audit where action = 'social_profile_clear') then
    raise exception 'FAIL: profile clear audit row missing';
  end if;
end $$;

rollback;
