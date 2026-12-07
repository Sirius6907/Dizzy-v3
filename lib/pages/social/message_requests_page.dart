import 'dart:async';

import 'package:flutter/material.dart';

import 'package:dizzy/design/dizzy_tactile.dart';
import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/design/prism_tokens.dart';
import 'package:dizzy/services/cloud/cloud_client.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/services/social/message_requests_service.dart';
import 'package:dizzy/widgets/common/notify.dart';
import 'package:dizzy/widgets/social/peer_avatar.dart';

import '../../services/theme/app_theme_service.dart';

/// Phase 4 (100x P6) — stranger DMs wait here instead of the main inbox.
class MessageRequestsPage extends StatefulWidget {
  const MessageRequestsPage({super.key});

  @override
  State<MessageRequestsPage> createState() => _MessageRequestsPageState();
}

class _MessageRequestsPageState extends State<MessageRequestsPage> {
  List<MessageRequest> _requests = const [];
  bool _loading = true;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final rows = await MessageRequestsService.loadIncoming();
    if (!mounted) return;
    setState(() {
      _requests = rows;
      _loading = false;
    });
    if (rows.isNotEmpty) {
      await DizzySocialService.resolveUsernames(
        rows.map((r) => r.peerFor(_myUid)),
      );
    }
  }

  String get _myUid => CloudClient.isReady
      ? CloudClient.db.auth.currentUser?.id ?? ''
      : '';

  Future<void> _act(MessageRequest request, String state) async {
    if (_busy.contains(request.threadId)) return;
    setState(() => _busy.add(request.threadId));
    final ok = state == 'blocked'
        ? await MessageRequestsService.blockRequest(
            request.threadId,
            request.requesterId,
          )
        : await MessageRequestsService.setState(request.threadId, state);
    if (!mounted) return;
    setState(() {
      _busy.remove(request.threadId);
      if (ok) {
        _requests = _requests
            .where((r) => r.threadId != request.threadId)
            .toList();
      }
    });
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't update that request — check net, then try again.",
        tone: NotifyTone.warn,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;

    return Scaffold(
      backgroundColor: palette.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: palette.appBarBackgroundColor,
        surfaceTintColor: Colors.transparent,
        title: Text(
          'Message requests',
          style: TextStyle(color: ink, fontWeight: FontWeight.w800),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _loading
            ? const Center(child: CircularProgressIndicator(strokeWidth: 2.2))
            : _requests.isEmpty
            ? ListView(
                children: [
                  const SizedBox(height: 120),
                  Center(
                    child: Text(
                      'No requests right now.',
                      style: TextStyle(color: inkSoft, fontSize: 13),
                    ),
                  ),
                ],
              )
            : ListView.separated(
                padding: const EdgeInsets.all(DizzySpace.md),
                itemCount: _requests.length,
                separatorBuilder: (_, __) =>
                    const SizedBox(height: DizzySpace.sm),
                itemBuilder: (context, i) {
                  final request = _requests[i];
                  final peer = request.peerFor(_myUid);
                  final name = DizzySocialService.displayNameFor(peer);
                  final busy = _busy.contains(request.threadId);
                  return Container(
                    padding: const EdgeInsets.all(DizzySpace.sm),
                    decoration: BoxDecoration(
                      color: isLight
                          ? PrismLight.raisedTop
                          : PrismDark.raised,
                      borderRadius: BorderRadius.circular(DizzyRadius.md),
                      border: Border.all(
                        color: isLight
                            ? PrismLight.borderSubtle
                            : Colors.white.withValues(alpha: 0.08),
                      ),
                    ),
                    child: Row(
                      children: [
                        PeerAvatar(
                          avatarUrl: DizzySocialService.avatarFor(peer),
                          fallbackName: name,
                          radius: 20,
                          textColor: ink,
                        ),
                        const SizedBox(width: DizzySpace.sm),
                        Expanded(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: ink,
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _act(request, 'accepted'),
                          child: const Text('Accept'),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _act(request, 'deleted'),
                          child: Text(
                            'Delete',
                            style: TextStyle(color: inkSoft),
                          ),
                        ),
                        TextButton(
                          onPressed: busy
                              ? null
                              : () => _act(request, 'blocked'),
                          child: const Text(
                            'Block',
                            style: TextStyle(color: DizzyGlow.red),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }
}
