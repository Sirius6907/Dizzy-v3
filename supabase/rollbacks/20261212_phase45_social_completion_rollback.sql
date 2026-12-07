-- Rollback for 20261212_phase45_social_completion.sql.
-- Drops the Phase 4/5 functions, restores the 20261210 social_profile_get
-- definition verbatim, and drops the pinned_titles column. No table data
-- beyond pinned_titles is touched (it did not exist before this migration).

drop function if exists public.send_group_message(text, uuid, text, text, text, uuid, text, jsonb);
drop function if exists public.send_dm_message(text, uuid, text, text, text, uuid, text, jsonb);
drop function if exists public.send_group_message(text, uuid, text, text, text, uuid, text);
drop function if exists public.send_dm_message(text, uuid, text, text, text, uuid, text);
drop function if exists public.send_group_message(text, uuid, text, text, text);
drop function if exists public.send_dm_message(text, uuid, text, text, text);
drop function if exists public.discover_friends_of_friends(integer);
drop function if exists public.discover_taste_peers(integer);
drop function if exists public.group_transfer_ownership(text, uuid);
drop function if exists public.peer_last_seen(uuid);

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

revoke all on function public.social_profile_get(uuid) from public;
grant execute on function public.social_profile_get(uuid) to authenticated;

alter table public.social_profiles
  drop column if exists pinned_titles;
