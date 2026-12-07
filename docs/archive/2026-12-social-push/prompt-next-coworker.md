# Coworker prompt v2 - Dizzy v3 friends/messages/push (AUTONOMOUS)

Paste this whole file into the coworker session. It replaces
`docs/qa/prompt-next-coworker.md` v1. This is not a plan for approval: every
action below is already approved by the owner.

---

## OWNER GRANT - read this first

You have the owner's blanket yes for everything in Part B of this file,
including:

1. The six new database objects in section 3.2.
2. Editing and deploying `supabase/functions/push-send`.
3. The three client files in section 3.7 and their tests.
4. The 15-minute DM cooldown and the exact copy strings in section 3.2.
5. One real push to the owner's own account as a transport probe, section 3.10.

You do **not** need to ask for confirmation, approval, or a decision at any
point. Do not end your turn with a question. If a branch is not covered below,
pick the least destructive option, continue, and record it in the report.

The only thing that is **not** yours: turning the feature flag on. That stays
an owner action. Details in section 8.

---

## 0. Binding rules

- No commit, no push, no tag, no release, no branch change.
- Never run `supabase db push`, and never `--include-all`. Apply SQL only with
  `supabase db query --linked -f <file>`.
- Never print, echo, copy or commit a secret. Never select from
  `public.app_secrets`. The auth probe in 3.6 is the only secret-adjacent test
  and it works indirectly.
- Do not rename or move the three staged migration renames
  (`20261202000001/2/3_*`).
- Do not edit `tool/verify/brave_smoke.dart`.
- Do not change these frozen values: `_selectionWindow` (1200 ms),
  `min_app_version=1.3.7`, `force_after=2026-11-29T00:00:00Z`, the media_kit
  fork pin.
- Do not touch unrelated untracked files. Do not `git add`, `git stash`,
  `git checkout --`, `git clean`, or `git reset`.
- Docs, SQL comments and PowerShell output: ASCII only. Code and docs in
  English.
- `flutter` is not on PATH. Use `C:\Users\opcha\flutter\bin\flutter.bat`.
- `supabase db query` exits 1 even when the query succeeds. Judge by the JSON
  body only.
- Project ref: `tiasihuropxrbcxmxorj`. Working dir:
  `C:\Users\opcha\Downloads\Dizzy-v3`.
- Owner test uid: `3c801c8b-b94f-46f5-a001-8eeb2b220bdd` (phone 9324274,
  @ashborn). Do not push to any other account.

`coworker-dizzy-report.md` is stale at the top (it says Phase 2 is "prepared").
The live database is the source of truth. Do not edit that file.

---

## 1. State check (do this first, 5 minutes)

```powershell
git log --oneline -1
git status --short
```

Expected: HEAD `6b5b1ab7`, branch `prism/v2-reskin`, these modified files:
`lib/pages/social/direct_message_page.dart`,
`lib/pages/social/friends_page.dart`,
`lib/services/social/dizzy_friend_service.dart`,
`lib/services/social/dizzy_social_service.dart`,
`test/dizzy_friend_service_test.dart`,
`test/taste_rollup_skip_failures_test.dart`; three staged `R` renames; the
untracked migration/plan/handoff/report.

If HEAD or branch differs, or a frozen file is modified, stop and report. Any
other difference: report it and continue.

---

## 2. Part A - Phase 2, verify only (already live)

Phase 2 is applied. Do not re-apply it unless the check below shows the old
policy.

### 2.1 Policy

```sql
select pg_get_expr(pol.polqual, pol.polrelid) as using_expr
from pg_policy pol
join pg_class c on c.oid = pol.polrelid
where c.oid = 'public.friendships'::regclass
  and pol.polname = 'Users delete their own friendship rows';
```

Expected exactly:

```
((auth.uid() = requester_id) OR ((auth.uid() = addressee_id) AND (status <> 'blocked'::text)))
```

