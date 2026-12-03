import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// P7 (v1.3.8) follow-up: the taste roll-up must not be trained on failed
/// playback rows.
///
/// v1.3.8 writes per-source and terminal playback failures as `user_events`
/// rows with `kind = 'play'` and `meta.ok = false`. Those rows carry the same
/// entity_id / title / genres as a success, and a `play` weighs 3.0, so an
/// unfiltered roll-up inflates both title_scores and genre_scores for the
/// titles that fail most.
///
/// This test pins the fix statically (no Supabase, no network): the predicate
/// must exist, must sit inside the `weighted` CTE, and must keep legacy rows
/// (no meta.ok) while dropping explicit failures.
const _migration =
    'supabase/migrations/20261202000002_taste_rollup_skip_failures.sql';

String _loadSql() {
  final f = File(_migration);
  expect(
    f.existsSync(),
    isTrue,
    reason: 'missing $_migration - the roll-up filter would not ship',
  );
  return f.readAsStringSync();
}

/// Mirrors the SQL predicate `(meta->>'ok') is distinct from 'false'`:
/// an absent key keeps the row, `true` keeps it, only explicit `false` drops.
bool _keptByRollup(Map<String, dynamic> meta) => meta['ok'] != false;

void main() {
  group('taste roll-up skips playback failures', () {
    test('migration file exists and defines the function', () {
      final sql = _loadSql();
      expect(
        sql,
        contains('create or replace function public.refresh_taste_profile'),
      );
    });

    test('failure filter is present inside the weighted CTE', () {
      final sql = _loadSql();
      const predicate = "(e.meta->>'ok') is distinct from 'false'";
      expect(sql, contains(predicate));

      final weightedAt = sql.indexOf('with weighted as (');
      final genreScoresAt = sql.indexOf('genre_scores as (');
      // The header comment quotes the predicate too, so only search inside
      // the function body, after the weighted CTE has started.
      final predicateAt = sql.indexOf(predicate, weightedAt);

      expect(weightedAt, greaterThanOrEqualTo(0), reason: 'weighted CTE missing');
      expect(genreScoresAt, greaterThan(weightedAt),
          reason: 'genre_scores must follow the weighted CTE');
      expect(
        predicateAt,
        allOf(greaterThan(weightedAt), lessThan(genreScoresAt)),
        reason: 'predicate must be inside the weighted CTE where clause, '
            'not somewhere else in the file',
      );
    });

    test('predicate cannot be a boolean cast that could throw', () {
      final sql = _loadSql();
      // Text comparison only. A `(meta->>'ok')::boolean` form would raise on
      // legacy rows or any unexpected value.
      expect(sql, isNot(contains("(e.meta->>'ok')::boolean")));
    });

    test('grants are re-stated so apply does not drop access', () {
      final sql = _loadSql();
      expect(
        sql,
        contains('revoke all on function public.refresh_taste_profile(uuid)'),
      );
      expect(
        sql,
        contains(
          'grant execute on function public.refresh_taste_profile(uuid) '
          'to authenticated, service_role',
        ),
      );
    });

    test('keep predicate: legacy rows survive, explicit failures drop', () {
      // Legacy rows written before v1.3.8 carry no meta.ok at all. Erasing
      // them would wipe 90 days of real history for every existing user.
      expect(_keptByRollup(<String, dynamic>{}), isTrue,
          reason: 'no meta.ok -> legacy play, must count');
      expect(_keptByRollup(<String, dynamic>{'ok': true}), isTrue,
          reason: 'success row must count');
      expect(_keptByRollup(<String, dynamic>{'ok': false}), isFalse,
          reason: 'failure row must be excluded');
      expect(
        _keptByRollup(<String, dynamic>{'ok': false, 'reason': 'timeout'}),
        isFalse,
        reason: 'a failure with a reason is still a failure',
      );
    });
  });
}
