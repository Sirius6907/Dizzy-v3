-- Dizzy v1.3.8 -- friendships DELETE policy: a block cannot be deleted by the
-- other side (owner-approved intent 2026-12-03; per-statement yes still needed).
--
-- Live policy before this file (verified in pg_policies):
--   "Users delete their own friendship rows" FOR DELETE
--   USING ((auth.uid() = requester_id) OR (auth.uid() = addressee_id))
--
-- The hole: the addressee of a `blocked` row (the person who was blocked) could
-- delete it, so the block vanished at the API level even though the app has no
-- UI for it.
--
-- Apply (never `supabase db push --include-all`):
--   supabase db query --linked -f supabase/migrations/20261203000001_friendships_delete_policy.sql
-- The CLI exits 1 even on success; judge by the JSON body and a follow-up
-- SELECT against pg_policies.
--
-- The migration-history row is a separate owner decision and is NOT part of
-- this file.

drop policy if exists "Users delete their own friendship rows" on public.friendships;
create policy "Users delete their own friendship rows"
  on public.friendships
  for delete
  to authenticated
  using (
    auth.uid() = requester_id
    or (auth.uid() = addressee_id and status <> 'blocked')
  );
