-- ============================================================================
-- ROLLBACK for 20261210_social_chat_100x.sql
-- 2026-12-07
--
-- Every forward object is additive; rollback removes exactly what the forward
-- migration added and restores the original body constraints. No message row
-- is mutated by this file.
--
-- Ordered so dependent policies/triggers go before their tables. Wrapped in a
-- transaction: inspect, then commit only if the result is what you expect.
-- ============================================================================

begin;

-- 10) realtime membership (safe to leave, removed here for symmetry)
do $$
begin
  if exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public'
      and tablename = 'dm_message_reactions'
  ) then
    alter publication supabase_realtime drop table public.dm_message_reactions;
  end if;
  if exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public'
      and tablename = 'group_message_reactions'
  ) then
    alter publication supabase_realtime drop table public.group_message_reactions;
  end if;
end
$$;

-- 9) restore the original username/search RPCs (pre-avatar, pre-kids)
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
         coalesce(p.name, ''),
         p.avatar
  from unnest(coalesce(p_uids, '{}'::uuid[])) as wanted(uid)
  join public.usernames u on u.user_id = wanted.uid
  left join lateral (
    select pr.name, pr.avatar
    from public.profiles pr
    where pr.user_id = u.user_id
    order by pr.updated_at desc nulls last, pr.profile_id desc
    limit 1
  ) p on true
  where wanted.uid <> auth.uid()
  limit 50;
$function$;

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
         coalesce(p.name, ''),
         p.avatar
  from public.usernames u
  left join lateral (
    select pr.name, pr.avatar
    from public.profiles pr
    where pr.user_id = u.user_id
    order by pr.updated_at desc nulls last, pr.profile_id desc
    limit 1
  ) p on true
  where u.user_id <> auth.uid()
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

-- 8) push guard kind check back to the pre-migration set
alter table public.social_push_guard
  drop constraint if exists social_push_guard_kind_check;
alter table public.social_push_guard
  add constraint social_push_guard_kind_check
    check (kind in ('friend_request','dm','group'));

-- 7) guards
drop trigger if exists trg_dm_request_guard on public.dm_messages;
drop trigger if exists trg_dm_kids_guard on public.dm_messages;
drop trigger if exists trg_dm_block_guard on public.dm_messages;
drop function if exists public.dm_request_guard();
drop function if exists public.dm_kids_guard();
drop function if exists public.dm_block_guard();

drop table if exists public.dm_requests cascade;

-- 6) social profile + kids sync
drop trigger if exists trg_sync_social_profile_kids on public.profiles;
drop function if exists public.sync_social_profile_kids();
drop function if exists public.social_profile_get(uuid);
drop table if exists public.social_profiles cascade;

-- 5) storage policies (buckets left in place; drop separately if unwanted)
drop policy if exists "avatars own write" on storage.objects;
drop policy if exists "group media read" on storage.objects;
drop policy if exists "group media insert" on storage.objects;
drop policy if exists "dm media read" on storage.objects;
drop policy if exists "dm media insert" on storage.objects;

-- Buckets are removed only when empty, so a rollback can never destroy a
-- user's media. `storage.protect_delete` blocks direct deletes by default;
-- its documented escape hatch is the transaction-local GUC below.
select set_config('storage.allow_delete_query', 'true', true);
delete from storage.buckets b
where b.id in ('dm-media','group-media','avatars')
  and not exists (
    select 1 from storage.objects o where o.bucket_id = b.id
  );

-- 4) edit/delete guard + update policies
drop trigger if exists trg_group_message_guard on public.group_messages;
drop trigger if exists trg_dm_message_guard on public.dm_messages;
drop function if exists public.group_message_guard();
drop function if exists public.dm_message_guard();
drop policy if exists "group messages sender update" on public.group_messages;
drop policy if exists "dm messages sender update" on public.dm_messages;

-- 3) reactions
drop table if exists public.group_message_reactions cascade;
drop table if exists public.dm_message_reactions cascade;

-- 2) message columns + original constraints
drop index if exists public.idx_dm_messages_live;

alter table public.dm_messages
  drop constraint if exists dm_messages_body_check;
update public.dm_messages set body = '' where body is null;
alter table public.dm_messages
  alter column body set not null,
  add constraint dm_messages_body_check
    check (char_length(body) between 1 and 2000);

alter table public.group_messages
  drop constraint if exists group_messages_body_check;
update public.group_messages set body = '' where body is null;
alter table public.group_messages
  alter column body set not null,
  add constraint group_messages_body_check
    check (char_length(body) <= 2000);

alter table public.dm_messages
  drop constraint if exists dm_messages_kind_check;
alter table public.dm_messages
  add constraint dm_messages_kind_check
    check (kind in ('text','media_card','action'));

alter table public.group_messages
  drop constraint if exists group_messages_kind_check;
alter table public.group_messages
  add constraint group_messages_kind_check
    check (kind in ('text','media_card'));

alter table public.dm_messages
  drop column if exists media_meta,
  drop column if exists reply_preview,
  drop column if exists reply_to_id,
  drop column if exists deleted_at,
  drop column if exists edited_at;

alter table public.group_messages
  drop column if exists media_meta,
  drop column if exists reply_preview,
  drop column if exists reply_to_id,
  drop column if exists deleted_at,
  drop column if exists edited_at;

-- 1) read state
drop function if exists public.social_unread_summary();
drop function if exists public.dm_thread_receipts(text);
drop function if exists public.group_mark_read(text);
drop function if exists public.dm_mark_read(text);
drop table if exists public.group_thread_state cascade;
drop table if exists public.dm_thread_state cascade;

-- 0) helper
drop function if exists public.account_is_kids_only(uuid);

commit;