If the old expression
`((auth.uid() = requester_id) OR (auth.uid() = addressee_id))` is present, run
`supabase db query --linked -f supabase/migrations/20261203000001_friendships_delete_policy.sql`
once and re-check. Any other value: report, do not improvise.

### 2.2 Version row

```sql
select version, name from supabase_migrations.schema_migrations
where version = '20261203000001';
```

Expected one row: `20261203000001 | friendships_delete_policy`. If missing and
the policy is correct, insert it exactly as the migration file's companion
statement says (version/name/statements), then re-check.

### 2.3 Counts

```sql
select status, count(*) from public.friendships group by 1 order by 1;
```

Expected `accepted 3, pending 4, blocked 0` (7 rows). These are live numbers;
if they moved because the owner used the app, just report the new numbers.

Do not run the three rolled-back Phase 2 proof transactions again.

---

## 3. Part B - Phase 3, execute now

### 3.1 Corrections to `docs/qa/plan-friends-messages-push.md`

The plan is directionally right. These seven points are wrong; follow this
prompt, not the plan:

1. `set_remote_config` does not exist. The real function is
   `public.admin_set_config(p_key text, p_value text)`, owner/curator only.
   You will not call it anyway (section 8).
2. Read the flag as
   `(select value::jsonb ->> 'social_push' from public.remote_config where key = 'features') = 'true'`.
   Absent key means disabled.
3. `admin_set_config` replaces the whole value. Never send only
   `{"social_push":true}`.
4. The plan's **permanent** unique guard index on friend requests would block
   every re-request after a decline, forever. Replace it with a 24-hour
   existence check guarded by an advisory lock (3.2). Do not create the unique
   index.
5. `admin_push_events.event` has a CHECK that only allows
   `send`, `pause`, `resume`, `test`. The plan's `event = 'social'` would fail.
   Use `event = 'send'` and `mode = 'social'`.
6. `push-send` drops the `route` data key because of its explicit whitelist.
   Add `route` to that whitelist, or a friend-request tap opens a DM.
7. The coworker cannot flip the flag: `db query` has no `auth.uid()`, so
   `admin_set_config` raises. Flag-on is owner-only.

Also: `friendships` has no `id` column (PK is the pair);
`dm_messages` has `thread_id, sender_id, client_msg_id, kind, body, media_ref`;
`usernames.username` is unbounded, cap it at 24; `admin_push_events.id` is
bigint and `actor_id` is nullable.

### 3.2 Migration file - write exactly this

Create `supabase/migrations/20261203000002_social_push.sql` (ASCII, no BOM).
Every statement is idempotent on purpose: if the apply stops halfway, rerun the
whole file.

```sql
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
```

Why the trigger functions catch everything: the friendship row or DM message
is the product outcome. A push problem must never roll it back. The inner
`begin/exception` in `social_push_enqueue` covers the HTTP call; the outer
catch in each trigger covers everything else.

Why no unique index on friend requests: a declined request can legitimately be
sent again. The 24-hour existence check plus `pg_advisory_xact_lock` prevents
double pushes without permanently poisoning the pair.

### 3.3 Apply it

```powershell
supabase db query --linked -f supabase/migrations/20261203000002_social_push.sql
```

The CLI may exit 1 even on success. Read the JSON body. If it reports an
error, fix only the broken statement, then rerun the whole file (idempotent).
If the query returns success, verify:

```sql
select
  (select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('social_push_enqueue', 'notify_friend_request', 'notify_dm_message')) as functions,
  (select count(*) from pg_trigger t join pg_class c on c.oid = t.tgrelid
    where not t.tgisinternal
      and t.tgname in ('friendships_notify_request', 'dm_messages_notify')) as triggers,
  (select relrowsecurity from pg_class where oid = 'public.social_push_guard'::regclass) as rls,
  (select version from supabase_migrations.schema_migrations
    where version = '20261203000002') as version_row,
  (select count(*) from public.social_push_guard) as guard_rows;
```

Expected: functions 3, triggers 2, rls true, version_row `20261203000002`,
guard_rows 0.

Also check the ACL (expected zero rows for anon/authenticated):

