-- ============================================================================
-- Dizzy social + chat 100x — Phase 2 durable truth migration
-- 2026-12-07  branch prism/v2-reskin
--
-- Implements 100x §5 as amended in Phase 0 (see docs/qa/phase-progress.md):
--   * read state (dm_thread_state / group_thread_state) + RPCs
--   * message columns: edited_at, deleted_at, reply_to_id, reply_preview,
--     media_meta; kind widening; tombstone-safe body checks; partial index
--   * reactions (dm_message_reactions / group_message_reactions)
--   * edit/delete guard triggers (15-min edit window, owner tombstone)
--   * storage buckets dm-media / group-media / avatars
--   * social_profiles (incl. Phase 0 `avatar_path` amendment), dm_requests
--   * dm_block_guard + dm_kids_guard + dm_request_guard
--   * social_push_guard kind widening (mention only)
--   * resolve_usernames / search_users: synced avatar coalesce + kids exclusion
--
-- Idempotent (if not exists / drop policy if exists / create or replace).
-- Nothing here drops or rewrites existing data.
--
-- !! DO NOT APPLY TO A LINKED PROJECT WITHOUT EXPLICIT OWNER APPROVAL. !!
-- Testing: run the committed RLS/trigger test file inside a rolled-back
-- transaction against a local/staging database first:
--   supabase/tests/20261210_social_chat_100x_test.sql
-- ============================================================================

begin;

-- ── 0. helpers ──────────────────────────────────────────────────────────────
-- An account is "kids only" when it has at least one local profile and every
-- local profile is a kids profile (D14). Accounts with no profiles are not
-- treated as kids.
create or replace function public.account_is_kids_only(p_uid uuid)
returns boolean
language sql
security definer
set search_path = public
stable
as $function$
  select exists (
    select 1 from public.profiles pr where pr.user_id = p_uid
  ) and not exists (
    select 1 from public.profiles pr
    where pr.user_id = p_uid and coalesce(pr.is_kids, false) = false
  );
$function$;

