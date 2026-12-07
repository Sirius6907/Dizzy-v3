-- ============================================================================
-- LOCAL-ONLY test harness: the pre-20261210 shape the Phase 2 migration needs.
-- Not a migration. Never run against a linked/production project.
--
-- The supabase/postgres image supplies auth/storage schemas + roles, but not
-- the app's base tables. This file recreates the exact column/constraint
-- shapes from the real migrations so 20261210_social_chat_100x.sql can be
-- applied and tested on a throwaway database.
-- ============================================================================

-- ── extension the identity RPCs depend on (trigram `%` + similarity) ────────
create extension if not exists pg_trgm with schema public;

-- ── auth helper (Supabase's auth.uid()): only on a bare image ──────────────
-- The CLI stack already ships auth.uid(); do not replace the platform function.
do $$
begin
  if not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'auth' and p.proname = 'uid'
  ) then
    execute $fn$
      create function auth.uid() returns uuid language sql stable as $body$
        select coalesce(
          nullif(current_setting('request.jwt.claim.sub', true), ''),
          (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
        )::uuid
      $body$;
    $fn$;
  end if;
end $$;

-- ── storage stubs (buckets/objects/foldername used by §5) ───────────────────
-- Only create storage tables on a bare image. On the CLI stack they already
-- exist and `postgres` has no CREATE on the storage schema, so an unconditional
-- `create table if not exists` would fail the privilege check before the
-- existence check. Guard on pg_class, which needs no schema privilege.
do $$
begin
  if not exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'storage' and c.relname = 'buckets'
  ) then
    create table storage.buckets (
      id text primary key,
      name text not null,
      public boolean not null default false
    );
  end if;
  if not exists (
    select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'storage' and c.relname = 'objects'
  ) then
    create table storage.objects (
      id uuid primary key default gen_random_uuid(),
      bucket_id text,
      name text,
      owner uuid
    );
  end if;
end $$;
-- On the CLI stack objects already exists (owned by supabase_storage_admin) and
-- RLS is already on; only an unprivileged-owned fresh table needs enabling.
do $$
begin
  if not (select relrowsecurity from pg_class where oid = 'storage.objects'::regclass) then
    alter table storage.objects enable row level security;
  end if;
exception when insufficient_privilege then
  null;
end $$;

-- storage.foldername already exists on the CLI stack; only create on a bare image.
do $$
begin
  if not exists (
    select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'storage' and p.proname = 'foldername'
  ) then
    execute $fn$
      create function storage.foldername(name text) returns text[]
      language plpgsql immutable as $body$
      declare _parts text[];
      begin
        _parts := string_to_array(name, '/');
        return _parts[1:array_length(_parts, 1) - 1];
      end $body$;
    $fn$;
  end if;
end $$;

-- ── base app tables (from schema_v119 + social/group migrations) ────────────
create table if not exists public.profiles (
  user_id uuid not null references auth.users(id) on delete cascade,
  profile_id text not null,
  name text not null default 'Profile',
  avatar text not null default 'default',
  is_kids boolean not null default false,
  pin_hash text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),  -- added by 20261012_username_history
  primary key (user_id, profile_id)
);
alter table public.profiles enable row level security;
create policy "user rw own profiles" on public.profiles
  for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

create table if not exists public.usernames (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text not null,
  username_lower text generated always as (lower(username)) stored,
  last_change_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);
create unique index if not exists idx_usernames_lower_uq
  on public.usernames(username_lower);
alter table public.usernames enable row level security;

create table if not exists public.friendships (
  requester_id uuid references auth.users(id) on delete cascade,
  addressee_id uuid references auth.users(id) on delete cascade,
  status text not null check (status in ('pending', 'accepted', 'blocked')),
  created_at timestamptz default now(),
  updated_at timestamptz default now(),
  primary key (requester_id, addressee_id),
  check (requester_id <> addressee_id)
);
alter table public.friendships enable row level security;

create table if not exists public.dm_threads (
  thread_id text primary key,
  user1_id uuid not null references auth.users(id) on delete cascade,
  user2_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz default now()
);
alter table public.dm_threads enable row level security;
create policy "Users access their own DM threads"
  on public.dm_threads for select to authenticated
  using (auth.uid() = user1_id or auth.uid() = user2_id);

