import 'dart:async';

import 'package:dizzy/pages/social/direct_message_page.dart';
import 'package:dizzy/pages/social/group_chat_page.dart';
import 'package:dizzy/services/cloud/remote_config_service.dart';
import 'package:dizzy/services/social/chat_v2_service.dart';
import 'package:dizzy/services/social/dizzy_group_service.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/services/social/social_hub_service.dart';
import 'package:dizzy/widgets/social/chat_message_extras.dart';
import 'package:dizzy/widgets/social/chat_screen_harness.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

DizzyDirectMessage _dm({
  String id = 'm1',
  String senderId = 'peer',
  String body = 'hello',
  String? replyToId,
  String? replyPreview,
  DateTime? deletedAt,
  DateTime? createdAt,
  String? clientMsgId,
}) => DizzyDirectMessage(
  id: id,
  threadId: 'dm:me_peer',
  senderId: senderId,
  clientMsgId: clientMsgId ?? 'c-$id',
  kind: 'text',
  body: body,
  createdAt: createdAt ?? DateTime.now().subtract(const Duration(minutes: 1)),
  deletedAt: deletedAt,
  replyToId: replyToId,
  replyPreview: replyPreview,
);

DizzyGroupMessage _gm({
  String id = 'g1',
  String senderId = 'peer',
  String body = 'hello group',
  DateTime? deletedAt,
}) => DizzyGroupMessage(
  id: id,
  groupId: 'grp:test',
  senderId: senderId,
  clientMsgId: 'c-$id',
  kind: 'text',
  body: body,
  createdAt: DateTime.now().subtract(const Duration(minutes: 1)),
  deletedAt: deletedAt,
);