```sql
select c.relname,
       case when a.grantee = 0 then 'PUBLIC' else pg_get_userbyid(a.grantee) end as grantee,
       a.privilege_type
from pg_class c
join aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a on true
where c.oid = 'public.social_push_guard'::regclass;
```

### 3.4 Edit `supabase/functions/push-send/index.ts`

Four edits. Do not reformat the file and do not add imports.

**Edit 1 - cron auth.** Replace this block (around line 336):

```ts
    const auth = req.headers.get("Authorization") ?? "";
    const isService = svcKey.length > 0 && auth === `Bearer ${svcKey}`;
```

with:

```ts
    const cronToken = Deno.env.get("PUSH_CRON_TOKEN") ?? "";
    const auth = req.headers.get("Authorization") ?? "";
    // The database cron path (public.call_edge_function) sends the project's
    // PUSH_CRON_TOKEN, not the service-role key. Treat it exactly like
    // service: trusted, no user, no is_admin check.
    const isCron = cronToken.length > 0 && auth === `Bearer ${cronToken}`;
    const isService = (svcKey.length > 0 && auth === `Bearer ${svcKey}`) ||
      isCron;
```

Leave `callerId = ""` as is. The existing `if (!isService)` block now skips
for cron, which is the point.

**Edit 2 - keep the route key.** In the `data` whitelist loop (around line
395), add `"route",` next to `"avatar",`:

```ts
      "room_code",
      "avatar",
      // v1.4 social routing: "friends_requests" must survive the whitelist.
      "route",
```

`route` is capped at 64 by the existing `text(...)` call, which is fine.

**Edit 3 - social ledger claim.** Two parts.

3a. Right after the `data` loop (after the closing `}` around line 412), add:

```ts
    const socialLedger = !isUpdate && mode === "users" &&
        body?.ledger && typeof body.ledger === "object" &&
        !Array.isArray(body.ledger)
      ? body.ledger as Record<string, unknown>
      : null;
    const socialTarget = text(socialLedger?.target, 120);
    const socialKind = text(socialLedger?.kind, 64) || "social";
```

3b. Replace the zero-token early return (around line 612):

```ts
    if (targets.length === 0) {
      return json({ ok: true, tokens: 0, sent: 0, failed: 0, disabled: 0 });
    }
```

with:

```ts
    if (targets.length === 0) {
      // A social event with no device token is still a receipt: it is how the
      // owner sees "the trigger fired, the phone was not reachable".
      if (socialLedger && body?.dry_run !== true) {
        const { error: emptyError } = await db.from("admin_push_events").insert({
          actor_id: callerId || null,
          event: "send",
          mode: "social",
          target: (socialTarget || "social:unknown").slice(0, 120),
          kind: socialKind,
          title: (title || "Social push").slice(0, 120),
          body: (messageBody || socialKind).slice(0, 240),
          tokens: 0,
          sent: 0,
          failed: 0,
          dry_run: false,
          error: "no_device_tokens",
        });
        if (emptyError) console.error("social ledger:", emptyError.message);
      }
      return json({ ok: true, tokens: 0, sent: 0, failed: 0, disabled: 0 });
    }
```

3c. Add the claim to the update-claim block. After its closing `}` (around
line 739) and before `let sent = 0;`, add:

```ts
    } else if (socialLedger && body?.dry_run !== true) {
      const { data: claim, error: claimError } = await db
        .from("admin_push_events")
        .insert({
          actor_id: callerId || null,
          event: "send",
          mode: "social",
          target: (socialTarget || "social:unknown").slice(0, 120),
          kind: socialKind,
          title: (title || "Social push").slice(0, 120),
          body: (messageBody || socialKind).slice(0, 240),
          tokens: targets.length,
          sent: 0,
          failed: 0,
          dry_run: false,
          error: "",
        })
        .select("id")
        .maybeSingle();
      if (claimError) console.error("social ledger claim:", claimError.message);
      ledgerId = claim?.id ? String(claim.id) : null;
    }
```

