-- Tests for 20261213_mute_push_suppression.sql.
-- Run after: harness -> 20261210 -> grants -> 20261212 -> 20261213.
-- Rolled back at the end; safe to re-run.

begin;

insert into auth.users (id, aud, role, email, created_at, updated_at)
values
  ('00000000-0000-0000-0000-0000000000e1','authenticated','authenticated','sender@test.local', now(), now()),
  ('00000000-0000-0000-0000-0000000000e2','authenticated','authenticated','muted@test.local', now(), now())
on conflict (id) do nothing;

insert into public.usernames (user_id, username) values
  ('00000000-0000-0000-0000-0000000000e1','sender9'),
  ('00000000-0000-0000-0000-0000000000e2','muted9')
on conflict (user_id) do nothing;

insert into public.dm_threads (thread_id, user1_id, user2_id) values
  ('dm:e1e2','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2'),
  ('dm:e1e2free','00000000-0000-0000-0000-0000000000e1','00000000-0000-0000-0000-0000000000e2')
on conflict (thread_id) do nothing;

-- features flag the enqueue reads first
create table if not exists public.remote_config (
  key text primary key,
  value text not null default ''
);
insert into public.remote_config (key, value) values ('features', '{"social_push":"true"}')
on conflict (key) do update set value = excluded.value;

-- stub for the pg_net edge caller (exists on the real project, absent on
-- the bare harness stack; without it the enqueue inner exception block
-- rolls back its own guard insert)
create or replace function public.call_edge_function(text, jsonb)
returns bigint language sql as $$ select 1::bigint $$;

-- recipient muted the first thread for 8h; second thread mute expired 1m ago
insert into public.dm_thread_state (thread_id, user_id, muted_until) values
  ('dm:e1e2','00000000-0000-0000-0000-0000000000e2', now() + interval '8 hours'),
  ('dm:e1e2free','00000000-0000-0000-0000-0000000000e2', now() - interval '1 minute')
on conflict (thread_id, user_id) do update set muted_until = excluded.muted_until;

-- 1. muted thread: enqueue returns before any guard row is written
do $$
begin
  perform public.social_push_enqueue(
    'dm',
    '00000000-0000-0000-0000-0000000000e1',
    '00000000-0000-0000-0000-0000000000e2',
    'dm:e1e2',
    'hello muted',
    false
  );
  if exists (
    select 1 from public.social_push_guard
    where kind = 'dm' and entity_id = 'dm:e1e2'
  ) then
    raise exception 'FAIL: muted thread produced a push guard row';
  end if;
end $$;

-- 2. expired mute: enqueue proceeds (guard row written; the edge call itself
--    fails soft inside the function on a bare local stack, which is fine —
--    what matters is the mute check let it through). The guard table is
--    RPC-only RLS, so the row assert runs as superuser after reset.
do $$
begin
  perform public.social_push_enqueue(
    'dm',
    '00000000-0000-0000-0000-0000000000e1',
    '00000000-0000-0000-0000-0000000000e2',
    'dm:e1e2free',
    'hello again',
    false
  );
end $$;

reset role;
do $$
begin
  if not exists (
    select 1 from public.social_push_guard
    where kind = 'dm' and entity_id = 'dm:e1e2free'
  ) then
    raise exception 'FAIL: expired mute still suppressed the push';
  end if;
  if exists (
    select 1 from public.social_push_guard
    where kind = 'dm' and entity_id = 'dm:e1e2'
  ) then
    raise exception 'FAIL: muted thread guard row appeared on recheck';
  end if;
end $$;

rollback;