-- ── 1. read state ───────────────────────────────────────────────────────────
create table if not exists public.dm_thread_state (
  thread_id     text not null references public.dm_threads(thread_id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  last_read_at  timestamptz,
  muted_until   timestamptz,
  pinned        boolean not null default false,
  archived      boolean not null default false,
  primary key (thread_id, user_id)
);

create table if not exists public.group_thread_state (
  group_id      text not null references public.group_threads(group_id) on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  last_read_at  timestamptz,
  muted_until   timestamptz,
  primary key (group_id, user_id)
);

alter table public.dm_thread_state    enable row level security;
alter table public.group_thread_state enable row level security;

drop policy if exists "dm_thread_state own" on public.dm_thread_state;
create policy "dm_thread_state own"
  on public.dm_thread_state for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

drop policy if exists "group_thread_state own" on public.group_thread_state;
create policy "group_thread_state own"
  on public.group_thread_state for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- Mark-read RPCs: monotonic (never move last_read_at backwards).
create or replace function public.dm_mark_read(p_thread_id text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (
    select 1 from public.dm_threads t
    where t.thread_id = p_thread_id
      and (t.user1_id = v_uid or t.user2_id = v_uid)
  ) then
    raise exception 'not a participant';
  end if;

  insert into public.dm_thread_state (thread_id, user_id, last_read_at)
  values (p_thread_id, v_uid, now())
  on conflict (thread_id, user_id) do update
    set last_read_at = greatest(
      coalesce(public.dm_thread_state.last_read_at, to_timestamp(0)),
      excluded.last_read_at
    );

  return jsonb_build_object('ok', true);
end;
$function$;

create or replace function public.group_mark_read(p_group_id text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (
    select 1 from public.group_members m
    where m.group_id = p_group_id and m.user_id = v_uid
  ) then
    raise exception 'not a member';
  end if;

  insert into public.group_thread_state (group_id, user_id, last_read_at)
  values (p_group_id, v_uid, now())
  on conflict (group_id, user_id) do update
    set last_read_at = greatest(
      coalesce(public.group_thread_state.last_read_at, to_timestamp(0)),
      excluded.last_read_at
    );

  return jsonb_build_object('ok', true);
end;
$function$;

-- Participant-scoped read receipts (cold start "Seen").
create or replace function public.dm_thread_receipts(p_thread_id text)
returns table(user_id uuid, last_read_at timestamptz)
language plpgsql
security definer
set search_path = public
stable
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  if not exists (
    select 1 from public.dm_threads t
    where t.thread_id = p_thread_id
      and (t.user1_id = v_uid or t.user2_id = v_uid)
  ) then
    raise exception 'not a participant';
  end if;

  return query
  select s.user_id, s.last_read_at
  from public.dm_thread_state s
  where s.thread_id = p_thread_id;
end;
$function$;

-- One-RPC unread summary for the hub (server truth replaces the local scan).
create or replace function public.social_unread_summary()
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $function$
declare
  v_uid uuid := auth.uid();
  v_dm jsonb;
  v_group jsonb;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  select coalesce(jsonb_agg(payload), '[]'::jsonb) into v_dm
  from (
    select jsonb_build_object(
      'thread_id', t.thread_id,
      'unread', (
        select count(*) from public.dm_messages m
        where m.thread_id = t.thread_id
          and m.sender_id <> v_uid
          and m.deleted_at is null
          and m.created_at > coalesce(s.last_read_at, to_timestamp(0))
      ),
      'last_read_at', s.last_read_at,
      'muted_until', s.muted_until
    ) as payload
    from public.dm_threads t
    left join public.dm_thread_state s
      on s.thread_id = t.thread_id and s.user_id = v_uid
    where t.user1_id = v_uid or t.user2_id = v_uid
  ) d;

  select coalesce(jsonb_agg(payload), '[]'::jsonb) into v_group
  from (
    select jsonb_build_object(
      'group_id', g.group_id,
      'unread', (
        select count(*) from public.group_messages m
        where m.group_id = g.group_id
          and m.sender_id <> v_uid
          and m.deleted_at is null
          and m.created_at > coalesce(s.last_read_at, to_timestamp(0))
      ),
      'last_read_at', s.last_read_at,
      'muted_until', s.muted_until
    ) as payload
    from public.group_members mem
    join public.group_threads g on g.group_id = mem.group_id
    left join public.group_thread_state s
      on s.group_id = g.group_id and s.user_id = v_uid
    where mem.user_id = v_uid
  ) gr;

  return jsonb_build_object('dm', v_dm, 'group', v_group);
end;
$function$;

-- ── 2. message columns, kind widening, tombstone-safe body ──────────────────
alter table public.dm_messages
  add column if not exists edited_at     timestamptz,
  add column if not exists deleted_at    timestamptz,
  add column if not exists reply_to_id   uuid references public.dm_messages(id) on delete set null,
  add column if not exists reply_preview text,
  add column if not exists media_meta    jsonb;

alter table public.group_messages
  add column if not exists edited_at     timestamptz,
  add column if not exists deleted_at    timestamptz,
  add column if not exists reply_to_id   uuid references public.group_messages(id) on delete set null,
  add column if not exists reply_preview text,
  add column if not exists media_meta    jsonb;

-- Kind widening (confirmed constraint names from the base schema).
alter table public.dm_messages
  drop constraint if exists dm_messages_kind_check;
alter table public.dm_messages
  add constraint dm_messages_kind_check
    check (kind in ('text','media_card','action','image','gif','voice'));

alter table public.group_messages
  drop constraint if exists group_messages_kind_check;
alter table public.group_messages
  add constraint group_messages_kind_check
    check (kind in ('text','media_card','image','gif','voice'));

-- Tombstone-safe body: a deleted row may be empty, a live row may not.
alter table public.dm_messages
  alter column body drop not null,
  drop constraint if exists dm_messages_body_check;
alter table public.dm_messages
  add constraint dm_messages_body_check
    check (deleted_at is not null or char_length(body) between 1 and 2000);

alter table public.group_messages
  alter column body drop not null,
  drop constraint if exists group_messages_body_check;
alter table public.group_messages
  add constraint group_messages_body_check
    check (deleted_at is not null or char_length(body) <= 2000);

create index if not exists idx_dm_messages_live
  on public.dm_messages (thread_id, created_at desc)
  where deleted_at is null;

-- ── 3. reactions ────────────────────────────────────────────────────────────
create table if not exists public.dm_message_reactions (
  message_id uuid not null references public.dm_messages(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  emoji      text not null check (char_length(emoji) between 1 and 8),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, emoji)
);

create table if not exists public.group_message_reactions (
  message_id uuid not null references public.group_messages(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  emoji      text not null check (char_length(emoji) between 1 and 8),
  created_at timestamptz not null default now(),
  primary key (message_id, user_id, emoji)
);

alter table public.dm_message_reactions    enable row level security;
alter table public.group_message_reactions enable row level security;

-- DM reactions: participants read; only the owner inserts/deletes their own.
drop policy if exists "dm reactions read" on public.dm_message_reactions;
create policy "dm reactions read"
  on public.dm_message_reactions for select
  to authenticated
  using (
    exists (
      select 1 from public.dm_messages m
      join public.dm_threads t on t.thread_id = m.thread_id
      where m.id = dm_message_reactions.message_id
        and (t.user1_id = auth.uid() or t.user2_id = auth.uid())
    )
  );

drop policy if exists "dm reactions write" on public.dm_message_reactions;
create policy "dm reactions write"
  on public.dm_message_reactions for insert
  to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.dm_messages m
      join public.dm_threads t on t.thread_id = m.thread_id
      where m.id = dm_message_reactions.message_id
        and (t.user1_id = auth.uid() or t.user2_id = auth.uid())
    )
  );

drop policy if exists "dm reactions delete" on public.dm_message_reactions;
create policy "dm reactions delete"
  on public.dm_message_reactions for delete
  to authenticated
  using (user_id = auth.uid());

-- Group reactions: members read; only the owner inserts/deletes their own.
drop policy if exists "group reactions read" on public.group_message_reactions;
create policy "group reactions read"
  on public.group_message_reactions for select
  to authenticated
  using (
    exists (
      select 1 from public.group_messages m
      join public.group_members mem on mem.group_id = m.group_id
      where m.id = group_message_reactions.message_id
        and mem.user_id = auth.uid()
    )
  );

drop policy if exists "group reactions write" on public.group_message_reactions;
create policy "group reactions write"
  on public.group_message_reactions for insert
  to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1 from public.group_messages m
      join public.group_members mem on mem.group_id = m.group_id
      where m.id = group_message_reactions.message_id
        and mem.user_id = auth.uid()
    )
  );