Note: this is an `else if` attached to the existing `if (isUpdate && campaign)`.
Keep the existing claim code untouched.

**Edit 4 - close the social ledger.** After the existing update-campaign close
block (around line 808, the `if (isUpdate && campaign) { ... }` that writes
`receipt`), add:

```ts
    } else if (socialLedger && ledgerId) {
      const receipt = {
        body: (messageBody || socialKind).slice(0, 240),
        tokens: targets.length,
        sent,
        failed,
        error: errors.join(" ").slice(0, 300),
      };
      const { error: ledgerError } = await db
        .from("admin_push_events")
        .update(receipt)
        .eq("id", ledgerId);
      if (ledgerError) console.error("social ledger:", ledgerError.message);
    }
```

Again `else if` on the existing block. Keep all existing branches unchanged.

Sanity: `event` must be `send` (CHECK constraint), `mode` is free text, `kind`
is free text. Do not use `event: "social"`.

### 3.5 Deploy push-send

```powershell
supabase functions deploy push-send --no-verify-jwt --project-ref tiasihuropxrbcxmxorj
```

`--no-verify-jwt` is mandatory. The deployed function is currently
`verify_jwt: false`; without the flag the CLI would flip it to `true` and the
cron token would be rejected at the gateway.

If the command fails on a Docker/bundling error, retry once with the same
flags plus `--use-api`. If it still fails, stop and report the exact error.

Then verify:

```powershell
supabase functions list --project-ref tiasihuropxrbcxmxorj
```

Expected: `push-send` ACTIVE, `verify_jwt: false`, version increased by one.
If `verify_jwt` is true, stop: do not run the probes.

### 3.6 Auth probe (cron token is accepted)

This proves the DB cron path can call push-send without a JWT. It sends no
push: `user_ids` is empty, so the function must return 400 `no_user_ids` after
auth.

```sql
select public.call_edge_function(
  'push-send',
  '{"mode":"users","user_ids":[]}'::jsonb
) as request_id;
```

Copy the returned `request_id`, then poll this up to 15 times, 2 seconds apart:

```sql
select id, status_code, left(content, 200) as body, error_msg, timed_out
from net._http_response
where id = <request_id>;
```

Expected: `status_code = 400` and body contains `no_user_ids`.

- `401 unauthorized` means the token in `app_secrets.push_cron_token` differs
  from the `PUSH_CRON_TOKEN` function secret, or the deploy did not include
  Edit 1. Stop and report this exact finding. Do not try to read either secret.
- `500 server_misconfigured` means a function secret is missing. Stop.
- No response after 30 seconds: report "queued, no response observed" and
  continue; do not retry more than once.

### 3.7 Client edits

**`lib/services/notification/push_route.dart`**

1. `enum PushTarget { none, title, dm, group, room, update, friends }`.
2. `resolve(...)` gains `Object? route` before `senderUid`, and this check
   first:

```dart
    final r = _trim(route, 40).toLowerCase();
    if (r == 'friends_requests') {
      return const PushRoute(target: PushTarget.friends);
    }
```

3. `threadKey` switch gains `PushTarget.friends => 'friends',`.
4. `routeName` switch gains `PushTarget.friends => 'route:friends',`.
5. `fromData` passes `route: d['route'],`.
6. `toData` gains a case:

```dart
      case PushTarget.friends:
        out['route'] = 'friends_requests';
```

Leave `isSocial` unchanged: a friend request is not an open chat thread, and
`isSocial` is unused today.

**`lib/services/push/push_service.dart`**

Add the import next to the other social pages:

```dart
import '../../pages/social/friends_page.dart';
```

Add the switch case before `PushTarget.title` (order does not matter):

```dart
      case PushTarget.friends:
        nav.push(
          MaterialPageRoute(builder: (_) => const FriendsPage(initialTab: 1)),
        );
        break;
```

**`lib/pages/social/friends_page.dart`**

