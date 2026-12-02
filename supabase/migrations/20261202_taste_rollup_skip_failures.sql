-- P7 (v1.3.8) follow-up: taste roll-up must ignore failed playback rows.
--
-- Why this exists:
--   v1.3.8 writes per-source and terminal playback failures as `user_events`
--   rows with kind = 'play' (the kind CHECK has no failure kind), and those
--   rows carry the same entity_id, title and genres as a success. A `play` is
--   weighted 3.0, so a title that fails on five of six sources before playing
--   on the sixth would score 18.0 in title_scores and push 18.0 into
--   genre_scores. The recommender would then be trained to surface the titles
--   that fail most often.
--
-- The fix is one predicate in the `weighted` CTE:
--   and (e.meta->>'ok') is distinct from 'false'
--
-- Why `is distinct from 'false'` and not `= 'true'`:
--   Rows written before v1.3.8 have no meta.ok at all. meta->>'ok' is NULL,
--   and NULL is distinct from 'false' is TRUE, so real pre-v1.3.8 plays keep
--   counting. `= 'true'` would silently erase 90 days of history for every
--   existing user. This is a text comparison, never a boolean cast, so it
--   cannot raise a cast error.
--
-- Side effect, intended: event_count now counts only rows that survive the
-- filter, i.e. the honest signal count rather than raw failure-inflated rows.
--
-- FILE ONLY. This migration has not been applied to the linked project.
-- Apply by hand with `supabase db query --linked -f <this file>` only after
-- explicit owner approval, then record the history row. Never `db push`.
create or replace function public.refresh_taste_profile(p_uid uuid default auth.uid())
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := coalesce(p_uid, auth.uid());
  v_genres jsonb;
  v_langs jsonb;
  v_titles jsonb;
  v_count int;
begin
  if v_uid is null then
    return jsonb_build_object('success', false, 'error', 'Authentication required');
  end if;

  -- Callers may only refresh themselves; service role may refresh anyone.
  if auth.uid() is distinct from v_uid
     and coalesce(auth.jwt() ->> 'role', '') <> 'service_role' then
    return jsonb_build_object('success', false, 'error', 'Not allowed');
  end if;

  with weighted as (
    select e.*,
           case e.kind
             when 'complete'   then 5.0
             when 'add_list'   then 4.0
             when 'play'       then 3.0
             when 'notif_open' then 2.0
             when 'rate'       then 2.0
             when 'view'       then 1.0
             else 1.0
           end
           * greatest(0.2, 1.0 - extract(epoch from (now() - e.created_at)) / (90 * 86400.0))
           as w
    from public.user_events e
    where e.user_id = v_uid
      and e.created_at > now() - interval '90 days'
      and (e.meta->>'ok') is distinct from 'false'
  ),
  genre_scores as (
    select g as genre, sum(w) as score
    from weighted, unnest(genres) as g
    where coalesce(g, '') <> ''
    group by g
    order by score desc
    limit 8
  ),
  lang_scores as (
    select lang, sum(w) as score
    from weighted
    where lang <> ''
    group by lang
    order by score desc
    limit 4
  ),
  title_scores as (
    select entity_type, entity_id, max(title) as title, max(lang) as lang,
           sum(w) as score
    from weighted
    where entity_id <> '' and kind in ('complete', 'add_list', 'play', 'rate')
    group by entity_type, entity_id
    order by score desc
    limit 12
  )
  select
    coalesce((select jsonb_agg(jsonb_build_object('name', genre, 'score', round(score::numeric, 3)))
              from genre_scores), '[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object('lang', lang, 'score', round(score::numeric, 3)))
              from lang_scores), '[]'::jsonb),
    coalesce((select jsonb_agg(jsonb_build_object(
                'type', entity_type, 'id', entity_id, 'title', title,
                'lang', lang, 'score', round(score::numeric, 3)))
              from title_scores), '[]'::jsonb),
    coalesce((select count(*) from weighted), 0)
  into v_genres, v_langs, v_titles, v_count;

  insert into public.taste_profiles as t
    (user_id, top_genres, top_langs, top_titles, event_count, updated_at)
  values (v_uid, v_genres, v_langs, v_titles, v_count, now())
  on conflict (user_id) do update set
    top_genres = excluded.top_genres,
    top_langs = excluded.top_langs,
    top_titles = excluded.top_titles,
    event_count = excluded.event_count,
    updated_at = excluded.updated_at;

  return jsonb_build_object(
    'success', true,
    'event_count', v_count,
    'genres', v_genres,
    'langs', v_langs
  );
end;
$$;

revoke all on function public.refresh_taste_profile(uuid) from public;
grant execute on function public.refresh_taste_profile(uuid) to authenticated, service_role;

comment on function public.refresh_taste_profile(uuid) is
  'Rebuilds the caller''s taste_profiles row from the last 90 days of user_events. Rows carrying meta.ok = false (v1.3.8 playback failures) are skipped so failures never train the recommender.';
