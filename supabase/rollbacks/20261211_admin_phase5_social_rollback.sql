-- Rollback for 20261211_admin_phase5_social.sql (local/handoff only).
drop function if exists public.admin_social_push_counts(integer);
drop function if exists public.admin_social_profile_clear(uuid, text);
drop function if exists public.admin_social_profiles(integer, text);
drop function if exists public.admin_dm_request_decide(text, text);
drop function if exists public.admin_dm_requests(integer, text);