drop policy if exists "group reactions delete" on public.group_message_reactions;
create policy "group reactions delete"
  on public.group_message_reactions for delete
  to authenticated
  using (user_id = auth.uid());

-- ── 4. edit / delete policy + guard triggers ────────────────────────────────
drop policy if exists "dm messages sender update" on public.dm_messages;
create policy "dm messages sender update"
  on public.dm_messages for update
  to authenticated
  using (sender_id = auth.uid())
  with check (sender_id = auth.uid());

drop policy if exists "group messages sender update" on public.group_messages;
create policy "group messages sender update"
  on public.group_messages for update
  to authenticated
  using (sender_id = auth.uid())
  with check (sender_id = auth.uid());

create or replace function public.dm_message_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
begin
  if new.thread_id is distinct from old.thread_id
     or new.sender_id is distinct from old.sender_id
     or new.client_msg_id is distinct from old.client_msg_id then
    raise exception 'immutable message fields';
  end if;

  -- Tombstone: scrub the content so the text is gone from the row.
  if new.deleted_at is not null and old.deleted_at is null then
    new.body := null;
    new.media_ref := null;
    new.media_meta := null;
    new.reply_preview := null;
  end if;

  -- Body edits: sender only, within 15 minutes, never on a tombstone.
  if new.body is distinct from old.body then
    if old.deleted_at is not null then
      raise exception 'cannot edit a deleted message';
    end if;
    if new.sender_id <> auth.uid() then
      raise exception 'only the sender may edit';
    end if;
    if now() - old.created_at > interval '15 minutes' then
      raise exception 'edit window closed';
    end if;
    new.edited_at := now();
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_dm_message_guard on public.dm_messages;
create trigger trg_dm_message_guard before update on public.dm_messages
  for each row execute function public.dm_message_guard();

