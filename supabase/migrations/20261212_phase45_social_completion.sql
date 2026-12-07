-- Phase 4/5 completion (handoff-till-phase5): group ownership transfer,
-- taste/friend discovery, throttled send RPCs, peer last-seen, pinned titles.
--
-- Depends on 20261210_social_chat_100x. Everything here is additive or a
-- create-or-replace of a 20261210 function. Rollback:
-- 20261212_phase45_social_completion_rollback.sql. NOT YET APPLIED to the
-- linked project — owner gate. Never run via db push --include-all blindly;
-- apply in filename order like every other migration.

-- ── 1. pinned titles on social profiles ─────────────────────────────────────
alter table public.social_profiles
  add column if not exists pinned_titles jsonb not null default '[]'::jsonb;

-- social_profile_get upgrade: pinned titles + opt-in taste block.
-- (Previous definition: 20261210. Kids still return null.)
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
  v_taste public.taste_profiles;
  v_friends integer;
  v_mutual integer;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  select * into v_sp from public.social_profiles where user_id = p_user_id;
  if found and v_sp.is_kids then
    return null;
  end if;

  select * into v_taste from public.taste_profiles where user_id = p_user_id;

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
    'pinned_titles', coalesce(v_sp.pinned_titles, '[]'::jsonb),
    'show_presence', coalesce(v_sp.show_presence, true),
    'taste_public', coalesce(v_sp.taste_public, false),
    'taste', case
      when coalesce(v_sp.taste_public, false) then jsonb_build_object(
        'genres', coalesce(v_taste.top_genres, '[]'::jsonb),
        'langs', coalesce(v_taste.top_langs, '[]'::jsonb),
        'titles', coalesce(v_taste.top_titles, '[]'::jsonb),
        'events', coalesce(v_taste.event_count, 0)
      )
      else null
    end,
    'friends', v_friends,
    'mutual', greatest(v_mutual, 0)
  );
end;
$function$;

revoke all on function public.social_profile_get(uuid) from public;
grant execute on function public.social_profile_get(uuid) to authenticated;