create table if not exists public.dm_messages (
  id uuid primary key default gen_random_uuid(),
  thread_id text not null references public.dm_threads(thread_id) on delete cascade,
  sender_id uuid not null references auth.users(id) on delete cascade,
  client_msg_id uuid not null unique,
  kind text not null default 'text' check (kind in ('text', 'media_card', 'action')),
  body text not null check (char_length(body) between 1 and 2000),
  media_ref text,
  created_at timestamptz default now()
);
alter table public.dm_messages enable row level security;
create policy "Thread participants read DM messages"
  on public.dm_messages for select to authenticated
  using (exists (
    select 1 from public.dm_threads t
    where t.thread_id = dm_messages.thread_id
      and (t.user1_id = auth.uid() or t.user2_id = auth.uid())
  ));
create policy "Thread participants send DM messages"
  on public.dm_messages for insert to authenticated
  with check (
    sender_id = auth.uid()
    and exists (
      select 1 from public.dm_threads t
      where t.thread_id = dm_messages.thread_id
        and (t.user1_id = auth.uid() or t.user2_id = auth.uid())
    )
  );

create table if not exists public.group_threads (
  group_id text primary key,
  name text not null check (char_length(name) between 1 and 60),
  owner_id uuid not null,
  created_at timestamptz not null default now()
);
alter table public.group_threads enable row level security;

create table if not exists public.group_members (
  group_id text not null references public.group_threads(group_id) on delete cascade,
  user_id uuid not null,
  role text not null default 'member' check (role in ('owner', 'member')),
  joined_at timestamptz not null default now(),
  primary key (group_id, user_id)
);
alter table public.group_members enable row level security;
create policy "Members read their own membership"
  on public.group_members for select to authenticated
  using (user_id = auth.uid());
create policy "Members read their groups"
  on public.group_threads for select to authenticated
  using (exists (
    select 1 from public.group_members m
    where m.group_id = group_threads.group_id and m.user_id = auth.uid()
  ));

create table if not exists public.group_messages (
  id uuid primary key default gen_random_uuid(),
  group_id text not null references public.group_threads(group_id) on delete cascade,
  sender_id uuid not null,
  client_msg_id uuid not null,
  kind text not null default 'text' check (kind in ('text', 'media_card')),
  body text not null check (char_length(body) <= 2000),
  media_ref text,
  created_at timestamptz not null default now(),
  unique (group_id, client_msg_id)
);
alter table public.group_messages enable row level security;