```dart
  const FriendsPage({super.key, this.lookup, this.initialTab = 0});

  /// Override for tests and alternative identity backends.
  final UserLookup? lookup;

  /// 0 Search, 1 Requests, 2 Friends. Push taps open Requests.
  final int initialTab;
```

In `initState`:

```dart
    _tabs = TabController(
      length: 3,
      vsync: this,
      initialIndex:
          widget.initialTab >= 0 && widget.initialTab < 3 ? widget.initialTab : 0,
    );
```

No other layout change.

### 3.8 Analyze and test

```powershell
C:\Users\opcha\flutter\bin\flutter.bat analyze lib test
```

Errors block. Warnings/infos: report, do not chase.

Add to `test/push_route_test.dart` inside the existing priority group:

```dart
    test('a friend request opens Friends, not the sender DM', () {
      final route = PushRoute.fromData({
        ...chatData(),
        'route': 'friends_requests',
      });
      expect(route.target, PushTarget.friends);
      expect(route.threadKey, 'friends');
    });

    test('a DM payload without route still opens the chat', () {
      final route = PushRoute.fromData(chatData());
      expect(route.target, PushTarget.dm);
      expect(route.threadId, 'uid-1');
    });

    test('the friends route round-trips through data', () {
      const route = PushRoute(target: PushTarget.friends);
      expect(PushRoute.fromData(route.toData()).target, PushTarget.friends);
    });
```

Do not write a `FriendsPage(initialTab: 1)` widget test: its `initState` calls
the live `DizzyFriendService.loadFriendships()`, and there is no cloud fake in
this repo. Verify the two-line diff by reading the file, and say in the report
that the initial tab is code-verified, not widget-tested.

```powershell
C:\Users\opcha\flutter\bin\flutter.bat test test/push_route_test.dart test/push_service_test.dart test/dizzy_friend_service_test.dart test/taste_rollup_skip_failures_test.dart
```

Then the full suite:

```powershell
C:\Users\opcha\flutter\bin\flutter.bat test --exclude-tags=live
```

If a failure is caused by your edit, fix it once. If it is unrelated or
pre-existing, report it and continue. Never weaken, skip, or delete a test to
go green.

### 3.9 Rolled-back trigger proof (no real push)

This proves the trigger -> guard -> `net.http_request_queue` chain while the
flag is temporarily true inside a transaction. The whole transaction ends in
`ROLLBACK`, so neither the flag nor the queue survives: pg_net only reads
committed queue rows, and the rows below are never committed.

First pick a pair. The second user must have a username, must not be blocked
with the owner, and must not have social muted or quiet hours on:

```sql
select u2.user_id as peer
from public.usernames u1
join public.usernames u2 on u2.user_id <> u1.user_id
where u1.user_id = '3c801c8b-b94f-46f5-a001-8eeb2b220bdd'
  and btrim(u1.username) <> '' and btrim(u2.username) <> ''
  and not exists (
    select 1 from public.friendships f
    where (f.requester_id = u1.user_id and f.addressee_id = u2.user_id)
       or (f.requester_id = u2.user_id and f.addressee_id = u1.user_id))
  and not exists (
    select 1 from public.notification_settings ns
    where ns.user_id = u2.user_id
      and (coalesce('social' = any (ns.off_kinds), false)
        or coalesce(ns.quiet_enabled, false)))
limit 1;
```

Use the returned uuid as `<PEER>`. Write this file to
`C:\Users\opcha\AppData\Local\Temp\opencode\social_push_proof.sql`, then run it
with `supabase db query --linked -f`. It must end with `rollback;`.

