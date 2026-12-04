-- 20261203000003_social_push_v2.sql
-- Phase 3 hardening, all idempotent.
--
-- 1. Per-kind switches under the master flag:
--      features.social_push                  (master, must be true)
--      features.social_push_friend_requests  (absent = inherit master)
--      features.social_push_dm               (absent = inherit master)
--      features.social_push_groups           (absent = inherit master)
-- 2. Global per-sender caps, on top of the per-pair cooldowns. The pair guard
--    stops one person being nagged; these stop one account spraying the fleet.
-- 3. notification_settings.hide_message_preview: the server writes a generic
--    body instead of the message text, so a lock screen never shows a DM.
-- 4. Delivery is gated on app version: a phone older than the build that knows
--    the "friends_requests" route would open the wrong screen, so it gets no
--    social banner at all. Android only (this feature is Android-first).
-- 5. Group chats get a push too (they were silent).
-- 6. Tap receipts: the client records that a social banner was actually opened.

alter table public.notification_settings
  add column if not exists hide_message_preview boolean not null default false;

create or replace function public.set_notification_preview(p_hide boolean)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_signed_in');
  end if;
  -- notification_settings has no unique constraint on user_id, so this is an
  -- update-then-insert rather than an upsert.
  update public.notification_settings
     set hide_message_preview = coalesce(p_hide, false),
         updated_at = now()
   where user_id = v_uid;
  if not found then
    insert into public.notification_settings (user_id, hide_message_preview)
    values (v_uid, coalesce(p_hide, false));
  end if;
  return jsonb_build_object('success', true, 'hide', coalesce(p_hide, false));
end;
$$;

revoke all on function public.set_notification_preview(boolean)
  from public, anon;
grant execute on function public.set_notification_preview(boolean) to authenticated;

-- Group pushes reuse the guard table, so its kind check has to allow them.
alter table public.social_push_guard
  drop constraint if exists social_push_guard_kind_check;
alter table public.social_push_guard
  add constraint social_push_guard_kind_check
  check (kind in ('friend_request', 'dm', 'group'));

create table if not exists public.social_push_open (
  id bigserial primary key,
  user_id uuid not null,
  kind text not null check (kind in ('friend_request', 'dm', 'group')),
  sender_id uuid,
  entity_id text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists social_push_open_recent
  on public.social_push_open (created_at desc);

alter table public.social_push_open enable row level security;
revoke all on public.social_push_open from anon, authenticated;
revoke all on sequence public.social_push_open_id_seq from anon, authenticated;

-- The client calls this when a social banner is actually opened. It is the
-- only proof of "the tap worked" that does not need a screenshot.
create or replace function public.social_push_mark_opened(
  p_kind text,
  p_sender uuid default null,
  p_entity text default ''
) returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  v_uid uuid := auth.uid();
  v_kind text := coalesce(p_kind, '');
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'not_signed_in');
  end if;
  if v_kind not in ('friend_request', 'dm', 'group') then
    return jsonb_build_object('success', false, 'error', 'bad_kind');
  end if;
  insert into public.social_push_open (user_id, kind, sender_id, entity_id)
  values (v_uid, v_kind, p_sender, left(coalesce(p_entity, ''), 120));
  return jsonb_build_object('success', true);
end;
$$;

revoke all on function public.social_push_mark_opened(text, uuid, text)
  from public, anon;
grant execute on function public.social_push_mark_opened(text, uuid, text)
  to authenticated;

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

create or replace function public.notify_friend_request()
returns trigger
language plpgsql
security definer
set search_path = public, extensions, pg_catalog
as $$
begin
  perform public.social_push_enqueue(
    'friend_request', new.requester_id, new.addressee_id,
    new.requester_id::text);
  return new;
exception when others then
  raise warning 'notify_friend_request skipped: %', sqlerrm;
  return new;
end;
$$;

create or replace function public.notify_dm_message()
returns trigger
language plpgsql
security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  v_recipient uuid;
  v_parts text[];
begin
  select case
           when t.user1_id = new.sender_id then t.user2_id
           when t.user2_id = new.sender_id then t.user1_id
           else null
         end
    into v_recipient
    from public.dm_threads t
    where t.thread_id = new.thread_id;

  if v_recipient is null then
    v_parts := string_to_array(split_part(new.thread_id, ':', 2), '_');
    if array_length(v_parts, 1) = 2 then
      if v_parts[1] = new.sender_id::text then
        v_recipient := v_parts[2]::uuid;
      elsif v_parts[2] = new.sender_id::text then
        v_recipient := v_parts[1]::uuid;
      end if;
    end if;
  end if;

  if v_recipient is null or v_recipient = new.sender_id then
    return new;
  end if;

  perform public.social_push_enqueue(
    'dm', new.sender_id, v_recipient, new.thread_id,
    coalesce(new.body, ''), (new.kind = 'media_card'));
  return new;
exception when others then
  raise warning 'notify_dm_message skipped: %', sqlerrm;
  return new;
end;
$$;

create or replace function public.notify_group_message()
returns trigger
language plpgsql
security definer
set search_path = public, extensions, pg_catalog
as $$
declare
  v_member uuid;
begin
  for v_member in
    select m.user_id from public.group_members m
    where m.group_id = new.group_id
      and m.user_id <> new.sender_id
  loop
    perform public.social_push_enqueue(
      'group', new.sender_id, v_member, new.group_id::text,
      coalesce(new.body, ''), (new.kind = 'media_card'));
  end loop;
  return new;
exception when others then
  raise warning 'notify_group_message skipped: %', sqlerrm;
  return new;
end;
$$;

drop trigger if exists group_messages_notify on public.group_messages;
create trigger group_messages_notify
  after insert on public.group_messages
  for each row
  execute function public.notify_group_message();

revoke all on function public.social_push_enqueue(
  text, uuid, uuid, text, text, boolean) from public, anon, authenticated;
revoke all on function public.notify_friend_request()
  from public, anon, authenticated;
revoke all on function public.notify_dm_message()
  from public, anon, authenticated;
revoke all on function public.notify_group_message()
  from public, anon, authenticated;

insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261203000003', 'social_push_v2', null)
on conflict (version) do nothing;
