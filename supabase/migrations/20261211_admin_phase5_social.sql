-- Phase 5 (handoff-till-phase5.md): admin surfaces for the social layer.
--
-- The dashboard signs in with the anon key and reads through security-definer
-- RPCs (RLS denies it every table). Phase 2/3 added dm_requests,
-- social_profiles and social_push_guard with participant-only/deny-all
-- policies, so moderation needs its own admin-only readers and one audited
-- writer. Nothing here grants table access; every function re-checks
-- is_admin() and writes admin_audit.

-- ── message requests ───────────────────────────────────────────────────────
create or replace function public.admin_dm_requests(
  p_limit integer default 100,
  p_state text default 'pending'
)
returns table(
  thread_id text,
  requester_id uuid,
  recipient_id uuid,
  requester_handle text,
  recipient_handle text,
  requester_name text,
  recipient_name text,
  state text,
  created_at timestamptz,
  message_count bigint,
  last_body text,
  last_at timestamptz
)
language plpgsql
security definer
set search_path = public
stable
as $function$
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  return query
  select
    r.thread_id,
    r.requester_id,
    r.recipient_id,
    ru.username,
    cu.username,
    rp.display_name,
    cp.display_name,
    r.state,
    r.created_at,
    (select count(*) from public.dm_messages m where m.thread_id = r.thread_id),
    (select left(m.body, 140) from public.dm_messages m
      where m.thread_id = r.thread_id
      order by m.created_at desc limit 1),
    (select m.created_at from public.dm_messages m
      where m.thread_id = r.thread_id
      order by m.created_at desc limit 1)
  from public.dm_requests r
  left join public.usernames ru on ru.user_id = r.requester_id
  left join public.usernames cu on cu.user_id = r.recipient_id
  left join public.social_profiles rp on rp.user_id = r.requester_id
  left join public.social_profiles cp on cp.user_id = r.recipient_id
  where coalesce(p_state, 'pending') in ('', 'all')
     or r.state = p_state
  order by r.created_at desc
  limit least(greatest(coalesce(p_limit, 100), 1), 500);
end;
$function$;

revoke all on function public.admin_dm_requests(integer, text) from public;
grant execute on function public.admin_dm_requests(integer, text) to authenticated;

-- Accept behaves like the recipient tapping Accept (state -> accepted);
-- delete is the moderation action (state -> deleted, thread stays for audit).
create or replace function public.admin_dm_request_decide(
  p_thread_id text,
  p_action text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_admin uuid := auth.uid();
  v_from text;
  v_to text;
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  if p_action not in ('accept', 'delete') then
    raise exception 'unknown action %', p_action;
  end if;
  v_to := case p_action when 'accept' then 'accepted' else 'deleted' end;
  select state into v_from
    from public.dm_requests
    where thread_id = p_thread_id
    for update;
  if not found then raise exception 'request not found'; end if;
  update public.dm_requests set state = v_to where thread_id = p_thread_id;
  insert into public.admin_audit (admin_id, action, target, detail)
  values (
    v_admin,
    'dm_request_' || p_action,
    p_thread_id,
    jsonb_build_object('from', v_from, 'to', v_to)
  );
  return jsonb_build_object('ok', true, 'state', v_to);
end;
$function$;

revoke all on function public.admin_dm_request_decide(text, text) from public;
grant execute on function public.admin_dm_request_decide(text, text) to authenticated;

-- ── social profiles ────────────────────────────────────────────────────────
create or replace function public.admin_social_profiles(
  p_limit integer default 100,
  p_search text default ''
)
returns table(
  user_id uuid,
  username text,
  display_name text,
  bio text,
  link text,
  avatar_path text,
  is_kids boolean,
  show_presence boolean,
  taste_public boolean,
  updated_at timestamptz,
  open_reports bigint
)
language plpgsql
security definer
set search_path = public
stable
as $function$
declare
  v_q text := trim(coalesce(p_search, ''));
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  return query
  select
    sp.user_id,
    u.username,
    sp.display_name,
    sp.bio,
    sp.link,
    sp.avatar_path,
    sp.is_kids,
    sp.show_presence,
    sp.taste_public,
    sp.updated_at,
    (select count(*) from public.user_reports ur
      where ur.target_id = sp.user_id and ur.status = 'open')
  from public.social_profiles sp
  left join public.usernames u on u.user_id = sp.user_id
  where v_q = ''
     or u.username ilike '%' || v_q || '%'
     or sp.display_name ilike '%' || v_q || '%'
     or sp.user_id::text = v_q
  order by sp.updated_at desc
  limit least(greatest(coalesce(p_limit, 100), 1), 500);
end;
$function$;

revoke all on function public.admin_social_profiles(integer, text) from public;
grant execute on function public.admin_social_profiles(integer, text) to authenticated;

-- Field-level redaction of profile copy. Bans go through admin_ban_user, so
-- this only clears what a profile can display.
create or replace function public.admin_social_profile_clear(
  p_user_id uuid,
  p_field text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $function$
declare
  v_admin uuid := auth.uid();
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  if p_field not in ('bio', 'link', 'avatar', 'banner', 'all') then
    raise exception 'unknown field %', p_field;
  end if;
  update public.social_profiles set
    bio = case when p_field in ('bio', 'all') then null else bio end,
    link = case when p_field in ('link', 'all') then null else link end,
    avatar_path = case when p_field in ('avatar', 'all') then null else avatar_path end,
    banner_path = case when p_field in ('banner', 'all') then null else banner_path end,
    updated_at = now()
  where user_id = p_user_id;
  if not found then raise exception 'profile not found'; end if;
  insert into public.admin_audit (admin_id, action, target, detail)
  values (v_admin, 'social_profile_clear', p_user_id::text, jsonb_build_object('field', p_field));
  return jsonb_build_object('ok', true, 'field', p_field);
end;
$function$;

revoke all on function public.admin_social_profile_clear(uuid, text) from public;
grant execute on function public.admin_social_profile_clear(uuid, text) to authenticated;

-- ── social push by kind ────────────────────────────────────────────────────
-- social_push_guard is the ledger of every social push attempt (friend
-- request, dm, group, mention). Counters here are the only way to see whether
-- a new kind is actually being produced after a release.
create or replace function public.admin_social_push_counts(p_days integer default 7)
returns table(kind text, total bigint, failed bigint, last_at timestamptz)
language plpgsql
security definer
set search_path = public
stable
as $function$
begin
  if not public.is_admin() then raise exception 'admin only'; end if;
  return query
  select
    g.kind,
    count(*),
    count(*) filter (where g.status = 'failed'),
    max(g.created_at)
  from public.social_push_guard g
  where g.created_at > now() - make_interval(days => least(greatest(coalesce(p_days, 7), 1), 90))
  group by g.kind
  order by 2 desc;
end;
$function$;

revoke all on function public.admin_social_push_counts(integer) from public;
grant execute on function public.admin_social_push_counts(integer) to authenticated;
