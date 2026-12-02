-- P7 (v1.3.8): personalisation consent defaults ON for new consent rows.
--
-- The client mirrors this by reading/writing `consent_genre_prefs_v2` and
-- defaulting an absent choice to true (cloud_auth_service.dart). Existing
-- rows are untouched: a stored false is an explicit user choice and stays.
--
-- FILE ONLY. This migration has not been applied to the linked project.
alter table public.consents
  alter column genre_prefs set default true;
