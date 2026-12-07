-- Phase 4 completion: muted threads stop pushing, not just badging.
--
-- Byte-for-byte copy of social_push_enqueue from
-- 20261203000003_social_push_v2.sql with ONE addition: after the blocked
-- check, a recipient whose dm_thread_state / group_thread_state row has
-- muted_until in the future returns early (no guard row, no edge call).
-- Requires 20261210 (state tables). Rollback: re-apply the 20261203
-- definition. NOT YET APPLIED to the linked project -- owner gate.
--

create or replace function public.social_push_enqueue(
  p_kind text,
  p_sender uuid,
  p_recipient uuid,
  p_entity text,
  p_preview text default '',
  p_media boolean default false
) returns void
language plpgsql
security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  v_sender uuid := p_sender;
  v_recipient uuid := p_recipient;
  v_entity text := coalesce(p_entity, '');
  v_features jsonb;
  v_handle text;
  v_title text;
  v_body text;
  v_route text;
  v_flag text;
  v_off text[];
  v_quiet boolean;
  v_hide boolean;
  v_qs int;
  v_qe int;
  v_tz int;
  v_now timestamptz := now();
  v_local int;
  v_guard_id bigint;
  v_req bigint;
  v_sent int;
  v_group text;
begin
  if v_sender is null or v_recipient is null or v_sender = v_recipient then
    return;
  end if;
  if v_entity = '' then
    return;
  end if;
  if p_kind not in ('friend_request', 'dm', 'group') then
    return;
  end if;

  select value into v_flag
    from public.remote_config where key = 'features' limit 1;
  begin
    v_features := coalesce(v_flag::jsonb, '{}'::jsonb);
    if coalesce(v_features ->> 'social_push', 'false') <> 'true' then
      return;
    end if;
    if p_kind = 'friend_request'
       and coalesce(v_features ->> 'social_push_friend_requests', 'true') <> 'true' then
      return;
    end if;
    if p_kind = 'dm'
       and coalesce(v_features ->> 'social_push_dm', 'true') <> 'true' then
      return;
    end if;
    if p_kind = 'group'
       and coalesce(v_features ->> 'social_push_groups', 'true') <> 'true' then
      return;
    end if;
  exception when others then
    return;
  end;

  if exists (
    select 1 from public.friendships f
    where f.status = 'blocked'
      and ((f.requester_id = v_sender and f.addressee_id = v_recipient)
        or (f.requester_id = v_recipient and f.addressee_id = v_sender))
  ) then
    return;
  end if;

  -- Phase 4 completion (20261213): a recipient-muted thread never pushes.
  if p_kind = 'dm' and exists (
    select 1 from public.dm_thread_state s
    where s.thread_id = v_entity and s.user_id = v_recipient
      and s.muted_until is not null and s.muted_until > v_now
  ) then
    return;
  end if;
  if p_kind = 'group' and exists (
    select 1 from public.group_thread_state s
    where s.group_id = v_entity and s.user_id = v_recipient
      and s.muted_until is not null and s.muted_until > v_now
  ) then
    return;
  end if;

  select off_kinds, quiet_enabled, quiet_start_minute, quiet_end_minute,
         tz_offset_minutes, hide_message_preview
    into v_off, v_quiet, v_qs, v_qe, v_tz, v_hide
    from public.notification_settings where user_id = v_recipient;
  if found then
    if v_off is not null and 'social' = any (v_off) then
      return;
    end if;
    if coalesce(v_quiet, false) then
      v_qs := coalesce(v_qs, 1320) % 1440;
      v_qe := coalesce(v_qe, 420) % 1440;
      if v_qs <> v_qe then
        v_local := ((extract(hour from v_now)::int * 60
                   + extract(minute from v_now)::int)
                   + coalesce(v_tz, 0) + 2880) % 1440;
        if (v_qs < v_qe and v_local >= v_qs and v_local < v_qe)
          or (v_qs > v_qe and (v_local >= v_qs or v_local < v_qe)) then
          return;
        end if;
      end if;
    end if;
  end if;
  v_hide := coalesce(v_hide, false);

  -- One account cannot spray the fleet even if it never repeats a pair.
  select count(*) into v_sent
    from public.social_push_guard g
    where g.kind = p_kind
      and g.sender_id = v_sender
      and g.created_at > v_now - interval '24 hours';
  if p_kind = 'friend_request' and v_sent >= 20 then
    return;
  end if;
  if p_kind in ('dm', 'group') and v_sent >= 60 then
    return;
  end if;

  select btrim(username) into v_handle
    from public.usernames where user_id = v_sender limit 1;
  if v_handle is null or v_handle = '' then
    return;
  end if;
  v_handle := left(v_handle, 24);

  if p_kind = 'friend_request' then
    perform pg_advisory_xact_lock(
      hashtextextended('fr:' || v_sender::text || ':' || v_recipient::text, 0));
    if exists (
      select 1 from public.social_push_guard g
      where g.kind = 'friend_request'
        and g.sender_id = v_sender
        and g.recipient_id = v_recipient
        and g.created_at > v_now - interval '24 hours'
    ) then
      return;
    end if;
    v_title := '@' || v_handle || ' wants to be friends';
    v_body := 'Tap to accept or skip.';
    v_route := 'friends_requests';
  elsif p_kind = 'dm' then
    perform pg_advisory_xact_lock(
      hashtextextended('dm:' || v_recipient::text || ':' || v_entity, 0));
    if exists (
      select 1 from public.social_push_guard g
      where g.kind = 'dm'
        and g.recipient_id = v_recipient
        and g.entity_id = v_entity
        and g.created_at > v_now - interval '15 minutes'
    ) then
      return;
    end if;
    if p_media then
      v_title := '@' || v_handle || ' sent you a watch invite';
      v_body := 'Tap to join the room.';
    else
      v_title := '@' || v_handle || ' sent you a message';
      if v_hide then
        v_body := 'Open Dizzy to read it.';
      else
        v_body := left(btrim(regexp_replace(
          coalesce(p_preview, ''), '\s+', ' ', 'g')), 80);
        if v_body = '' then
          v_body := 'Open Dizzy to read it.';
        end if;
      end if;
    end if;
    v_route := 'dm';
  else
    perform pg_advisory_xact_lock(
      hashtextextended('grp:' || v_recipient::text || ':' || v_entity, 0));
    if exists (
      select 1 from public.social_push_guard g
      where g.kind = 'group'
        and g.recipient_id = v_recipient
        and g.entity_id = v_entity
        and g.created_at > v_now - interval '15 minutes'
    ) then
      return;
    end if;
    select coalesce(nullif(btrim(name), ''), 'Group') into v_group
      from public.group_threads where group_id::text = v_entity limit 1;
    v_group := left(coalesce(v_group, 'Group'), 40);
    v_title := '@' || v_handle || ' in ' || v_group;
    if v_hide then
      v_body := 'Open Dizzy to read it.';
    else
      v_body := left(btrim(regexp_replace(
        coalesce(p_preview, ''), '\s+', ' ', 'g')), 80);
      if v_body = '' then
        v_body := 'Open Dizzy to read it.';
      end if;
    end if;
    v_route := 'group';
  end if;

  begin
    insert into public.social_push_guard (kind, sender_id, recipient_id, entity_id)
    values (p_kind, v_sender, v_recipient, v_entity)
    returning id into v_guard_id;

    v_req := public.call_edge_function('push-send', jsonb_build_object(
      'mode', 'users',
      'kind', 'social',
      'user_ids', jsonb_build_array(v_recipient),
      'title', v_title,
      'body', v_body,
      'min_app_version', '1.3.9',
      'android_only', true,
      'data', case
        when p_kind = 'friend_request' then jsonb_build_object(
          'route', v_route,
          'sender_uid', v_sender,
          'sender_name', v_handle
        )
        when p_kind = 'dm' then jsonb_build_object(
          'route', v_route,
          'sender_uid', v_sender,
          'sender_name', v_handle
        )
        else jsonb_build_object(
          'route', v_route,
          'group_id', v_entity,
          'group_name', v_group,
          'sender_uid', v_sender,
          'sender_name', v_handle
        )
      end,
      'ledger', jsonb_build_object(
        'target', 'social:' || p_kind || ':' || v_recipient::text,
        'kind', p_kind
      )
    ));

    update public.social_push_guard
      set request_id = v_req
      where id = v_guard_id;
  exception when others then
    update public.social_push_guard set status = 'failed' where id = v_guard_id;
    raise warning 'social_push_enqueue failed: %', sqlerrm;
  end;
end;
$$;

revoke all on function public.social_push_enqueue(
  text, uuid, uuid, text, text, boolean) from public, anon, authenticated;
