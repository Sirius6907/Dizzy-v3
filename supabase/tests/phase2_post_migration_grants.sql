-- LOCAL-ONLY: stand-in for the Supabase platform's default privileges.
-- Objects created by the migration are owned by supabase_admin here; on a
-- real project the platform grants anon/authenticated automatically. Run
-- immediately after 20261210_social_chat_100x.sql, before the test file.

grant usage on schema public to anon, authenticated;
grant all on all tables in schema public to authenticated;
grant all on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;
grant all on storage.objects to authenticated;
grant select on storage.buckets to authenticated;