-- ── 2. peer last-seen (foreground presence's background truth) ─────────────
-- devices is owner-only RLS, so peers read through this definer RPC: the
-- newest heartbeat instant only, nothing else about the device. Consent OFF
-- simply stops beats, so the value ages — the designed degradation (D9).
create or replace function public.peer_last_seen(p_uid uuid)
returns timestamptz
language sql
security definer
set search_path = public
stable
as $function$
  select max(d.last_seen_at)
  from public.devices d
  where d.user_id = p_uid
    and d.revoked_at is null;
$function$;

revoke all on function public.peer_last_seen(uuid) from public;
grant execute on function public.peer_last_seen(uuid) to authenticated;

-- ── 3. group ownership transfer ─────────────────────────────────────────────
-- Rename/kick need no RPC: existing policies already allow owner update of
-- group_threads (name) and owner delete on group_members. The update
-- policy's WITH CHECK (owner_id = auth.uid()) blocks setting a new owner,
-- hence this definer RPC. Role swap is atomic with the owner change.
create or replace function public.group_transfer_ownership(
  p_group_id text,
  p_new_owner uuid
)
returns void
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_owner uuid;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  select owner_id into v_owner
  from public.group_threads
  where group_id = p_group_id;

  if v_owner is null then raise exception 'group_not_found'; end if;
  if v_owner <> v_uid then raise exception 'not_group_owner'; end if;
  if p_new_owner = v_uid then raise exception 'already_owner'; end if;

  if not exists (
    select 1 from public.group_members
    where group_id = p_group_id and user_id = p_new_owner
  ) then
    raise exception 'target_not_member';
  end if;

  update public.group_members
  set role = 'member'
  where group_id = p_group_id and user_id = v_uid;

  update public.group_members
  set role = 'owner'
  where group_id = p_group_id and user_id = p_new_owner;

  update public.group_threads
  set owner_id = p_new_owner
  where group_id = p_group_id;
end;
$function$;

revoke all on function public.group_transfer_ownership(text, uuid) from public;
grant execute on function public.group_transfer_ownership(text, uuid) to authenticated;

-- ── 4. discovery: people with your taste ────────────────────────────────────
create or replace function public.discover_taste_peers(p_limit integer default 10)
returns table(
  user_id uuid,
  username text,
  display_name text,
  avatar_path text,
  shared_genres integer,
  shared_langs integer
)
language plpgsql
security definer
set search_path = public
stable
as $function$
declare
  v_uid uuid := auth.uid();
  v_genres jsonb;
  v_langs jsonb;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  select coalesce(t.top_genres, '[]'::jsonb), coalesce(t.top_langs, '[]'::jsonb)
  into v_genres, v_langs
  from public.taste_profiles t
  where t.user_id = v_uid;

  if not found then return; end if;

  return query
  select
    u.user_id,
    u.username,
    coalesce(sp.display_name, ''),
    sp.avatar_path,
    (
      select count(*)::integer
      from jsonb_array_elements_text(coalesce(v_genres, '[]'::jsonb)) g
      where exists (
        select 1 from jsonb_array_elements_text(coalesce(tp.top_genres, '[]'::jsonb)) pg
        where pg = g
      )
    ) as shared_genres,
    (
      select count(*)::integer
      from jsonb_array_elements_text(coalesce(v_langs, '[]'::jsonb)) l
      where exists (
        select 1 from jsonb_array_elements_text(coalesce(tp.top_langs, '[]'::jsonb)) pl
        where pl = l
      )
    ) as shared_langs
  from public.taste_profiles tp
  join public.social_profiles sp
    on sp.user_id = tp.user_id and sp.taste_public and not sp.is_kids
  join public.usernames u on u.user_id = tp.user_id
  where tp.user_id <> v_uid
    and coalesce(tp.event_count, 0) > 0
    and not exists (
      select 1 from public.friendships f
      where f.status = 'accepted'
        and ((f.requester_id = v_uid and f.addressee_id = tp.user_id)
          or (f.requester_id = tp.user_id and f.addressee_id = v_uid))
    )
    and not exists (
      select 1 from public.friendships f
      where f.status = 'blocked'
        and ((f.requester_id = v_uid and f.addressee_id = tp.user_id)
          or (f.requester_id = tp.user_id and f.addressee_id = v_uid))
    )
  order by shared_genres desc, shared_langs desc, tp.event_count desc
  limit greatest(coalesce(p_limit, 10), 0);
end;
$function$;

revoke all on function public.discover_taste_peers(integer) from public;
grant execute on function public.discover_taste_peers(integer) to authenticated;

-- ── 5. discovery: friends of friends ────────────────────────────────────────
create or replace function public.discover_friends_of_friends(p_limit integer default 10)
returns table(
  user_id uuid,
  username text,
  display_name text,
  avatar_path text,
  mutual_count integer
)
language plpgsql
security definer
set search_path = public
stable
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  return query
  with mine as (
    select case when requester_id = v_uid then addressee_id else requester_id end as fid
    from public.friendships
    where status = 'accepted' and (requester_id = v_uid or addressee_id = v_uid)
  ),
  hops as (
    select
      case when f.requester_id = m.fid then f.addressee_id else f.requester_id end as candidate,
      m.fid as via
    from mine m
    join public.friendships f
      on f.status = 'accepted'
      and (f.requester_id = m.fid or f.addressee_id = m.fid)
  )
  select
    u.user_id,
    u.username,
    coalesce(sp.display_name, ''),
    sp.avatar_path,
    count(distinct h.via)::integer as mutual_count
  from hops h
  join public.usernames u on u.user_id = h.candidate
  left join public.social_profiles sp on sp.user_id = h.candidate
  where h.candidate <> v_uid
    and not exists (select 1 from mine m2 where m2.fid = h.candidate)
    and not exists (
      select 1 from public.friendships f
      where f.status = 'blocked'
        and ((f.requester_id = v_uid and f.addressee_id = h.candidate)
          or (f.requester_id = h.candidate and f.addressee_id = v_uid))
    )
    and not coalesce(sp.is_kids, false)
  group by u.user_id, u.username, sp.display_name, sp.avatar_path
  order by mutual_count desc, u.username asc
  limit greatest(coalesce(p_limit, 10), 0);
end;
$function$;

revoke all on function public.discover_friends_of_friends(integer) from public;
grant execute on function public.discover_friends_of_friends(integer) to authenticated;

-- ── 6. throttled sends (take_token is revoked from authenticated) ──────────
-- The client insert path stays as the old-schema fallback. These RPCs prove
-- participation, spend one token (30/min per user per surface), then insert;
-- the Phase 2 block/kids/request guards are table triggers, so they fire
-- here exactly as on direct inserts.
create or replace function public.send_dm_message(
  p_thread_id text,
  p_client_msg_id uuid,
  p_kind text,
  p_body text,
  p_media_ref text default null,
  p_reply_to_id uuid default null,
  p_reply_preview text default null,
  p_media_meta jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_id uuid;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  if not exists (
    select 1 from public.dm_threads t
    where t.thread_id = p_thread_id
      and (t.user1_id = v_uid or t.user2_id = v_uid)
  ) then
    raise exception 'not_participant';
  end if;

  select id into v_id from public.dm_messages where client_msg_id = p_client_msg_id;
  if found then return v_id; end if;

  if not public.take_token('dm:' || v_uid::text, 30, 30) then
    raise exception 'rate_limited';
  end if;

  insert into public.dm_messages (thread_id, sender_id, client_msg_id, kind, body, media_ref, reply_to_id, reply_preview, media_meta)
  values (p_thread_id, v_uid, p_client_msg_id, coalesce(nullif(p_kind, ''), 'text'), p_body, p_media_ref, p_reply_to_id, p_reply_preview, p_media_meta)
  returning id into v_id;
  return v_id;
end;
$function$;

revoke all on function public.send_dm_message(text, uuid, text, text, text, uuid, text, jsonb) from public;
grant execute on function public.send_dm_message(text, uuid, text, text, text, uuid, text, jsonb) to authenticated;

create or replace function public.send_group_message(
  p_group_id text,
  p_client_msg_id uuid,
  p_kind text,
  p_body text,
  p_media_ref text default null,
  p_reply_to_id uuid default null,
  p_reply_preview text default null,
  p_media_meta jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_uid uuid := auth.uid();
  v_id uuid;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;

  if not exists (
    select 1 from public.group_members m
    where m.group_id = p_group_id and m.user_id = v_uid
  ) then
    raise exception 'not_member';
  end if;

  select id into v_id from public.group_messages
  where group_id = p_group_id and client_msg_id = p_client_msg_id;
  if found then return v_id; end if;

  if not public.take_token('group:' || v_uid::text, 30, 30) then
    raise exception 'rate_limited';
  end if;

  insert into public.group_messages (group_id, sender_id, client_msg_id, kind, body, media_ref, reply_to_id, reply_preview, media_meta)
  values (p_group_id, v_uid, p_client_msg_id, coalesce(nullif(p_kind, ''), 'text'), p_body, p_media_ref, p_reply_to_id, p_reply_preview, p_media_meta)
  returning id into v_id;
  return v_id;
end;
$function$;

revoke all on function public.send_group_message(text, uuid, text, text, text, uuid, text, jsonb) from public;
grant execute on function public.send_group_message(text, uuid, text, text, text, uuid, text, jsonb) to authenticated;