create or replace function public.group_message_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_is_owner boolean;
begin
  if new.group_id is distinct from old.group_id
     or new.sender_id is distinct from old.sender_id
     or new.client_msg_id is distinct from old.client_msg_id then
    raise exception 'immutable message fields';
  end if;

  select exists (
    select 1 from public.group_members m
    where m.group_id = old.group_id
      and m.user_id = auth.uid()
      and m.role = 'owner'
  ) into v_is_owner;

  -- Tombstone: the sender, or a group owner moderating any message.
  if new.deleted_at is not null and old.deleted_at is null then
    if old.sender_id <> auth.uid() and not v_is_owner then
      raise exception 'only the sender or owner may delete';
    end if;
    new.body := null;
    new.media_ref := null;
    new.media_meta := null;
    new.reply_preview := null;
  end if;

  if new.body is distinct from old.body then
    if old.deleted_at is not null then
      raise exception 'cannot edit a deleted message';
    end if;
    if old.sender_id <> auth.uid() then
      raise exception 'only the sender may edit';
    end if;
    if now() - old.created_at > interval '15 minutes' then
      raise exception 'edit window closed';
    end if;
    new.edited_at := now();
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_group_message_guard on public.group_messages;
create trigger trg_group_message_guard before update on public.group_messages
  for each row execute function public.group_message_guard();

-- ── 5. storage (private buckets; signed URLs only) ──────────────────────────
insert into storage.buckets (id, name, public)
values ('dm-media','dm-media', false),
       ('group-media','group-media', false),
       ('avatars','avatars', false)
on conflict (id) do nothing;

-- DM media: callers may write only into a thread they belong to.
drop policy if exists "dm media insert" on storage.objects;
create policy "dm media insert"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'dm-media'
    and exists (
      select 1 from public.dm_threads t
      where t.thread_id = (storage.foldername(name))[1]
        and (t.user1_id = auth.uid() or t.user2_id = auth.uid())
    )
  );

drop policy if exists "dm media read" on storage.objects;
create policy "dm media read"
  on storage.objects for select
  to authenticated
  using (
    bucket_id = 'dm-media'
    and exists (
      select 1 from public.dm_threads t
      where t.thread_id = (storage.foldername(name))[1]
        and (t.user1_id = auth.uid() or t.user2_id = auth.uid())
    )
  );

-- Group media: members only.
drop policy if exists "group media insert" on storage.objects;
create policy "group media insert"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'group-media'
    and exists (
      select 1 from public.group_members m
      where m.group_id = (storage.foldername(name))[1]
        and m.user_id = auth.uid()
    )
  );

drop policy if exists "group media read" on storage.objects;
create policy "group media read"
  on storage.objects for select
  to authenticated
  using (
    bucket_id = 'group-media'
    and exists (
      select 1 from public.group_members m
      where m.group_id = (storage.foldername(name))[1]
        and m.user_id = auth.uid()
    )
  );

-- Avatars: owner-only prefix <user_id>/...
drop policy if exists "avatars own write" on storage.objects;
create policy "avatars own write"
  on storage.objects for all
  to authenticated
  using (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = auth.uid()::text
  )
  with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = auth.uid()::text
  );

