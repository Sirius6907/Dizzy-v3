-- 20261203000002_social_push.sql
-- Phase 3: friend-request and DM push notifications.
-- Safe to re-run: every statement is idempotent.
-- Delivery stays off until remote_config.features.social_push is true.

create table if not exists public.social_push_guard (
  id bigserial primary key,
  kind text not null check (kind in ('friend_request', 'dm')),
  sender_id uuid not null,
  recipient_id uuid not null,
  entity_id text not null,
  request_id bigint,
  status text not null default 'queued' check (status in ('queued', 'failed')),
  created_at timestamptz not null default now()
);

create index if not exists social_push_guard_recipient_recent
  on public.social_push_guard (recipient_id, created_at desc);

create index if not exists social_push_guard_pair_recent
  on public.social_push_guard (kind, sender_id, recipient_id, created_at desc);

alter table public.social_push_guard enable row level security;
revoke all on public.social_push_guard from anon, authenticated;
revoke all on sequence public.social_push_guard_id_seq from anon, authenticated;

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
  v_handle text;
  v_title text;
  v_body text;
  v_route text;
  v_flag text;
  v_off text[];
  v_quiet boolean;
  v_qs int;
  v_qe int;
  v_tz int;
  v_now timestamptz := now();
  v_local int;
  v_guard_id bigint;
  v_req bigint;
begin
  if v_sender is null or v_recipient is null or v_sender = v_recipient then
    return;
  end if;
  if v_entity = '' then
    return;
  end if;

  select value into v_flag
    from public.remote_config where key = 'features' limit 1;
  begin
    if coalesce((v_flag::jsonb) ->> 'social_push', 'false') <> 'true' then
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
         tz_offset_minutes
    into v_off, v_quiet, v_qs, v_qe, v_tz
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
      v_body := left(btrim(regexp_replace(
        coalesce(p_preview, ''), '\s+', ' ', 'g')), 80);
      if v_body = '' then
        v_body := 'Open Dizzy to read it.';
      end if;
    end if;
    v_route := 'dm';
  else
    return;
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
      'data', jsonb_build_object(
        'sender_uid', v_sender,
        'sender_name', v_handle,
        'route', v_route
      ),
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

drop trigger if exists friendships_notify_request on public.friendships;
create trigger friendships_notify_request
  after insert on public.friendships
  for each row
  when (new.status = 'pending')
  execute function public.notify_friend_request();

drop trigger if exists dm_messages_notify on public.dm_messages;
create trigger dm_messages_notify
  after insert on public.dm_messages
  for each row
  execute function public.notify_dm_message();

revoke all on function public.social_push_enqueue(
  text, uuid, uuid, text, text, boolean) from public, anon, authenticated;
revoke all on function public.notify_friend_request()
  from public, anon, authenticated;
revoke all on function public.notify_dm_message()
  from public, anon, authenticated;

insert into supabase_migrations.schema_migrations (version, name, statements)
values ('20261203000002', 'social_push', null)
on conflict (version) do nothing;
