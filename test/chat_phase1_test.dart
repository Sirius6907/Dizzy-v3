import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/widgets/social/chat_message_list.dart';
import 'package:dizzy/widgets/social/peer_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _M {
  const _M(this.sender, this.at, this.body);
  final String sender;
  final DateTime at;
  final String body;
}

void main() {
  group('buildChatRenderItems', () {
    List<ChatRenderItem<_M>> build(List<_M> msgs) =>
        buildChatRenderItems<_M>(
          msgs,
          senderIdOf: (m) => m.sender,
          timeOf: (m) => m.at,
        );

    test('empty input yields no items', () {
      expect(build(const []), isEmpty);
    });

    test('inserts a day separator before the first message and on day change', () {
      final items = build([
        _M('a', DateTime(2026, 12, 6, 23, 59), 'late'),
        _M('a', DateTime(2026, 12, 7, 0, 1), 'early'),
      ]);
      final kinds = items.map((i) => i.kind).toList();
      expect(kinds, [
        ChatRenderKind.daySeparator,
        ChatRenderKind.message,
        ChatRenderKind.daySeparator,
        ChatRenderKind.message,
      ]);
      expect(items[0].day, DateTime(2026, 12, 6));
      expect(items[2].day, DateTime(2026, 12, 7));
    });

    test('same sender within 5 minutes is one run', () {
      final items = build([
        _M('a', DateTime(2026, 12, 7, 10, 0), 'one'),
        _M('a', DateTime(2026, 12, 7, 10, 4), 'two'),
        _M('a', DateTime(2026, 12, 7, 10, 8), 'three'),
      ]).where((i) => i.kind == ChatRenderKind.message).toList();
      expect(items.map((i) => i.isFirstInRun), [true, false, false]);
      expect(items.map((i) => i.isLastInRun), [false, false, true]);
    });

    test('gap over 5 minutes or sender change breaks the run', () {
      final items = build([
        _M('a', DateTime(2026, 12, 7, 10, 0), 'one'),
        _M('a', DateTime(2026, 12, 7, 10, 6), 'six minutes later'),
        _M('b', DateTime(2026, 12, 7, 10, 7), 'reply'),
      ]).where((i) => i.kind == ChatRenderKind.message).toList();
      expect(items.map((i) => i.isFirstInRun), [true, true, true]);
      expect(items.map((i) => i.isLastInRun), [true, true, true]);
    });
  });

  group('formatters', () {
    test('clock is h:mm am/pm', () {
      expect(formatChatClock(DateTime(2026, 1, 1, 0, 5)), '12:05 am');
      expect(formatChatClock(DateTime(2026, 1, 1, 12, 5)), '12:05 pm');
      expect(formatChatClock(DateTime(2026, 1, 1, 13, 7)), '1:07 pm');
    });

    test('day labels: Today / Yesterday / date', () {
      final now = DateTime(2026, 12, 7, 15, 0);
      expect(formatChatDayLabel(DateTime(2026, 12, 7), now: now), 'Today');
      expect(
        formatChatDayLabel(DateTime(2026, 12, 6), now: now),
        'Yesterday',
      );
      expect(
        formatChatDayLabel(DateTime(2026, 11, 30), now: now),
        '30 Nov 2026',
      );
    });
  });

  group('avatar rules', () {
    test('only http(s) counts as a network picture', () {
      expect(isNetworkAvatarUrl('https://example.com/a.png'), isTrue);
      expect(isNetworkAvatarUrl('http://example.com/a.png'), isTrue);
      expect(isNetworkAvatarUrl('?'), isFalse);
      expect(isNetworkAvatarUrl('default'), isFalse);
      expect(isNetworkAvatarUrl('/data/user/0/photo.jpg'), isFalse);
      expect(isNetworkAvatarUrl(null), isFalse);
      expect(isNetworkAvatarUrl(''), isFalse);
    });

    testWidgets('preset token renders as the label', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: PeerAvatar(avatarUrl: '🔥', fallbackName: 'Asha', radius: 20),
        ),
      );
      expect(find.text('🔥'), findsOneWidget);
    });

    testWidgets('no picture falls back to the name initial', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: PeerAvatar(avatarUrl: null, fallbackName: 'Asha', radius: 20),
        ),
      );
      expect(find.text('A'), findsOneWidget);
    });

    testWidgets('device-local path never becomes a network image', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: PeerAvatar(
            avatarUrl: '/data/user/0/photo.jpg',
            fallbackName: 'Asha',
            radius: 20,
          ),
        ),
      );
      expect(find.text('A'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('seedResolvedMatches', () {
    test('search results fill name, display name and avatar caches', () {
      const uid = 'seed-test-uid-1';
      DizzySocialService.seedResolvedMatches(const [
        DizzyUserMatch(
          userId: uid,
          username: 'asha',
          displayName: 'Asha R',
          avatarUrl: 'https://example.com/asha.png',
        ),
      ]);
      expect(DizzySocialService.usernameFor(uid), 'asha');
      expect(DizzySocialService.displayNameFor(uid), 'Asha R');
      expect(
        DizzySocialService.avatarFor(uid),
        'https://example.com/asha.png',
      );
    });
  });
}