Future<void> _pumpDm(
  WidgetTester tester,
  DmScreenHarness harness,
) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: DirectMessagePage(
        recipientUid: 'peer',
        recipientUsername: 'Peer',
        harness: harness,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _pumpGroup(
  WidgetTester tester,
  GroupScreenHarness harness,
) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: GroupChatPage(
        groupId: 'grp:test',
        groupName: 'Movie Night',
        harness: harness,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    ChatV2.resetAvailabilityForTest();
    RemoteConfigService.debugSeed({});
    SocialHubService.dmUnread.value = 0;
    SocialHubService.groupUnread.value = 0;
    SocialHubService.totalUnread.value = 0;
  });

  tearDown(() {
    ChatV2.resetAvailabilityForTest();
    RemoteConfigService.debugSeed({});
  });

  group('DM — flag OFF parity', () {
    testWidgets('renders Phase-1 UI only: no reactions, Seen, reply or edit',
        (tester) async {
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [
            _dm(
              id: 'mine',
              senderId: 'me',
              body: 'my message',
              createdAt: DateTime.now().subtract(const Duration(minutes: 2)),
            ),
            _dm(
              id: 'theirs',
              body: 'their message',
              replyPreview: 'Peer: earlier',
              replyToId: 'mine',
            ),
          ],
          peerReadAt: DateTime.now(),
          reactions: {
            'theirs': [
              const ChatReaction(
                messageId: 'theirs',
                userId: 'peer',
                emoji: '❤️',
              ),
            ],
          },
        ),
      );

      expect(find.text('my message'), findsOneWidget);
      expect(find.text('their message'), findsOneWidget);
      expect(find.byType(ChatReactionBar), findsNothing);
      expect(find.byType(ChatReplyQuote), findsNothing);
      expect(find.textContaining('Seen'), findsNothing);
      expect(find.byTooltip('Send picture'), findsNothing);
      expect(find.byTooltip('Mute'), findsNothing);

      await tester.longPress(find.text('their message'));
      await tester.pumpAndSettle();
      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Reply'), findsNothing);
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete message'), findsNothing);
      expect(find.text('Report'), findsNothing);
    });
  });

  group('DM — flag ON', () {
    setUp(() {
      RemoteConfigService.debugSeed({
        'features': '{"social_chat_v2": true}',
      });
      expect(ChatV2.enabled, isTrue);
    });

    testWidgets('reply header renders and tapping it flashes the parent',
        (tester) async {
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [
            _dm(id: 'parent', body: 'original words'),
            _dm(
              id: 'reply',
              senderId: 'me',
              body: 'answer words',
              replyToId: 'parent',
              replyPreview: 'Peer: original words',
            ),
          ],
        ),
      );

      expect(find.text('Peer: original words'), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-flash-parent')), findsNothing);

      await tester.tap(find.text('Peer: original words'));
      // The bubble's double-tap recogniser holds the single tap until the
      // arena resolves; advance past it without passing the 600 ms flash.
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('dm-flash-parent')), findsOneWidget);
      expect(find.text('answer words'), findsOneWidget);
      // Let the 600 ms flash timer fire before the tree is torn down.
      await tester.pump(const Duration(milliseconds: 700));
    });

    testWidgets('cold-start receipt shows Seen on my last message',
        (tester) async {
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [
            _dm(
              id: 'mine',
              senderId: 'me',
              body: 'did you see this',
              createdAt: DateTime.now().subtract(const Duration(minutes: 3)),
            ),
          ],
          peerReadAt: DateTime.now(),
        ),
      );

      expect(find.textContaining('Seen'), findsOneWidget);
    });

    testWidgets('Broadcast seen updates the tick without a reload',
        (tester) async {
      final seen = ValueNotifier<DateTime?>(null);
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [_dm(id: 'mine', senderId: 'me', body: 'ping')],
          peerSeen: seen,
        ),
      );
      expect(find.textContaining('Seen'), findsNothing);

      seen.value = DateTime.now();
      await tester.pumpAndSettle();
      expect(find.textContaining('Seen'), findsOneWidget);
      seen.dispose();
    });

    testWidgets('reaction toggle shows emoji + count and reverts on tap',
        (tester) async {
      var toggled = 0;
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [_dm(id: 'm1', body: 'react to me')],
          reactions: {
            'm1': [
              const ChatReaction(messageId: 'm1', userId: 'peer', emoji: '❤️'),
            ],
          },
          toggleReaction: ({
            required String messageId,
            required String emoji,
            required bool mine,
          }) async {
            toggled++;
            return !mine;
          },
        ),
      );

      expect(find.text('❤️'), findsOneWidget); // existing chip, count 1
      await tester.longPress(find.text('react to me'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('❤️').last); // picker inside the sheet
      await tester.pumpAndSettle();

      expect(toggled, 1);
      expect(find.text('2'), findsOneWidget); // peer + mine

      // Toggling from the picker again removes my reaction.
      await tester.longPress(find.text('react to me'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('❤️').last);
      await tester.pumpAndSettle();
      expect(toggled, 2);
      expect(find.text('2'), findsNothing);
    });

    testWidgets('Edit is offered only inside the 15-minute window',
        (tester) async {
      var edited = 0;
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [
            _dm(
              id: 'old',
              senderId: 'me',
              body: 'too old to edit',
              createdAt: DateTime.now().subtract(const Duration(minutes: 20)),
            ),
            _dm(
              id: 'fresh',
              senderId: 'me',
              body: 'fix a typo',
              createdAt: DateTime.now().subtract(const Duration(minutes: 2)),
            ),
          ],
          edit: (id, body) async {
            edited++;
            return true;
          },
        ),
      );

      await tester.longPress(find.text('too old to edit'));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsNothing);
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();

      await tester.longPress(find.text('fix a typo'));
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(find.text('Editing message'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'fixed typo');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(edited, 1);
      expect(find.text('fixed typo'), findsOneWidget);
      expect(find.text('too old to edit'), findsOneWidget);
      expect(find.textContaining('edited'), findsWidgets);
    });

    testWidgets('tombstone renders, and realtime UPDATE/DELETE land in place',
        (tester) async {
      final events = StreamController<DmRealtimeEvent>.broadcast();
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [
            _dm(id: 'stay', body: 'will be deleted by peer'),
            _dm(id: 'gone', body: 'will hard delete'),
          ],
          realtimeEvents: events.stream,
        ),
      );

      expect(find.text('will be deleted by peer'), findsOneWidget);
      expect(find.text('will hard delete'), findsOneWidget);

      events.add(
        DmRealtimeEvent.update(
          _dm(
            id: 'stay',
            body: '',
            deletedAt: DateTime.now(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Message deleted'), findsOneWidget);
      expect(find.text('will be deleted by peer'), findsNothing);

      events.add(const DmRealtimeEvent.delete('gone'));
      await tester.pumpAndSettle();
      expect(find.text('will hard delete'), findsNothing);
      await events.close();
    });

    testWidgets('mute action writes state and unmute restores the label',
        (tester) async {
      final states = <DateTime?>[];
      await _pumpDm(
        tester,
        DmScreenHarness(
          messages: [_dm(id: 'm1', body: 'hello')],
          setMuted: (until) async {
            states.add(until);
            return true;
          },
        ),
      );

      await tester.tap(find.byTooltip('Mute'));
      await tester.pumpAndSettle();
      expect(states.length, 1);
      expect(states.first, isNotNull);
      expect(find.byTooltip('Unmute'), findsOneWidget);

      await tester.tap(find.byTooltip('Unmute'));
      await tester.pumpAndSettle();
      expect(states.length, 2);
      expect(states.last, isNull);
      expect(find.byTooltip('Mute'), findsOneWidget);
    });
  });

  group('Group — flag ON', () {
    setUp(() {
      RemoteConfigService.debugSeed({
        'features': '{"social_chat_v2": true}',
      });
    });

    testWidgets('tombstone + realtime UPDATE/DELETE update the list',
        (tester) async {
      final events = StreamController<GroupRealtimeEvent>.broadcast();
      await _pumpGroup(
        tester,
        GroupScreenHarness(
          messages: [
            _gm(id: 'stay', body: 'group message alive'),
            _gm(id: 'gone', body: 'group message doomed'),
          ],
          realtimeEvents: events.stream,
        ),
      );

      expect(find.text('group message alive'), findsOneWidget);
      expect(find.text('group message doomed'), findsOneWidget);

      events.add(
        GroupRealtimeEvent.update(
          _gm(id: 'stay', body: '', deletedAt: DateTime.now()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Message deleted'), findsOneWidget);
      expect(find.text('group message alive'), findsNothing);

      events.add(const GroupRealtimeEvent.delete('gone'));
      await tester.pumpAndSettle();
      expect(find.text('group message doomed'), findsNothing);
      await events.close();
    });

    testWidgets('reaction toggle renders count and mine', (tester) async {
      await _pumpGroup(
        tester,
        GroupScreenHarness(
          messages: [_gm(id: 'g1', body: 'group react')],
          reactions: {
            'g1': [
              const ChatReaction(messageId: 'g1', userId: 'peer', emoji: '😂'),
            ],
          },
          toggleReaction: ({
            required String messageId,
            required String emoji,
            required bool mine,
          }) async => !mine,
        ),
      );

      await tester.longPress(find.text('group react'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('😂').last);
      await tester.pumpAndSettle();
      expect(find.text('2'), findsOneWidget);
    });
  });

  group('unread badge + old schema', () {
    test('muted thread badge is zero and unmuting restores it', () async {
      RemoteConfigService.debugSeed({
        'features': '{"social_chat_v2": true}',
      });
      ChatV2.testUnreadSummary = {
        'dm:x': ChatUnread(
          id: 'dm:x',
          unread: 3,
          mutedUntil: DateTime.now().add(const Duration(hours: 8)),
        ),
      };
      await SocialHubService.refreshTotal();
      expect(SocialHubService.dmUnread.value, 0);

      ChatV2.testUnreadSummary = {
        'dm:x': const ChatUnread(id: 'dm:x', unread: 3),
      };
      await SocialHubService.refreshTotal();
      expect(SocialHubService.dmUnread.value, 3);
    });

    test('flag OFF ignores the server summary (local cursor path)', () async {
      RemoteConfigService.debugSeed({});
      ChatV2.testUnreadSummary = {
        'dm:x': const ChatUnread(id: 'dm:x', unread: 5),
      };
      await SocialHubService.refreshTotal();
      expect(SocialHubService.dmUnread.value, 0);
    });

    test('missing RPC degrades to null/[] once, without throwing', () async {
      var calls = 0;
      ChatV2.debugRpc = (name, params) async {
        calls++;
        throw Exception('function "$name" does not exist');
      };

      expect(await ChatV2.unreadSummary(), isNull);
      expect(await ChatV2.unreadSummary(), isNull); // negative cache
      expect(calls, 1);

      expect(await ChatV2.dmPeerReadAt('dm:x', 'peer'), isNull);
      expect(await ChatV2.dmPeerReadAt('dm:x', 'peer'), isNull);
      expect(calls, 2);
      expect(await ChatV2.loadDmReactions(['m1']), isEmpty);
    });
  });
}
