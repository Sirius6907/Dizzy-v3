import 'package:dizzy/pages/social/friends_page.dart';
import 'package:dizzy/services/notification/notification_inbox.dart';
import 'package:dizzy/services/notification/notification_prefs.dart';
import 'package:dizzy/services/notification/push_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('group routing', () {
    test('an explicit group route beats the sender uid', () {
      final r = PushRoute.resolve(
        route: 'group',
        senderUid: '3c801c8b-b94f-46f5-a001-8eeb2b220bdd',
        senderName: 'ana',
        groupId: 'grp-7',
        groupName: 'Friday',
      );
      expect(r.target, PushTarget.group);
      expect(r.threadId, 'grp-7');
      expect(r.label, 'Friday');
      expect(r.threadKey, 'group:grp-7');
    });

    test('a group route without a group id falls back to the sender', () {
      final r = PushRoute.resolve(route: 'group', senderUid: 'uid-1');
      expect(r.target, PushTarget.dm);
    });
  });

  group('lock-screen preview preference', () {
    test('defaults off and survives a JSON round trip', () {
      const gate = NotificationGate();
      expect(gate.hidePreview, isFalse);
      final back = NotificationGate.fromJson(
        gate.copyWith(hidePreview: true).toJson(),
      );
      expect(back.hidePreview, isTrue);
    });
  });

  group('tap receipt parity (T4)', () {
    test('a stored center row resolves like the banner it came from', () {
      final item = InboxItem.fromJson({
        'id': 'p1',
        'title': '@ana wants to be friends',
        'body': 'Tap to accept or skip.',
        'kind': 'social',
        'at': 1,
        'data': {
          'route': 'friends_requests',
          'sender_uid': 'u1',
          'sender_name': 'ana',
        },
      });
      expect(item.route.target, PushTarget.friends);
    });
  });

  testWidgets('a friend-request push opens Friends on Requests', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: FriendsPage(initialTab: 1)),
    );
    await tester.pump();
    final bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.controller?.index, 1);
  });

  testWidgets('a tab index outside 0..2 is clamped', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: FriendsPage(initialTab: 9)),
    );
    await tester.pump();
    final bar = tester.widget<TabBar>(find.byType(TabBar));
    expect(bar.controller?.index, 2);
  });
}