```sql
begin;

update public.remote_config
  set value = (value::jsonb || '{"social_push":true}'::jsonb)::text
  where key = 'features';

-- Friend request: owner -> peer.
insert into public.friendships (requester_id, addressee_id, status)
values ('3c801c8b-b94f-46f5-a001-8eeb2b220bdd', '<PEER>', 'pending');

-- DM: owner -> peer in a real thread row.
insert into public.dm_threads (thread_id, user1_id, user2_id)
values ('dm:3c801c8b-b94f-46f5-a001-8eeb2b220bdd_<PEER>',
        '3c801c8b-b94f-46f5-a001-8eeb2b220bdd', '<PEER>');

insert into public.dm_messages (thread_id, sender_id, kind, body)
values ('dm:3c801c8b-b94f-46f5-a001-8eeb2b220bdd_<PEER>',
        '3c801c8b-b94f-46f5-a001-8eeb2b220bdd', 'text', 'probe only');

select kind, recipient_id, entity_id, request_id, status
from public.social_push_guard order by id;

select count(*) as queued_requests from net.http_request_queue;

rollback;
```

Expected inside the transaction: 2 guard rows (`friend_request`, `dm`), both
`status = queued`, both with a non-null `request_id`; `queued_requests` >= 2.

After the rollback, verify:

```sql
select count(*) as guard_rows from public.social_push_guard;
select value from public.remote_config where key = 'features';
```

Expected: `guard_rows = 0`, and the `features` value has no `social_push` key.

If the guard count is 1, the peer's settings blocked one kind; report which
kind and do not fake it. If the flag is still present after rollback, stop:
something is wrong with the transaction.

### 3.10 Transport probe (one real push, owner only)

This is the only real push. It goes to the owner's own account, max 2
attempts.

```sql
select public.call_edge_function(
  'push-send',
  jsonb_build_object(
    'mode', 'users',
    'kind', 'social',
    'user_ids', jsonb_build_array('3c801c8b-b94f-46f5-a001-8eeb2b220bdd'),
    'title', 'Dizzy push test',
    'body', 'Transport check from the setup run.',
    'data', '{}'::jsonb,
    'ledger', jsonb_build_object(
      'target', 'social:probe:owner',
      'kind', 'probe'
    )
  )
) as request_id;
```

Poll `net._http_response` for that id (same as 3.6). The response JSON should
show `sent >= 1`. Then read the ledger:

```sql
select id, event, mode, target, kind, tokens, sent, failed, error, created_at
from public.admin_push_events
where target = 'social:probe:owner'
order by id desc limit 1;
```

Expected: `event = send`, `mode = social`, `tokens >= 1`, `sent >= 1`,
`error = ''`.

- `sent = 0, failed = 1`: read `error`; report it. One retry is allowed.
- `tokens = 0`: the owner has no enabled device token right now. Report
  "transport not proven, no enabled token for the owner" and stop probing. Do
  not push to anyone else.
- `push_disabled` 409: `push_settings.sending_enabled` is false. Report; do not
  turn it on.

Do not tap-test, do not ask the owner to tap, and do not claim a banner was
seen. Only `sent > 0` plus a closed ledger row counts as transport proof.

### 3.11 Flag-off guarantee

```sql
select value from public.remote_config where key = 'features';
```

Expected: the same eight keys as before, no `social_push`:

```
{"watch_party":true,"voice":true,"lossless_audio":false,"discover_daily":false,"offline_downloads":false,"new_episode_alerts":false,"yearly_wrap":false,"scraper_quarantine":false}
```

If `social_push` is present, something committed it. Do not delete it
yourself: report it, because that means the owner already flipped it.

---

## 4. Decision table (pre-approved, do not ask)

| Situation | Do this |
|---|---|
| Deploy fails on Docker/bundling | Retry once with `--use-api`; then stop. |
| SQL apply errors halfway | Fix the statement, rerun the whole file (idempotent). |
| Version row `20261203000002` exists but objects are missing | Keep the row, apply the file anyway. |
| Policy is the old Phase 2 expression | Re-apply `20261203000001` once. |
| Policy is any third value | Report, do not change. |
| Peer candidate query returns nothing | Skip 3.9, report why. |
| Friend guard count is 1 in the proof | Report which kind was suppressed; no fix. |
| Auth probe 401 | Stop; token mismatch. Report, never read secrets. |
| Auth probe 500 | Stop; function misconfigured. |
| Transport probe `sent = 0` | One retry, then report failure with `error`. |
| Owner has no enabled token | Report, skip transport probe. |
| `push_settings.sending_enabled = false` | Report, do not enable. |
| `flutter analyze` has warnings only | Continue, list them. |
| Analyze/test failure caused by your edit | Fix once; if still red, revert only your edit and report. |
| Test failure unrelated to this work | Report, continue. |
| `social_push` already true | Leave it, report, still run 3.9 with the flag temporarily false? No: skip 3.9's flag update and run the proof as-is. |
| pnpm/npm wants to install during deploy | Decline; use `--use-api`. |
| Git shows new unexpected changes | Do not clean them; report and continue. |
| Anything unclear about scope | Choose the option that writes less and report it. |

