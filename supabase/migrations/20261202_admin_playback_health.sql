-- P12 (v1.3.8): read-only admin health feed for three dashboard cards.
--
--   playback_failures  device_logs.code = 'playback_failed' folded rows
--   source_outcomes    user_events play rows carrying meta.ok (v1.3.8 P7)
--   scraper_yield      scraper_reports by kind and reporter
--
-- SECURITY DEFINER because user_events is owner-scoped under RLS and
-- device_logs is admin-read; the dashboard only needs aggregates, never rows.
-- FILE ONLY. This migration has not been applied to the linked project.
create or replace function public.admin_playback_health()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare v jsonb;
begin
  if not is_admin() then raise exception 'admin only'; end if;

  select jsonb_build_object(
    'playback_failures', (
      select coalesce(jsonb_agg(t order by t.n desc), '[]'::jsonb) from (
        select detail as reason,
               sum(count)::int as n,
               count(distinct device_code)::int as devices,
               max(last_at) as last_at
        from device_logs
        where code = 'playback_failed'
          and last_at > now() - interval '30 days'
        group by detail
        order by n desc
        limit 20
      ) t
    ),
    'source_outcomes', (
      select coalesce(jsonb_agg(t order by t.n desc), '[]'::jsonb) from (
        select coalesce(meta->>'addon', 'unknown') as addon,
               coalesce(meta->>'source', 'unknown') as source,
               (meta->>'ok') = 'true' as ok,
               coalesce(meta->>'reason', '') as reason,
               count(*)::int as n,
               max(created_at) as last_at
        from user_events
        where kind = 'play'
          and meta ? 'ok'
          and created_at > now() - interval '30 days'
        group by 1, 2, 3, 4
        order by n desc
        limit 30
      ) t
    ),
    'scraper_yield', (
      select coalesce(jsonb_agg(t order by t.n desc), '[]'::jsonb) from (
        select scraper,
               kind,
               count(*)::int as n,
               count(distinct reporter_id)::int as reporters,
               max(created_at) as last_at
        from scraper_reports
        where created_at > now() - interval '7 days'
        group by scraper, kind
        order by n desc
        limit 30
      ) t
    )
  ) into v;

  return v;
end;
$$;

revoke all on function public.admin_playback_health() from public;
grant execute on function public.admin_playback_health() to authenticated;