-- v2 shape (so the migration's kind widening drop/add is exercised).
create table if not exists public.social_push_guard (
  id bigserial primary key,
  kind text not null check (kind in ('friend_request', 'dm', 'group')),
  sender_id uuid not null,
  recipient_id uuid not null,
  entity_id text not null,
  request_id bigint,
  status text not null default 'queued' check (status in ('queued', 'failed')),
  created_at timestamptz not null default now()
);

-- ── grants the real platform default-provisions to authenticated/anon ───────
grant usage on schema public to anon, authenticated;
grant all on all tables in schema public to authenticated;
grant all on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;
do $$
begin
  grant select on storage.buckets to authenticated;
  grant all on storage.objects to authenticated;
exception when insufficient_privilege then
  null;  -- platform-owned storage tables already carry their own grants
end $$;

-- ── Phase 4/5 completion additions (2026-12-07 takeover) ────────────────────
-- Faithful DDL for tables the 20261212 migration and tests need, copied from
-- their real migrations: taste_profiles (20261035), devices (20260920),
-- admins + is_admin + admin_audit (20260909).

create table if not exists public.taste_profiles (
  user_id     uuid primary key,
  top_genres  jsonb not null default '[]'::jsonb,
  top_langs   jsonb not null default '[]'::jsonb,
  top_titles  jsonb not null default '[]'::jsonb,
  event_count int not null default 0,
  updated_at  timestamptz not null default now()
);
alter table public.taste_profiles enable row level security;
drop policy if exists taste_profiles_select_own on public.taste_profiles;
create policy taste_profiles_select_own on public.taste_profiles
  for select to authenticated using (user_id = auth.uid());

create table if not exists public.devices (
  device_id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  device_code char(7) not null,
  hwid_hash text not null,
  sid text not null unique,
  platform text not null,
  app_version text not null,
  last_seen_at timestamptz default now(),
  revoked_at timestamptz,
  created_at timestamptz default now(),
  unique(user_id, hwid_hash)
);
alter table public.devices enable row level security;
drop policy if exists "Users own their registered devices" on public.devices;
create policy "Users own their registered devices"
  on public.devices for all
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create table if not exists public.admins (
  user_id uuid primary key,
  created_at timestamptz not null default now()
);
alter table public.admins enable row level security;
drop policy if exists "admins self-read" on public.admins;
create policy "admins self-read" on public.admins
  for select to authenticated using (auth.uid() = user_id);

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$ select exists (select 1 from public.admins where user_id = auth.uid()); $$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

create table if not exists public.admin_audit (
  id uuid primary key default gen_random_uuid(),
  admin_id uuid,
  action text not null,
  target text not null default '',
  detail jsonb not null default '{}',
  created_at timestamptz not null default now()
);
alter table public.admin_audit enable row level security;

grant all on public.taste_profiles, public.devices, public.admins, public.admin_audit
  to authenticated;

-- rate_buckets + take_token (faithful copy of 20260920 §1)
create table if not exists public.rate_buckets (
  key text primary key,
  tokens integer not null,
  last_refill timestamptz not null default now()
);
alter table public.rate_buckets enable row level security;

create or replace function public.take_token(
  p_key text,
  p_capacity integer,
  p_refill_per_min integer
)
returns boolean
language plpgsql
security definer
as $$
declare
  v_now timestamptz := now();
  v_tokens integer;
  v_last_refill timestamptz;
  v_elapsed_sec float;
  v_added integer;
begin
  select tokens, last_refill into v_tokens, v_last_refill
  from public.rate_buckets where key = p_key for update;

  if not found then
    insert into public.rate_buckets(key, tokens, last_refill)
    values (p_key, p_capacity - 1, v_now);
    return true;
  end if;

  v_elapsed_sec := extract(epoch from (v_now - v_last_refill));
  v_added := floor((v_elapsed_sec / 60.0) * p_refill_per_min)::integer;

  if v_added > 0 then
    v_tokens := least(p_capacity, v_tokens + v_added);
    v_last_refill := v_now;
  end if;

  if v_tokens >= 1 then
    update public.rate_buckets
    set tokens = v_tokens - 1, last_refill = v_last_refill
    where key = p_key;
    return true;
  else
    return false;
  end if;
end;
$$;
revoke all on function public.take_token(text, integer, integer) from public;
grant execute on function public.take_token(text, integer, integer) to authenticated;

-- user_reports (faithful copy of 20261001_ban_reports_appeals.sql §2;
-- admin_social_profiles counts open reports against it)
create table if not exists public.user_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null,
  target_id uuid not null,
  reason text not null check (char_length(reason) between 3 and 500),
  context jsonb not null default '{}'::jsonb,
  status text not null default 'open' check (status in ('open','dismissed')),
  handled_by uuid,
  handled_at timestamptz,
  created_at timestamptz not null default now()
);
alter table public.user_reports enable row level security;
drop policy if exists user_reports_insert_own on public.user_reports;
create policy user_reports_insert_own on public.user_reports
  for insert to authenticated with check (reporter_id = auth.uid());
grant all on public.user_reports to authenticated;

-- notification_settings (columns social_push_enqueue reads; faithful subset
-- of the real table — the definer function bypasses RLS anyway)
create table if not exists public.notification_settings (
  user_id uuid primary key,
  off_kinds text[] not null default '{}',
  quiet_enabled boolean not null default false,
  quiet_start_minute int not null default 1320,
  quiet_end_minute int not null default 420,
  tz_offset_minutes int not null default 0,
  hide_message_preview boolean not null default false,
  updated_at timestamptz not null default now()
);
alter table public.notification_settings enable row level security;
grant all on public.notification_settings to authenticated;
