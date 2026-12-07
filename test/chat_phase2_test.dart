import 'package:dizzy/services/cloud/remote_config_service.dart';
import 'package:dizzy/services/social/chat_v2_service.dart';
import 'package:dizzy/widgets/social/chat_message_extras.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('feature gate', () {
    tearDown(() => RemoteConfigService.debugSeed({}));

    test('social_chat_v2 is OFF unless the admin flag says true', () {
      RemoteConfigService.debugSeed({});
      expect(ChatV2.enabled, isFalse);
      RemoteConfigService.debugSeed({
        'features': '{"social_chat_v2": false}',
      });
      expect(ChatV2.enabled, isFalse);
      RemoteConfigService.debugSeed({
        'features': '{"social_chat_v2": true}',
      });
      expect(ChatV2.enabled, isTrue);
    });
  });

  group('edit window', () {
    test('allowed inside 15 minutes, refused after', () {
      final created = DateTime(2026, 12, 7, 10, 0);
      expect(
        ChatV2.canEdit(created, now: created.add(const Duration(minutes: 14))),
        isTrue,
      );
      expect(
        ChatV2.canEdit(created, now: created.add(const Duration(minutes: 15))),
        isTrue,
      );
      expect(
        ChatV2.canEdit(
          created,
          now: created.add(const Duration(minutes: 15, seconds: 1)),
        ),
        isFalse,
      );
    });
  });

  group('reply preview', () {
    test('names the sender and clamps to 80 characters', () {
      expect(ChatV2.replyPreviewFor('Asha', ' hello  there '), 'Asha: hello there');
      final long = 'x' * 120;
      final preview = ChatV2.replyPreviewFor('Asha', long);
      expect(preview.startsWith('Asha: '), isTrue);
      expect(preview.endsWith('…'), isTrue);
      expect(preview.length, lessThanOrEqualTo(88));
    });

    test('empty sender falls back to a neutral label', () {
      expect(ChatV2.replyPreviewFor('  ', 'hi'), 'Dizzy member: hi');
    });
  });

  group('seen + mute truth', () {
    final sent = DateTime(2026, 12, 7, 10, 0);

    test('Seen only on proof, never on an unknown cursor', () {
      expect(ChatV2.isSeen(null, sent), isFalse);
      expect(
        ChatV2.isSeen(sent.subtract(const Duration(seconds: 1)), sent),
        isFalse,
      );
      expect(ChatV2.isSeen(sent, sent), isTrue);
      expect(ChatV2.isSeen(sent.add(const Duration(seconds: 5)), sent), isTrue);
    });

    test('muted while muted_until is in the future', () {
      final now = DateTime(2026, 12, 7, 10, 0);
      expect(ChatV2.isMuted(null, now: now), isFalse);
      expect(
        ChatV2.isMuted(now.subtract(const Duration(minutes: 1)), now: now),
        isFalse,
      );
      expect(
        ChatV2.isMuted(now.add(const Duration(hours: 8)), now: now),
        isTrue,
      );
    });
  });

  group('unread summary', () {
    test('parses dm and group rows with mute state', () {
      final map = ChatV2.parseUnreadSummary({
        'dm': [
          {
            'thread_id': 'dm:a_b',
            'unread': 3,
            'last_read_at': '2026-12-07T09:00:00Z',
            'muted_until': '2026-12-07T18:00:00Z',
          },
        ],
        'group': [
          {
            'group_id': 'g-1',
            'unread': 7,
            'last_read_at': null,
            'muted_until': null,
          },
        ],
      });
      expect(map['dm:a_b']!.unread, 3);
      expect(map['dm:a_b']!.kind, 'dm');
      expect(map['dm:a_b']!.lastReadAt, isNotNull);
      expect(map['g-1']!.unread, 7);
      expect(map['g-1']!.kind, 'group');
      expect(map['g-1']!.lastReadAt, isNull);
    });

    test('malformed payload is empty, not an exception', () {
      expect(ChatV2.parseUnreadSummary(null), isEmpty);
      expect(ChatV2.parseUnreadSummary('nope'), isEmpty);
      expect(ChatV2.parseUnreadSummary({'dm': 'nope'}), isEmpty);
    });
  });

  group('reaction aggregation', () {
    test('counts, marks mine, sorts by count then picker order', () {
      final rows = [
        const ChatReaction(messageId: 'm1', userId: 'u1', emoji: '😂'),
        const ChatReaction(messageId: 'm1', userId: 'u2', emoji: '😂'),
        const ChatReaction(messageId: 'm1', userId: 'me', emoji: '❤️'),
        const ChatReaction(messageId: 'm1', userId: 'u3', emoji: '👍'),
        // Another message's row must not leak in: callers pass a per-id list.
      ];
      final out = ChatV2.aggregateReactions(rows, 'me');
      expect(out.map((e) => e.emoji).toList(), ['😂', '❤️', '👍']);
      expect(out.first.count, 2);
      expect(out.first.mine, isFalse);
      expect(out[1].count, 1);
      expect(out[1].mine, isTrue);
      expect(out[2].mine, isFalse);
    });

    test('empty input yields no chips', () {
      expect(ChatV2.aggregateReactions(const [], 'me'), isEmpty);
    });
  });

  group('widgets', () {
    testWidgets('tombstone says Message deleted', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ChatDeletedBody(color: Colors.grey),
          ),
        ),
      );
      expect(find.text('Message deleted'), findsOneWidget);
    });

    testWidgets('reply quote renders the denormalized preview', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ChatReplyQuote(
              text: 'Asha: see you at 8',
              isMe: false,
              ink: Colors.black,
              inkSoft: Colors.grey,
              accent: Colors.red,
            ),
          ),
        ),
      );
      expect(find.text('Asha: see you at 8'), findsOneWidget);
    });

    testWidgets('reaction chip shows count and toggles on tap', (tester) async {
      String? tapped;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatReactionBar(
              summaries: const [
                ReactionSummary(emoji: '❤️', count: 2, mine: true),
              ],
              onToggle: (e) => tapped = e,
              chipColor: Colors.white,
              ink: Colors.black,
              accent: Colors.red,
            ),
          ),
        ),
      );
      expect(find.text('❤️'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      await tester.tap(find.text('❤️'));
      expect(tapped, '❤️');
    });
  });
}