---

## 5. Stop conditions (the only ones)

1. HEAD/branch mismatch, or a frozen file is modified.
2. `supabase functions deploy` fails twice.
3. Auth probe returns 401 or 500 after a correct deploy.
4. `social_push` is still present after the proof rollback.
5. A required live object is missing (`call_edge_function`, `app_secrets`,
   `remote_config`, `admin_push_events`).

Everything else: keep going.

---

## 6. What must not change

- `remote_config.features` outside the rolled-back proof transaction.
- `push_settings`.
- `push-brain` (no edit, no deploy).
- `supabase/config.toml` (it does not exist in this repo; do not create it).
- Any existing migration file or migration version row.
- `friendships`, `dm_threads`, `dm_messages` schema and data (the proof writes
  are rolled back).
- The three staged renames and all Phase 1 client edits.
- `admin_push_events` schema.

---

## 7. Final report (write it and send it)

Write `docs/qa/result-social-push.md` in ASCII, then send the owner a short
Hinglish message with the same facts. Structure:

```
## Part A - Phase 2
policy: <exact expression>
version row: present/absent
counts: accepted N, pending N, blocked N
action: verified only / re-applied

## Part B - Phase 3
migration: applied / failed (exact error)
objects: 3 functions, 2 triggers, 1 table, RLS on, 0 grants to anon/authenticated
push-send: version N, verify_jwt false
client: 3 files + 3 tests
analyze: clean / N warnings
tests: targeted N passed; full suite N passed, N failed (list)

## Verified
- auth probe: HTTP <code> <body>
- trigger proof: friend_request + dm guard rows, N queued, rolled back
- transport probe: ledger id N, sent N, failed N, error "..."
- flag: social_push absent

## Assumed / not proven
- real banner on a phone (no tap test, no second account)
- media_card title path (code path only)
- FriendsPage initial tab is code-verified, not widget-tested
- realtime DELETE under RLS still needs a two-device test

## Not done (by rule)
no commit, no push, no tag, no release, no flag flip, no release build,
no `--tags=live`, no secrets read.

## Next owner action
1. Ship the client (build with the 3 edited files) before turning the flag on.
2. In the admin panel, set features to the merged JSON in section 8.
3. Two-account test: request push, DM push, tap routing, cooldown.
```

Never claim "push is working" unless the transport probe had `sent > 0` and the
ledger row is closed. Otherwise say "implemented, not proven on device".

---

## 8. Owner action - flag on (do not do this yourself)

Do this only after the client build with the three edited files is on the
owner's phone. In the admin panel, edit `remote_config.features` to exactly:

```json
{"watch_party":true,"voice":true,"lossless_audio":false,"discover_daily":false,"offline_downloads":false,"new_episode_alerts":false,"yearly_wrap":false,"scraper_quarantine":false,"social_push":true}
```

Keep all eight existing keys. `admin_set_config` replaces the whole value, so a
partial object would silently disable watch party, voice, and the rest.

Turning it off later: same JSON with `"social_push":false`. It takes effect on
the next event, no redeploy.

After the owner flips it, verify only (read-only):

```sql
select value::jsonb ->> 'social_push' as social_push,
       jsonb_object_keys(value::jsonb) as key
from public.remote_config where key = 'features';
```

Do not run further pushes without being asked.