-- ── 6. social profile, requests, kids flag ──────────────────────────────────
create table if not exists public.social_profiles (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  display_name  text check (display_name is null or char_length(display_name) between 1 and 40),
  bio           text check (bio is null or char_length(bio) <= 150),
  link          text check (link is null or char_length(link) <= 200),
  banner_path   text,
  avatar_path   text,          -- Phase 0 amendment: cross-device profile photo
  is_kids       boolean not null default false,
  show_presence boolean not null default true,
  taste_public  boolean not null default false,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

alter table public.social_profiles enable row level security;

drop policy if exists "social_profiles own" on public.social_profiles;
create policy "social_profiles own"
  on public.social_profiles for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- Keep is_kids in sync when a user's local profiles change (D14).
create or replace function public.sync_social_profile_kids()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := coalesce(new.user_id, old.user_id);
  v_kids boolean;
begin
  select public.account_is_kids_only(v_uid) into v_kids;
  insert into public.social_profiles (user_id, is_kids)
  values (v_uid, v_kids)
  on conflict (user_id) do update set is_kids = excluded.is_kids, updated_at = now();
  return null;
end;
$function$;

drop trigger if exists trg_sync_social_profile_kids on public.profiles;
create trigger trg_sync_social_profile_kids
  after insert or update of is_kids or delete on public.profiles
  for each row execute function public.sync_social_profile_kids();

-- Peer read of a social profile goes through one security-definer RPC.
create or replace function public.social_profile_get(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
stable
as $function$
declare
  v_uid uuid := auth.uid();
  v_sp public.social_profiles;
  v_friends integer;
  v_mutual integer;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  select * into v_sp from public.social_profiles where user_id = p_user_id;
  -- Kids-only accounts have no public social identity (D14).
  if found and v_sp.is_kids then
    return null;
  end if;

  select count(*) into v_friends
  from public.friendships f
  where f.status = 'accepted'
    and (f.requester_id = p_user_id or f.addressee_id = p_user_id);

  select count(*) into v_mutual
  from public.friendships a
  join public.friendships b
    on (
      (b.requester_id = a.requester_id and b.addressee_id = a.addressee_id)
      or (b.requester_id = a.addressee_id and b.addressee_id = a.requester_id)
    )
  where a.status = 'accepted'
    and b.status = 'accepted'
    and (a.requester_id = v_uid or a.addressee_id = v_uid)
    and (b.requester_id = p_user_id or b.addressee_id = p_user_id);

  return jsonb_build_object(
    'user_id', p_user_id,
    'display_name', v_sp.display_name,
    'bio', v_sp.bio,
    'link', v_sp.link,
    'banner_path', v_sp.banner_path,
    'avatar_path', v_sp.avatar_path,
    'show_presence', coalesce(v_sp.show_presence, true),
    'taste_public', coalesce(v_sp.taste_public, false),
    'friends', v_friends,
    'mutual', greatest(v_mutual, 0)
  );
end;
$function$;

create table if not exists public.dm_requests (
  thread_id    text primary key references public.dm_threads(thread_id) on delete cascade,
  requester_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  state        text not null default 'pending'
               check (state in ('pending','accepted','deleted','blocked')),
  created_at   timestamptz not null default now()
);

alter table public.dm_requests enable row level security;

drop policy if exists "dm_requests participants read" on public.dm_requests;
create policy "dm_requests participants read"
  on public.dm_requests for select
  to authenticated
  using (requester_id = auth.uid() or recipient_id = auth.uid());

-- Recipients may accept/delete; requesters may not rewrite state.
drop policy if exists "dm_requests recipient update" on public.dm_requests;
create policy "dm_requests recipient update"
  on public.dm_requests for update
  to authenticated
  using (recipient_id = auth.uid())
  with check (recipient_id = auth.uid());

-- ── 7. block + kids + request guards (trigger order matters) ────────────────
create or replace function public.dm_block_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
begin
  if exists (
    select 1
    from public.dm_threads t
    join public.friendships f
      on f.requester_id in (t.user1_id, t.user2_id)
     and f.addressee_id in (t.user1_id, t.user2_id)
     and f.requester_id <> f.addressee_id
    where t.thread_id = new.thread_id
      and f.status = 'blocked'
  ) then
    raise exception 'blocked';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_dm_block_guard on public.dm_messages;
create trigger trg_dm_block_guard before insert on public.dm_messages
  for each row execute function public.dm_block_guard();

create or replace function public.dm_kids_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_thread public.dm_threads;
begin
  select * into v_thread from public.dm_threads where thread_id = new.thread_id;
  if found and (
       public.account_is_kids_only(v_thread.user1_id)
    or public.account_is_kids_only(v_thread.user2_id)
  ) then
    raise exception 'kids accounts cannot use direct messages';
  end if;
  return new;
end;
$function$;

drop trigger if exists trg_dm_kids_guard on public.dm_messages;
create trigger trg_dm_kids_guard before insert on public.dm_messages
  for each row execute function public.dm_kids_guard();

create or replace function public.dm_request_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_recipient uuid;
  v_accepted boolean;
begin
  select case when t.user1_id = new.sender_id then t.user2_id else t.user1_id end
    into v_recipient
  from public.dm_threads t
  where t.thread_id = new.thread_id;

  if v_recipient is null or v_recipient = new.sender_id then
    return new;
  end if;

  select exists (
    select 1 from public.friendships f
    where f.status = 'accepted'
      and (
        (f.requester_id = new.sender_id and f.addressee_id = v_recipient)
        or (f.requester_id = v_recipient and f.addressee_id = new.sender_id)
      )
  ) into v_accepted;

  if not v_accepted then
    insert into public.dm_requests (thread_id, requester_id, recipient_id, state)
    values (new.thread_id, new.sender_id, v_recipient, 'pending')
    on conflict (thread_id) do nothing;
  end if;

  return new;
end;
$function$;

drop trigger if exists trg_dm_request_guard on public.dm_messages;
create trigger trg_dm_request_guard before insert on public.dm_messages
  for each row execute function public.dm_request_guard();

-- ── 8. push guard kind widening (mention only; reactions get no push) ───────
alter table public.social_push_guard
  drop constraint if exists social_push_guard_kind_check;
alter table public.social_push_guard
  add constraint social_push_guard_kind_check
    check (kind in ('friend_request','dm','group','mention'));

-- ── 9. resolve_usernames / search_users (avatar coalesce + kids exclusion) ──
create or replace function public.resolve_usernames(
  p_uids uuid[]
)
returns table(uid uuid, username text, display_name text, avatar_url text)
language sql
security definer
set search_path = public
stable
as $function$
  select u.user_id,
         u.username,
         coalesce(nullif(sp.display_name, ''), p.name, ''),
         coalesce(nullif(sp.avatar_path, ''), p.avatar)
  from unnest(
         coalesce(p_uids, '{}'::uuid[])
       ) as wanted(uid)
  join public.usernames u
    on u.user_id = wanted.uid
  left join lateral (
    select pr.name, pr.avatar
    from public.profiles pr
    where pr.user_id = u.user_id
    order by pr.updated_at desc nulls last, pr.profile_id desc
    limit 1
  ) p on true
  left join public.social_profiles sp
    on sp.user_id = u.user_id
  where wanted.uid <> auth.uid()
    and coalesce(sp.is_kids, false) = false
  limit 50;
$function$;

revoke all on function public.resolve_usernames(uuid[]) from public;
revoke all on function public.resolve_usernames(uuid[]) from anon;
grant execute on function public.resolve_usernames(uuid[]) to authenticated;

create or replace function public.search_users(
  p_query text,
  p_limit integer default 10
)
returns table(user_id uuid, username text, display_name text, avatar_url text)
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_clean text := lower(trim(coalesce(p_query, '')));
  v_handle text;
begin
  v_handle := lower(trim(regexp_replace(v_clean, '^@', '')));
  if length(v_handle) < 2 then
    return;
  end if;

  return query
  select u.user_id,
         u.username,
         coalesce(nullif(sp.display_name, ''), p.name, ''),
         coalesce(nullif(sp.avatar_path, ''), p.avatar)
  from public.usernames u
  left join lateral (
    select pr.name, pr.avatar
    from public.profiles pr
    where pr.user_id = u.user_id
    order by pr.updated_at desc nulls last, pr.profile_id desc
    limit 1
  ) p on true
  left join public.social_profiles sp
    on sp.user_id = u.user_id
  where u.user_id <> auth.uid()
    and coalesce(sp.is_kids, false) = false   -- D14: kids are unsearchable
    and (
      u.username_lower like v_handle || '%'
      or (length(v_handle) >= 3 and u.username_lower like '%' || v_handle || '%')
      or u.username_lower % v_handle
    )
  order by
    case
      when u.username_lower = v_handle then 0
      when u.username_lower like v_handle || '%' then 1
      when u.username_lower like '%' || v_handle || '%' then 2
      else 3
    end,
    similarity(u.username_lower, v_handle) desc,
    u.username_lower asc,
    u.user_id asc
  limit least(greatest(coalesce(p_limit, 10), 1), 20);
end;
$function$;

revoke all on function public.search_users(text, integer) from public;
grant execute on function public.search_users(text, integer) to authenticated;

-- ── 10. realtime publication for the new durable tables ─────────────────────
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public'
      and tablename = 'dm_message_reactions'
  ) then
    alter publication supabase_realtime add table public.dm_message_reactions;
  end if;
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public'
      and tablename = 'group_message_reactions'
  ) then
    alter publication supabase_realtime add table public.group_message_reactions;
  end if;
end
$$;

commit;
