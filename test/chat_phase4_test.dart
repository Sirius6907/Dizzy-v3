import 'package:dizzy/services/social/chat_v2_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  tearDown(ChatV2.resetAvailabilityForTest);

  group('formatRelativeSeen', () {
    final now = DateTime(2026, 12, 7, 12, 0);

    test('fresh instants read as active now', () {
      expect(
        ChatV2.formatRelativeSeen(now.subtract(const Duration(seconds: 10)), now: now),
        'Active now',
      );
      expect(ChatV2.formatRelativeSeen(null, now: now), isNull);
    });

    test('minutes / hours / days wording', () {
      expect(
        ChatV2.formatRelativeSeen(now.subtract(const Duration(minutes: 12)), now: now),
        'Active 12m ago',
      );
      expect(
        ChatV2.formatRelativeSeen(now.subtract(const Duration(hours: 3)), now: now),
        'Active 3h ago',
      );
      expect(
        ChatV2.formatRelativeSeen(now.subtract(const Duration(days: 2)), now: now),
        'Active 2d ago',
      );
    });
  });

  group('throttled send RPCs', () {
    test('rate_limited is a hard false, missing function falls back once', () async {
      var calls = 0;
      ChatV2.debugRpc = (name, params) async {
        calls++;
        throw const PostgrestException(message: 'rate_limited', code: 'P0001');
      };
      final refused = await ChatV2.trySendDmRpc(
        threadId: 'dm:x',
        clientMsgId: '11111111-1111-1111-1111-111111111111',
        kind: 'text',
        body: 'hi',
      );
      expect(refused, isFalse);
      expect(calls, 1);

      // Hard refusal must NOT poison the session: the next send still tries.
      ChatV2.debugRpc = (name, params) async {
        calls++;
        return 'ok-id';
      };
      final sent = await ChatV2.trySendDmRpc(
        threadId: 'dm:x',
        clientMsgId: '22222222-2222-2222-2222-222222222222',
        kind: 'text',
        body: 'hi again',
      );
      expect(sent, isTrue);
      expect(calls, 2);
    });

    test('missing RPC caches negative and returns null (fallback path)', () async {
      var calls = 0;
      ChatV2.debugRpc = (name, params) async {
        calls++;
        throw const PostgrestException(
          message:
              'Could not find the function public.send_dm_message(...) in the schema cache',
          code: 'PGRST202',
        );
      };
      expect(
        await ChatV2.trySendDmRpc(
          threadId: 'dm:x',
          clientMsgId: '33333333-3333-3333-3333-333333333333',
          kind: 'text',
          body: 'hi',
        ),
        isNull,
      );
      expect(
        await ChatV2.trySendGroupRpc(
          groupId: 'grp:x',
          clientMsgId: '44444444-4444-4444-4444-444444444444',
          kind: 'text',
          body: 'hi',
        ),
        isNull,
      );
      expect(calls, 1); // second call served by the negative cache
    });

    test('group RPC sends reply fields through', () async {
      Map<String, dynamic>? seen;
      ChatV2.debugRpc = (name, params) async {
        seen = params;
        return 'ok';
      };
      final ok = await ChatV2.trySendGroupRpc(
        groupId: 'grp:x',
        clientMsgId: '55555555-5555-5555-5555-555555555555',
        kind: 'text',
        body: 'reply',
        replyToId: '66666666-6666-6666-6666-666666666666',
        replyPreview: 'Asha: orig',
      );
      expect(ok, isTrue);
      expect(seen?['p_reply_to_id'], '66666666-6666-6666-6666-666666666666');
      expect(seen?['p_reply_preview'], 'Asha: orig');
    });
  });

  group('peerLastSeen + discovery', () {
    test('parses the RPC scalar and discovery rows', () async {
      ChatV2.debugRpc = (name, params) async {
        if (name == 'peer_last_seen') return '2026-12-07T11:50:00Z';
        if (name == 'discover_taste_peers') {
          return [
            {
              'user_id': 'u-tara',
              'username': 'tara',
              'display_name': 'Tara',
              'avatar_path': 'u-tara/1.jpg',
              'shared_genres': 2,
              'shared_langs': 1,
            },
          ];
        }
        return [
          {
            'user_id': 'u-x',
            'username': 'xavier',
            'display_name': '',
            'avatar_path': null,
            'mutual_count': 3,
          },
        ];
      };
      expect(
        await ChatV2.peerLastSeen('u-farhan'),
        DateTime.parse('2026-12-07T11:50:00Z'),
      );
      final taste = await ChatV2.discoverTastePeers();
      expect(taste, hasLength(1));
      expect(taste.first.username, 'tara');
      expect(taste.first.sharedGenres, 2);
      expect(taste.first.avatarPath, 'u-tara/1.jpg');
      final fof = await ChatV2.discoverFriendsOfFriends();
      expect(fof.single.mutualCount, 3);
    });
  });
}
