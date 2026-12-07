import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:dizzy/design/dizzy_tactile.dart';
import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/design/prism_tokens.dart';
import 'package:dizzy/services/cloud/cloud_client.dart';
import 'package:dizzy/services/cloud/watch_party_service.dart';
import 'package:dizzy/services/social/dizzy_friend_service.dart';
import 'package:dizzy/services/social/dizzy_group_service.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/services/social/social_hub_service.dart';
import 'package:dizzy/services/social/presence_service.dart';
import 'package:dizzy/services/messaging/dm_outbox.dart';
import 'package:dizzy/services/messaging/group_outbox.dart';
import 'dart:convert';
import 'package:dizzy/services/social/chat_v2_service.dart';
import 'package:dizzy/services/social/media_upload_service.dart';
import 'package:dizzy/services/social/message_report_service.dart';
import 'package:dizzy/widgets/social/chat_image_bubble.dart';
import 'package:dizzy/widgets/social/chat_gif_picker.dart';
import 'package:dizzy/widgets/social/chat_voice_bubble.dart';
import 'package:dizzy/services/social/voice_note_service.dart';
import 'package:dizzy/widgets/social/chat_message_extras.dart';
import 'package:dizzy/widgets/social/chat_screen_harness.dart';
import 'package:dizzy/widgets/social/chat_message_list.dart';
import 'package:dizzy/widgets/social/peer_avatar.dart';
import 'package:dizzy/services/push/active_thread.dart';
import 'package:dizzy/widgets/prism/prism_card.dart';
import 'package:dizzy/widgets/tactile/dizzy_tactile_button.dart';

import '../../services/theme/app_theme_service.dart';
import '../../widgets/common/notify.dart';
import '../settings/watch_party_page.dart';

/// Loads a group's history. Injectable for tests.
typedef GroupHistoryLoader =
    Future<List<DizzyGroupMessage>> Function(String groupId);

/// Sends a group message. Injectable for tests.
typedef GroupSender =
    Future<bool> Function({
      required String groupId,
      required String body,
      String kind,
      String? mediaRef,
    });

/// Group chat — text + Watch Together cards, live roster, join code.
///
/// Same discipline as [DirectMessagePage]: history + realtime share one
/// source of truth, ids dedupe, and every failure keeps the screen usable.
class GroupChatPage extends StatefulWidget {
  const GroupChatPage({
    super.key,
    required this.groupId,
    required this.groupName,
    this.memberCount = 0,
    this.isOwner = false,
    this.loadHistory,
    this.send,
    this.harness,
  });

  final String groupId;
  final String groupName;
  final int memberCount;
  final bool isOwner;

  /// Test seams. Default to the live service.
  final GroupHistoryLoader? loadHistory;
  final GroupSender? send;

  /// Test-only seam (null in production): full screen state injection.
  final GroupScreenHarness? harness;

  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage> {
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<DizzyGroupMessage> _messages = [];

  /// History, realtime and retries can all deliver the same row.
  final Set<String> _knownIds = {};

  List<DizzyGroupMember> _roster = const [];
  String? _myUid;
  bool _sending = false;
  bool _partyBusy = false;
  int _newBelow = 0;
  final Set<String> _animSeen = <String>{};
  ChatEphemeralPresence? _presence;
  String _outboxSig = '';
  bool _searchOpen = false;
  String _searchQuery = '';

  RealtimeChannel? _channel;
  RealtimeChannel? _rosterChannel;
  RealtimeChannel? _reactionChannel;

  /// Phase 2 surfaces are OFF unless the admin flag is explicitly true.
  bool _chatV2 = false;
  DateTime? _mutedUntil;
  DizzyGroupMessage? _replyTo;
  DizzyGroupMessage? _editing;
  final Map<String, List<ChatReaction>> _reactionRows = {};
  final Set<String> _reactionIds = {};
  final Map<String, GlobalKey> _messageKeys = {};
  String? _flashId;
  bool _uploadingMedia = false;
  bool _recording = false;
  int _recordSecs = 0;
  Timer? _recordTimer;
  StreamSubscription<double>? _ampSub;
  final List<double> _amps = <double>[];
  bool _loadingOlder = false;
  bool _hasMore = true;
  StreamSubscription<GroupRealtimeEvent>? _harnessSub;

  @override
  void initState() {
    super.initState();
    _chatV2 = ChatV2.enabled;
    _myUid = widget.harness?.myUid ?? DizzyFriendService.myUid;
    ActiveThread.enter('group:${widget.groupId}');
    DizzySocialService.resolvedNames.addListener(_onNamesResolved);
    unawaited(_loadHistory());
    unawaited(_loadRoster());
    _subscribe();
    // Phase 3 completion: persistent group outbox (mirrors the DM one).
    // Test-seam pages (harness/send injected) keep their direct path and
    // must not spawn the app-level scheduler timer.
    if (widget.harness == null &&
        widget.send == null &&
        widget.loadHistory == null) {
      GroupOutbox.entries.addListener(_onGroupOutboxChanged);
      unawaited(GroupOutbox.load());
      // The periodic scheduler lives in main.dart's boot (like the DM
      // outbox's) — starting it here would leak a pending timer into any
      // host that merely opens a group, tests included.
      unawaited(GroupOutbox.flush(send: _sendGroupEntry));
    }
    // Phase 1 (100x P3): typing presence over Broadcast, zero rows.
    if (widget.groupId.isNotEmpty && _myUid != null) {
      _presence = ChatEphemeralPresence(
        channelName: 'chat-ephemeral-group:${widget.groupId}',
        myUid: _myUid!,
      )..start();
    }
  }

  void _onNamesResolved() {
    if (mounted) setState(() {});
  }

  Future<void> _loadHistory() async {
    final harness = widget.harness;
    if (harness != null) {
      _applyHarness(harness);
      return;
    }
    if (widget.groupId.isEmpty) return;
    final loader = widget.loadHistory ?? DizzyGroupService.loadMessages;
    final history = await loader(widget.groupId);
    if (!mounted || history.isEmpty) return;
    setState(() {
      _messages
        ..clear()
        ..addAll(history);
      for (final m in _messages) {
        _remember(m);
      }
    });
    unawaited(
      DizzyGroupService.resolveNames(history.map((m) => m.senderId)),
    );
    _scrollToEnd();
    // Opening the chat clears its hub badge through the newest message.
    DateTime? latest;
    for (final m in history) {
      if (latest == null || m.createdAt.isAfter(latest)) latest = m.createdAt;
    }
    unawaited(
      SocialHubService.markGroupRead(widget.groupId, through: latest),
    );
    if (_chatV2) {
      unawaited(_loadReactions());
      unawaited(ChatV2.markGroupRead(widget.groupId));
      unawaited(_loadMuteState());
    }
  }

  void _applyHarness(GroupScreenHarness harness) {
    setState(() {
      _messages
        ..clear()
        ..addAll(harness.messages);
      for (final m in _messages) {
        _remember(m);
      }
      _mutedUntil = harness.mutedUntil;
      _reactionRows.clear();
      harness.reactions.forEach((id, rows) {
        _reactionRows[id] = List<ChatReaction>.of(rows);
      });
      _reactionIds
        ..clear()
        ..addAll(harness.reactions.keys);
      for (final m in harness.messages) {
        if (m.id.isNotEmpty) _reactionIds.add(m.id);
      }
    });
    _scrollToEnd();
    _harnessSub = harness.realtimeEvents?.listen(_onHarnessEvent);
  }

  void _onHarnessEvent(GroupRealtimeEvent event) {
    if (!mounted) return;
    final inserted = event.inserted;
    if (inserted != null) {
      if (_isDuplicate(inserted)) return;
      _remember(inserted);
      setState(() => _messages.add(inserted));
      _followTail();
      return;
    }
    final updated = event.updated;
    if (updated != null) {
      final i = _messages.indexWhere((m) => m.id == updated.id);
      if (i >= 0) setState(() => _messages[i] = updated);
      return;
    }
    final deletedId = event.deletedId;
    if (deletedId != null) {
      setState(() => _messages.removeWhere((m) => m.id == deletedId));
    }
  }

  Future<void> _loadMuteState() async {
    if (!_chatV2) return;
    final until = await ChatV2.groupMutedUntil(widget.groupId);
    if (!mounted) return;
    setState(() => _mutedUntil = until);
  }

  Future<void> _loadReactions() async {
    if (!_chatV2) return;
    final ids = _messages
        .map((m) => m.id)
        .where((e) => e.isNotEmpty)
        .toList();
    final rows = await ChatV2.loadGroupReactions(ids);
    if (!mounted) return;
    setState(() {
      _reactionRows.clear();
      _reactionIds
        ..clear()
        ..addAll(ids);
      for (final r in rows) {
        _reactionRows.putIfAbsent(r.messageId, () => []).add(r);
      }
    });
    _subscribeReactions();
  }

  void _subscribeReactions() {
    if (!_chatV2 || _reactionChannel != null) return;
    _reactionChannel = ChatV2.subscribeGroupReactions(
      onUpsert: (r) {
        if (!mounted || !_reactionIds.contains(r.messageId)) return;
        setState(() {
          final list = _reactionRows.putIfAbsent(r.messageId, () => []);
          if (!list.contains(r)) list.add(r);
        });
      },
      onDelete: (r) {
        if (!mounted || !_reactionIds.contains(r.messageId)) return;
        setState(() => _reactionRows[r.messageId]?.remove(r));
      },
    );
  }

  List<ReactionSummary> _reactionsFor(String messageId) =>
      ChatV2.aggregateReactions(
        _reactionRows[messageId] ?? const <ChatReaction>[],
        _myUid ?? '',
      );

  Future<void> _toggleReaction(DizzyGroupMessage msg, String emoji) async {
    if (!_chatV2 || msg.id.isEmpty || msg.isDeleted) return;
    final mine = (_reactionRows[msg.id] ?? const <ChatReaction>[]).any(
      (r) => r.userId == _myUid && r.emoji == emoji,
    );
    final reactionHook = widget.harness?.toggleReaction;
    final result = reactionHook != null
        ? await reactionHook(
            messageId: msg.id,
            emoji: emoji,
            mine: mine,
          )
        : await ChatV2.toggleGroupReaction(
            messageId: msg.id,
            emoji: emoji,
            mine: mine,
          );
    if (!mounted || result == null) return;
    setState(() {
      final list = _reactionRows.putIfAbsent(msg.id, () => []);
      if (result) {
        list.add(
          ChatReaction(
            messageId: msg.id,
            userId: _myUid ?? '',
            emoji: emoji,
            createdAt: DateTime.now(),
          ),
        );
      } else {
        list.removeWhere((r) => r.userId == _myUid && r.emoji == emoji);
      }
    });
  }

  void _flashMessage(String id) {
    setState(() => _flashId = id);
    Future<void>.delayed(DizzyMotion.slow, () {
      if (mounted && _flashId == id) setState(() => _flashId = null);
    });
  }

  void _jumpToMessage(String id) {
    final ctx = _messageKeys[id]?.currentContext;
    if (ctx == null) return;
    unawaited(
      Scrollable.ensureVisible(
        ctx,
        duration: DizzyMotion.fast,
        curve: DizzyMotion.easeOut,
        alignment: 0.4,
      ),
    );
    _flashMessage(id);
  }

  Future<void> _loadRoster() async {
    final roster = await DizzyGroupService.loadRoster(widget.groupId);
    if (!mounted) return;
    setState(() => _roster = roster);
    unawaited(
      DizzyGroupService.resolveNames(roster.map((m) => m.userId)),
    );
  }

  void _subscribe() {
    if (_channel != null || widget.groupId.isEmpty) return;
    _channel = DizzyGroupService.subscribeToMessages(
      widget.groupId,
      onMessage: (m) {
        if (!mounted || _isDuplicate(m)) return;
        _remember(m);
        setState(() => _messages.add(m));
        unawaited(DizzyGroupService.resolveNames([m.senderId]));
        _followTail();
        // A message read on this screen is read: keep the cursor honest so
        // the hub badge does not reappear behind an open chat.
        if (m.senderId != _myUid) {
          unawaited(
            SocialHubService.markGroupRead(
              widget.groupId,
              through: m.createdAt,
            ),
          );
          if (_chatV2) unawaited(ChatV2.markGroupRead(widget.groupId));
        }
      },
      onUpdate: (m) {
        if (!mounted) return;
        final i = _messages.indexWhere((e) => e.id == m.id);
        if (i < 0) return;
        setState(() => _messages[i] = m);
      },
      onDelete: (id) {
        if (!mounted) return;
        setState(() => _messages.removeWhere((e) => e.id == id));
      },
    );
    _rosterChannel = DizzyGroupService.subscribeToRoster(
      widget.groupId,
      onChanged: () => unawaited(_loadRoster()),
    );
  }

  void _remember(DizzyGroupMessage m) {
    if (m.id.isNotEmpty) {
      _knownIds.add('id:${m.id}');
      if (_chatV2) _reactionIds.add(m.id);
    }
    if (m.clientMsgId.isNotEmpty) _knownIds.add('cmid:${m.clientMsgId}');
  }

  bool _isDuplicate(DizzyGroupMessage m) =>
      (m.id.isNotEmpty && _knownIds.contains('id:${m.id}')) ||
      (m.clientMsgId.isNotEmpty &&
          _knownIds.contains('cmid:${m.clientMsgId}'));

  @override
  void dispose() {
    ActiveThread.leave('group:${widget.groupId}');
    final channel = _channel;
    final roster = _rosterChannel;
    final reactions = _reactionChannel;
    _channel = null;
    _rosterChannel = null;
    _reactionChannel = null;
    unawaited(_harnessSub?.cancel());
    DizzySocialService.resolvedNames.removeListener(_onNamesResolved);
    unawaited(_presence?.dispose());
    _presence = null;
    if (CloudClient.isReady) {
      if (channel != null) unawaited(CloudClient.db.removeChannel(channel));
      if (roster != null) unawaited(CloudClient.db.removeChannel(roster));
      if (reactions != null) {
        unawaited(CloudClient.db.removeChannel(reactions));
      }
    }
    _recordTimer?.cancel();
    unawaited(_ampSub?.cancel());
    GroupOutbox.entries.removeListener(_onGroupOutboxChanged);
    if (_recording) unawaited(VoiceNoteService.cancelRecording());
    _textController.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Reversed list: pixel 0 is the newest message (the tail).
  bool get _nearBottom => !_scroll.hasClients || _scroll.position.pixels <= 140;

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(0);
    });
  }

  void _followTail() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_nearBottom) {
        if (_scroll.hasClients) {
          _scroll.animateTo(
            0,
            duration: DizzyMotion.fast,
            curve: DizzyMotion.easeOut,
          );
        }
        if (_newBelow != 0) setState(() => _newBelow = 0);
      } else {
        setState(() => _newBelow++);
      }
    });
  }

  void _goToBottom() {
    if (_scroll.hasClients) {
      _scroll.animateTo(
        0,
        duration: DizzyMotion.standard,
        curve: DizzyMotion.easeOut,
      );
    }
    if (_newBelow != 0) setState(() => _newBelow = 0);
  }

  Widget _animatedIn(String key, Widget child) {
    if (_animSeen.contains(key)) return child;
    _animSeen.add(key);
    final reduce = MediaQuery.of(context).disableAnimations;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: reduce ? Duration.zero : DizzyMotion.instant,
      curve: DizzyMotion.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }

  // ── Sending ──────────────────────────────────────────────────────

  void _onGroupOutboxChanged() {
    final sig = GroupOutbox.forGroup(GroupOutbox.entries.value, widget.groupId)
        .map((e) => '${e.id}:${e.attempts}')
        .join(',');
    if (sig == _outboxSig || !mounted) return;
    _outboxSig = sig;
    setState(() {});
  }

  static Future<bool> _sendGroupEntry(GroupOutboxEntry e) =>
      DizzyGroupService.sendMessage(
        groupId: e.groupId,
        body: e.body,
        kind: e.kind,
        mediaRef: e.mediaPath,
        replyToId: e.replyToId,
        replyPreview: e.replyPreview,
        mediaMeta: DmOutbox.decodeMeta(e.metaJson),
      );

  /// Enqueue-then-flush for live (non-test-seam) group sends. The pending
  /// bubble renders from the outbox entry until the server row lands.
  Future<bool> _enqueueGroupSend({
    required String body,
    String kind = 'text',
    String? mediaPath,
    Map<String, dynamic>? meta,
    String? replyToId,
    String? replyPreview,
  }) async {
    final entry = await GroupOutbox.enqueue(
      groupId: widget.groupId,
      body: body,
      kind: kind,
      mediaPath: mediaPath,
      metaJson: meta == null ? null : jsonEncode(meta),
      replyToId: replyToId,
      replyPreview: replyPreview,
    );
    _goToBottom();
    final ok = await _sendGroupEntry(entry);
    if (ok) {
      await GroupOutbox.markSent(entry.id);
    } else {
      await GroupOutbox.recordFailure(entry.id);
    }
    return ok;
  }

  bool get _useGroupOutbox =>
      _chatV2 && widget.harness == null && widget.send == null;

  Future<void> _sendText() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _sending) return;
    _presence?.stopTyping();

    // Phase 2 edit path: update the row, not a new message.
    final editing = _editing;
    if (editing != null) {
      if (!ChatV2.canEdit(editing.createdAt)) {
        DizzyNotify.show(
          context,
          'Too late to edit — messages can be edited for 15 minutes.',
          tone: NotifyTone.warn,
        );
        return;
      }
      setState(() => _sending = true);
      final editHook = widget.harness?.edit;
      final ok = editHook != null
          ? await editHook(editing.id, text)
          : await ChatV2.editGroupMessage(editing.id, text);
      if (!mounted) return;
      setState(() {
        _sending = false;
        if (ok) {
          _editing = null;
          _textController.clear();
          final i = _messages.indexWhere((m) => m.id == editing.id);
          if (i >= 0) {
            _messages[i] = _messages[i].copyWith(
              body: text,
              editedAt: DateTime.now(),
            );
          }
        }
      });
      if (!ok) {
        DizzyNotify.show(
          context,
          "Couldn't edit — the 15-minute window may have closed.",
          tone: NotifyTone.warn,
        );
      }
      return;
    }

    // Phase 2 reply: quoted header has no group outbox, so send directly.
    final reply = _replyTo;
    if (_chatV2 && reply != null) {
      setState(() => _sending = true);
      final myName = DizzySocialService.currentUsername.value?.trim() ?? '';
      final preview = ChatV2.replyPreviewFor(
        myName.isEmpty ? 'Someone' : myName,
        reply.body,
      );
      if (_useGroupOutbox) {
        setState(() {
          _replyTo = null;
          _textController.clear();
        });
        final ok = await _enqueueGroupSend(
          body: text,
          replyToId: reply.id,
          replyPreview: preview,
        );
        if (!mounted) return;
        if (!ok) {
          DizzyNotify.show(
            context,
            "Couldn't send yet — saved, Dizzy will keep trying.",
            tone: NotifyTone.warn,
          );
        }
        return;
      }
      final sendHook = widget.harness?.sendReply;
      final ok = sendHook != null
          ? await sendHook(
              body: text,
              replyToId: reply.id,
              replyPreview: preview,
            )
          : await DizzyGroupService.sendMessage(
              groupId: widget.groupId,
              body: text,
              replyToId: reply.id,
              replyPreview: preview,
            );
      if (!mounted) return;
      setState(() {
        _sending = false;
        if (ok) {
          _replyTo = null;
          _textController.clear();
        }
      });
      if (!ok) {
        DizzyNotify.show(
          context,
          "Couldn't send yet — check net, then try again.",
          tone: NotifyTone.warn,
        );
      } else {
        _goToBottom();
      }
      return;
    }

    if (_useGroupOutbox) {
      _textController.clear();
      final ok = await _enqueueGroupSend(body: text);
      if (!mounted) return;
      if (!ok) {
        DizzyNotify.show(
          context,
          "Couldn't send yet — saved, Dizzy will keep trying.",
          tone: NotifyTone.warn,
        );
      }
      return;
    }

    final ok = await _sendRaw(body: text);
    if (!mounted) return;
    if (ok) {
      _textController.clear();
      _goToBottom();
    } else {
      DizzyNotify.show(
        context,
        "Couldn't send yet — check net, then try again.",
        tone: NotifyTone.warn,
      );
    }
  }

  void _startEdit(DizzyGroupMessage msg) {
    if (!ChatV2.canEdit(msg.createdAt)) {
      DizzyNotify.show(
        context,
        'Messages can be edited for 15 minutes.',
        tone: NotifyTone.warn,
      );
      return;
    }
    setState(() {
      _editing = msg;
      _replyTo = null;
      _textController.text = msg.body;
      _textController.selection = TextSelection.collapsed(
        offset: msg.body.length,
      );
    });
  }

  void _cancelComposerMode() {
    setState(() {
      _editing = null;
      _replyTo = null;
    });
    _textController.clear();
  }

  Future<void> _deleteMessage(DizzyGroupMessage msg) async {
    final deleteHook = widget.harness?.remove;
    final ok = deleteHook != null
        ? await deleteHook(msg.id)
        : await ChatV2.deleteGroupMessage(msg.id);
    if (!mounted) return;
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't delete right now — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    setState(() {
      final i = _messages.indexWhere((m) => m.id == msg.id);
      if (i >= 0) {
        _messages[i] = _messages[i].copyWith(
          body: '',
          deletedAt: DateTime.now(),
          replyPreview: '',
        );
      }
      _reactionRows.remove(msg.id);
      if (_editing?.id == msg.id) _editing = null;
      if (_replyTo?.id == msg.id) _replyTo = null;
    });
  }

  Future<void> _toggleMute() async {
    final muted = ChatV2.isMuted(_mutedUntil);
    final until = muted ? null : DateTime.now().add(const Duration(hours: 8));
    final muteHook = widget.harness?.setMuted;
    final ok = muteHook != null
        ? await muteHook(until)
        : await ChatV2.setGroupMuted(widget.groupId, until);
    if (!mounted) return;
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't change mute — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    setState(() => _mutedUntil = until);
    unawaited(SocialHubService.refreshTotal());
    DizzyNotify.show(
      context,
      muted ? 'Notifications back on.' : 'Muted for 8 hours.',
      tone: NotifyTone.success,
    );
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMore || _messages.isEmpty) return;
    setState(() => _loadingOlder = true);
    final older = await DizzyGroupService.loadMessages(
      widget.groupId,
      limit: 50,
      before: _messages.first.createdAt,
    );
    if (!mounted) return;
    setState(() {
      _loadingOlder = false;
      final fresh = older.where((m) => !_isDuplicate(m)).toList();
      if (fresh.isEmpty) {
        _hasMore = false;
        return;
      }
      for (final m in fresh) {
        _remember(m);
      }
      _messages.insertAll(0, fresh);
    });
  }

  Future<void> _sendImage() async {
    if (!_chatV2 || _uploadingMedia || widget.groupId.isEmpty) return;
    final media = await MediaUploadService.pickImage();
    if (media == null || !mounted) return;
    setState(() => _uploadingMedia = true);
    final uploaded = await MediaUploadService.uploadGroupFull(
      groupId: widget.groupId,
      clientMsgId: 'img-${DateTime.now().microsecondsSinceEpoch}',
      media: media,
    );
    if (!mounted) return;
    if (uploaded == null) {
      setState(() => _uploadingMedia = false);
      DizzyNotify.show(
        context,
        "Couldn't upload that picture — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    final meta = <String, dynamic>{
      'w': media.width,
      'h': media.height,
      'bytes': media.bytes.length,
      if (uploaded.thumbPath != null) 'thumb_path': uploaded.thumbPath,
    };
    final ok = _useGroupOutbox
        ? await _enqueueGroupSend(
            body: 'Photo',
            kind: 'image',
            mediaPath: uploaded.path,
            meta: meta,
          )
        : await DizzyGroupService.sendMessage(
            groupId: widget.groupId,
            body: 'Photo',
            kind: 'image',
            mediaRef: uploaded.path,
            mediaMeta: meta,
          );
    if (!mounted) return;
    setState(() => _uploadingMedia = false);
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't send that picture — check net, then try again.",
        tone: NotifyTone.warn,
      );
    }
  }

  // ── Voice notes + GIFs (Phase 3 completion) ───────────────────────

  Future<void> _startRecording() async {
    if (!_chatV2 || _recording || _uploadingMedia) return;
    if (!await VoiceNoteService.hasPermission()) {
      if (mounted) {
        DizzyNotify.show(
          context,
          'Microphone permission is needed for voice notes.',
          tone: NotifyTone.warn,
        );
      }
      return;
    }
    final path = await VoiceNoteService.startRecording();
    if (path == null || !mounted) return;
    setState(() {
      _recording = true;
      _recordSecs = 0;
      _amps.clear();
    });
    _ampSub = VoiceNoteService.amplitudeStream().listen((v) {
      if (!mounted) return;
      setState(() {
        _amps.add(v);
        if (_amps.length > 24) _amps.removeAt(0);
      });
    });
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _recordSecs++);
      if (_recordSecs >= 60) unawaited(_stopAndSendVoice());
    });
  }

  void _cancelRecording() {
    _recordTimer?.cancel();
    _recordTimer = null;
    unawaited(_ampSub?.cancel());
    _ampSub = null;
    unawaited(VoiceNoteService.cancelRecording());
    if (mounted) {
      setState(() {
        _recording = false;
        _recordSecs = 0;
        _amps.clear();
      });
    }
  }

  Future<void> _stopAndSendVoice() async {
    _recordTimer?.cancel();
    _recordTimer = null;
    await _ampSub?.cancel();
    _ampSub = null;
    final result = await VoiceNoteService.stopRecording();
    if (!mounted) return;
    setState(() {
      _recording = false;
      _recordSecs = 0;
      _amps.clear();
    });
    if (result == null) {
      DizzyNotify.show(
        context,
        "Couldn't record that voice note.",
        tone: NotifyTone.warn,
      );
      return;
    }
    final bytes = await VoiceNoteService.readBytes(result.path);
    if (bytes == null || bytes.isEmpty || !mounted) return;
    setState(() => _uploadingMedia = true);
    final path = await MediaUploadService.uploadBytes(
      bucket: 'group-media',
      scopeId: widget.groupId,
      fileStem: 'voice-${DateTime.now().millisecondsSinceEpoch}',
      bytes: bytes,
      extension: 'm4a',
      contentType: 'audio/mp4',
    );
    if (!mounted) return;
    if (path == null) {
      setState(() => _uploadingMedia = false);
      DizzyNotify.show(
        context,
        "Couldn't upload that voice note — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    final meta = <String, dynamic>{
      'duration_ms': VoiceNoteService.clampDurationMs(result.durationMs),
      'transcript': null,
    };
    final ok = _useGroupOutbox
        ? await _enqueueGroupSend(
            body: 'Voice message',
            kind: 'voice',
            mediaPath: path,
            meta: meta,
          )
        : await DizzyGroupService.sendMessage(
            groupId: widget.groupId,
            body: 'Voice message',
            kind: 'voice',
            mediaRef: path,
            mediaMeta: meta,
          );
    if (!mounted) return;
    setState(() => _uploadingMedia = false);
    _goToBottom();
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't send that voice note — check net, then try again.",
        tone: NotifyTone.warn,
      );
    }
  }

  Future<void> _sendGif() async {
    if (!_chatV2 || _uploadingMedia || widget.groupId.isEmpty) return;
    final ink =
        AppThemeService.currentPalette.value.isLight
            ? PrismLight.ink
            : Colors.white;
    final asset = await ChatGifPicker.show(context, ink: ink);
    if (asset == null || !mounted) return;
    final bytes = (await rootBundle.load(asset)).buffer.asUint8List();
    final dims = MediaUploadService.gifDimensions(bytes);
    if (dims == null) {
      if (mounted) {
        DizzyNotify.show(
          context,
          "That GIF couldn't be read.",
          tone: NotifyTone.warn,
        );
      }
      return;
    }
    setState(() => _uploadingMedia = true);
    final path = await MediaUploadService.uploadBytes(
      bucket: 'group-media',
      scopeId: widget.groupId,
      fileStem: 'gif-${DateTime.now().millisecondsSinceEpoch}',
      bytes: bytes,
      extension: 'gif',
      contentType: 'image/gif',
    );
    if (!mounted) return;
    if (path == null) {
      setState(() => _uploadingMedia = false);
      DizzyNotify.show(
        context,
        "Couldn't upload that GIF — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    final meta = <String, dynamic>{
      'w': dims.width,
      'h': dims.height,
      'bytes': bytes.length,
    };
    final ok = _useGroupOutbox
        ? await _enqueueGroupSend(
            body: 'GIF',
            kind: 'gif',
            mediaPath: path,
            meta: meta,
          )
        : await DizzyGroupService.sendMessage(
            groupId: widget.groupId,
            body: 'GIF',
            kind: 'gif',
            mediaRef: path,
            mediaMeta: meta,
          );
    if (!mounted) return;
    setState(() => _uploadingMedia = false);
    _goToBottom();
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't send that GIF — check net, then try again.",
        tone: NotifyTone.warn,
      );
    }
  }

  Widget _recordingBar(Color ink, Color inkSoft) {
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: const BoxDecoration(
            color: DizzyGlow.red,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: DizzySpace.xs),
        Text(
          formatVoiceDuration(_recordSecs * 1000),
          style: TextStyle(color: ink, fontSize: 14),
        ),
        const SizedBox(width: DizzySpace.sm),
        Expanded(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final a in _amps)
                Container(
                  width: 3,
                  height: 4 + a * 16,
                  margin: const EdgeInsets.only(right: 2),
                  decoration: BoxDecoration(
                    color: DizzyGlow.red.withValues(alpha: 0.4 + a * 0.6),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Cancel recording',
          icon: const Icon(Icons.close_rounded, color: DizzyGlow.red),
          onPressed: _cancelRecording,
        ),
        IconButton(
          tooltip: 'Send voice note',
          icon: const Icon(Icons.send_rounded, color: DizzyGlow.red),
          onPressed: () => unawaited(_stopAndSendVoice()),
        ),
      ],
    );
  }

  Future<void> _reportMessage(DizzyGroupMessage msg) async {
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Report this message?'),
        children: [
          for (final r in MessageReportService.reasons)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(r),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(r),
              ),
            ),
        ],
      ),
    );
    if (reason == null || !mounted) return;
    final ok = await MessageReportService.reportUser(
      targetUid: msg.senderId,
      reason: reason,
      threadId: widget.groupId,
    );
    if (!mounted) return;
    DizzyNotify.show(
      context,
      ok ? 'Report sent. Thank you.' : "Couldn't send that report.",
      tone: ok ? NotifyTone.success : NotifyTone.warn,
    );
    if (!ok || msg.senderId == _myUid) return;
    final block = await _offerBlock();
    if (block != true || !mounted) return;
    final blocked = await DizzyFriendService.blockUser(msg.senderId);
    if (!mounted) return;
    DizzyNotify.show(
      context,
      blocked ? 'Blocked.' : "Couldn't block right now.",
      tone: blocked ? NotifyTone.success : NotifyTone.warn,
    );
  }

  Future<bool?> _offerBlock() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor:
            AppThemeService.currentPalette.value.scaffoldBackgroundColor,
        title: Text(
          'Also block this person?',
          style: TextStyle(color: ink, fontWeight: FontWeight.w800),
        ),
        content: Text(
          'They will not be able to message you anywhere in Dizzy.',
          style: TextStyle(color: inkSoft, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Not now'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text(
              'Block',
              style: TextStyle(
                color: DizzyGlow.red,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showMessageSheet(DizzyGroupMessage msg) async {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    if (msg.isDeleted) return;
    final canV2 = _chatV2;
    final mine = msg.senderId == _myUid;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.scaffoldBackgroundColor,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (canV2)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  DizzySpace.md,
                  DizzySpace.sm,
                  DizzySpace.md,
                  DizzySpace.xs,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    for (final e in ChatV2.pickerEmojis)
                      InkWell(
                        borderRadius: BorderRadius.circular(999),
                        onTap: () {
                          Navigator.of(sheetCtx).pop();
                          unawaited(_toggleReaction(msg, e));
                        },
                        child: Container(
                          width: 44,
                          height: 44,
                          alignment: Alignment.center,
                          child: Text(e, style: const TextStyle(fontSize: 22)),
                        ),
                      ),
                  ],
                ),
              ),
            if (msg.body.trim().isNotEmpty)
              ListTile(
                leading: Icon(Icons.copy_rounded, color: ink),
                title: Text('Copy', style: TextStyle(color: ink)),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: msg.body));
                  Navigator.of(sheetCtx).pop();
                  DizzyNotify.show(
                    context,
                    'Copied.',
                    tone: NotifyTone.success,
                  );
                },
              ),
            if (canV2)
              ListTile(
                leading: Icon(Icons.reply_rounded, color: ink),
                title: Text('Reply', style: TextStyle(color: ink)),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  setState(() {
                    _replyTo = msg;
                    _editing = null;
                  });
                },
              ),
            if (canV2 && mine && ChatV2.canEdit(msg.createdAt))
              ListTile(
                leading: Icon(Icons.edit_rounded, color: ink),
                title: Text('Edit', style: TextStyle(color: ink)),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  _startEdit(msg);
                },
              ),
            if (canV2 && (mine || widget.isOwner))
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: DizzyGlow.red,
                ),
                title: const Text(
                  'Delete message',
                  style: TextStyle(color: DizzyGlow.red),
                ),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(_deleteMessage(msg));
                },
              ),
            if (canV2)
              ListTile(
                leading: Icon(
                  ChatV2.isMuted(_mutedUntil)
                      ? Icons.notifications_active_rounded
                      : Icons.notifications_off_rounded,
                  color: ink,
                ),
                title: Text(
                  ChatV2.isMuted(_mutedUntil)
                      ? 'Unmute this group'
                      : 'Mute for 8 hours',
                  style: TextStyle(color: ink),
                ),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(_toggleMute());
                },
              ),
            if (canV2)
              ListTile(
                leading: Icon(Icons.flag_outlined, color: inkSoft),
                title: Text('Report', style: TextStyle(color: inkSoft)),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(_reportMessage(msg));
                },
              ),
          ],
        ),
      ),
    );
  }

  /// One send path for text and media cards. Keeps the typed text on failure
  /// so nothing the user wrote is ever silently lost.
  Future<bool> _sendRaw({
    required String body,
    String kind = 'text',
    String? mediaRef,
  }) async {
    if (_sending) return false;
    setState(() => _sending = true);
    final sender = widget.send ?? DizzyGroupService.sendMessage;
    final ok = await sender(
      groupId: widget.groupId,
      body: body,
      kind: kind,
      mediaRef: mediaRef,
    );
    if (mounted) setState(() => _sending = false);
    return ok;
  }

  // ── Watch Together ───────────────────────────────────────────────

  Future<void> _startWatchTogether() async {
    if (_partyBusy) return;
    if (!WatchPartyService.isAvailable) {
      DizzyNotify.show(
        context,
        'Watch Together needs net + sign-in. Then try again.',
        tone: NotifyTone.warn,
      );
      return;
    }
    setState(() => _partyBusy = true);
    try {
      final room = await WatchPartyService.createRoom(
        title: 'Watching with ${widget.groupName}',
        isPrivate: false,
      );
      if (!mounted) return;
      if (room == null) {
        DizzyNotify.show(
          context,
          "Couldn't start the room — check net, then try again.",
          tone: NotifyTone.warn,
        );
        return;
      }
      final sent = await _sendRaw(
        body: 'Join my Watch Together room: ${room.roomId}',
        kind: 'media_card',
        mediaRef: 'party:${room.roomId}',
      );
      if (!mounted) return;
      DizzyNotify.show(
        context,
        sent
            ? 'Room ${room.roomId} is live — invite posted!'
            : 'Room is live — invite could not post, share the code.',
        tone: sent ? NotifyTone.success : NotifyTone.warn,
      );
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const WatchPartyPage()),
      );
    } finally {
      if (mounted) setState(() => _partyBusy = false);
    }
  }

  /// Card tap: join the room it names, or spin one up and invite back.
  Future<void> _watchTogetherFromCard(DizzyGroupMessage msg) async {
    if (_partyBusy) return;
    if (!WatchPartyService.isAvailable) {
      DizzyNotify.show(
        context,
        'Watch Together needs net + sign-in. Then try again.',
        tone: NotifyTone.warn,
      );
      return;
    }
    setState(() => _partyBusy = true);
    try {
      final ref = (msg.mediaRef ?? '').trim();
      if (ref.startsWith('party:')) {
        final roomId = ref.substring('party:'.length).trim();
        final room = await WatchPartyService.joinRoom(roomId: roomId);
        if (!mounted) return;
        if (room == null) {
          DizzyNotify.show(
            context,
            "Couldn't join — the room may have ended.",
            tone: NotifyTone.warn,
          );
          return;
        }
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => const WatchPartyPage()),
        );
        return;
      }
      await _startWatchTogether();
    } finally {
      if (mounted) setState(() => _partyBusy = false);
    }
  }

  // ── Roster ───────────────────────────────────────────────────────

  Future<void> _openRoster() async {
    await _loadRoster();
    if (!mounted) return;
    final left = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _RosterSheet(
        groupId: widget.groupId,
        groupName: widget.groupName,
        isOwner: widget.isOwner,
        roster: _roster,
        myUid: _myUid,
      ),
    );
    if (!mounted) return;
    if (left == true) {
      Navigator.of(context).pop();
      return;
    }
    unawaited(_loadRoster());
  }

  // ── Bubbles ──────────────────────────────────────────────────────

  Widget _mediaCardBubble(DizzyGroupMessage msg, bool isMe) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);

    final ref = msg.mediaRef ?? '';
    final isPartyInvite = ref.startsWith('party:');
    final roomCode =
        isPartyInvite ? ref.substring('party:'.length).trim() : null;
    final title = isPartyInvite
        ? 'Watch Together'
        : (msg.body.isNotEmpty ? msg.body : 'Media invite');
    final sub = isPartyInvite
        ? 'Room $roomCode — tap to join.'
        : 'Tap to watch together.';

    return Align(
      alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        margin: const EdgeInsets.symmetric(vertical: DizzySpace.xs),
        child: PrismCard(
          padding: const EdgeInsets.all(DizzySpace.sm),
          glowColor: DizzyGlow.beam,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 72,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: well,
                      border: Border.all(color: hairline),
                    ),
                    child: const Center(
                      child: Text('🎬', style: TextStyle(fontSize: 28)),
                    ),
                  ),
                  const SizedBox(width: DizzySpace.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: ink,
                            fontSize: 14,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          sub,
                          style: TextStyle(color: inkSoft, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: DizzySpace.sm),
              DizzyTactileButton(
                height: 38,
                gradient: DizzyGradients.emberButton,
                glowColor: DizzyGlow.red,
                onTap: _partyBusy ? null : () => _watchTogetherFromCard(msg),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _partyBusy
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 20,
                          ),
                    const SizedBox(width: 6),
                    Text(
                      _partyBusy
                          ? 'Working...'
                          : (isPartyInvite ? 'Join room' : 'Watch Together'),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _textBubble(
    DizzyGroupMessage msg,
    bool isMe, {
    required bool showName,
    required bool showAvatar,
    required bool tightTop,
  }) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final name = DizzyGroupService.memberNameFor(msg.senderId);
    final accent = isLight ? PrismAccent.starTextLight : DizzyGlow.gold;
    final summaries =
        _chatV2 && !msg.isDeleted ? _reactionsFor(msg.id) : const <ReactionSummary>[];

    final bubble = Container(
      padding: const EdgeInsets.symmetric(
        horizontal: DizzySpace.md,
        vertical: DizzySpace.sm,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(18),
          topRight: const Radius.circular(18),
          bottomLeft: Radius.circular(isMe ? 18 : 4),
          bottomRight: Radius.circular(isMe ? 4 : 18),
        ),
        gradient: isMe ? DizzyGradients.emberButton : null,
        color: isMe ? null : panel,
        border: isMe ? null : Border.all(color: hairline),
        boxShadow: [
          BoxShadow(
            color: isMe
                ? DizzyGlow.red.withValues(alpha: 0.25)
                : Colors.black.withValues(alpha: isLight ? 0.08 : 0.40),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!msg.isDeleted && (msg.replyPreview ?? '').trim().isNotEmpty)
            ChatReplyQuote(
              text: msg.replyPreview!,
              isMe: isMe,
              ink: ink,
              inkSoft: inkSoft,
              accent: isMe ? Colors.white : accent,
              onTap: (msg.replyToId ?? '').isEmpty
                  ? null
                  : () => _jumpToMessage(msg.replyToId!),
            ),
          if (msg.isDeleted)
            ChatDeletedBody(color: inkSoft, isMe: isMe)
          else
            Text(
              msg.body,
              style: TextStyle(
                color: isMe ? Colors.white : ink,
                fontSize: 14,
              ),
            ),
        ],
      ),
    );

    final clockLine = Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            formatChatClock(msg.createdAt),
            style: TextStyle(color: inkSoft, fontSize: 10.5),
          ),
          if (msg.editedAt != null && !msg.isDeleted) ...[
            const SizedBox(width: 4),
            Text(
              'edited',
              style: TextStyle(
                color: inkSoft,
                fontSize: 10,
                fontStyle: FontStyle.italic,
              ),
            ),
          ],
        ],
      ),
    );

    return Padding(
      padding: EdgeInsets.only(top: tightTop ? DizzySpace.xxs : DizzySpace.xs),
      child: Align(
        alignment: isMe ? Alignment.centerRight : Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (!isMe) ...[
              if (showAvatar)
                PeerAvatar(
                  avatarUrl: DizzySocialService.avatarFor(msg.senderId),
                  fallbackName: name,
                  radius: 14,
                  backgroundColor: panel,
                  textColor: ink,
                )
              else
                const SizedBox(width: 28),
              const SizedBox(width: 6),
            ],
            Flexible(
              child: Column(
                crossAxisAlignment: isMe
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!isMe && showName)
                    Padding(
                      padding: const EdgeInsets.only(
                        left: DizzySpace.xxs,
                        bottom: 3,
                      ),
                      child: Text(
                        '@$name',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: inkSoft,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  bubble,
                  if (showAvatar) clockLine,
                  if (summaries.isNotEmpty)
                    ChatReactionBar(
                      summaries: summaries,
                      onToggle: (emoji) => unawaited(
                        _toggleReaction(msg, emoji),
                      ),
                      chipColor: panel,
                      ink: ink,
                      accent: accent,
                      isMe: isMe,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _groupSearchBar(Color ink, Color inkSoft) {
    return Container(
      padding: const EdgeInsets.fromLTRB(
        DizzySpace.md,
        DizzySpace.xs,
        DizzySpace.md,
        DizzySpace.xs,
      ),
      child: TextField(
        autofocus: true,
        style: TextStyle(color: ink, fontSize: 14),
        decoration: InputDecoration(
          hintText: 'Search this chat — loaded messages',
          hintStyle: TextStyle(color: inkSoft, fontSize: 13),
          suffixIcon: IconButton(
            icon: Icon(Icons.close_rounded, color: inkSoft),
            onPressed: () => setState(() {
              _searchOpen = false;
              _searchQuery = '';
            }),
          ),
        ),
        onChanged: (v) => setState(() => _searchQuery = v.trim()),
      ),
    );
  }

  Widget _groupTypingRow(Color inkSoft) {
    final presence = _presence;
    if (presence == null) return const SizedBox.shrink();
    return ValueListenableBuilder<Set<String>>(
      valueListenable: presence.typingUids,
      builder: (context, typing, _) {
        if (typing.isEmpty) return const SizedBox.shrink();
        final first = typing.first;
        final name = DizzyGroupService.memberNameFor(first);
        final label = typing.length == 1 ? '$name is typing' : 'typing…';
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            DizzySpace.md,
            DizzySpace.xs,
            DizzySpace.md,
            0,
          ),
          child: Semantics(
            label: label,
            child: Row(
              children: [
                PeerAvatar(
                  avatarUrl: DizzySocialService.avatarFor(first),
                  fallbackName: name,
                  radius: 12,
                  textColor: inkSoft,
                ),
                const SizedBox(width: DizzySpace.xs),
                TypingIndicator(color: inkSoft),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Member count normally; "Ana is typing" / "Ana and 2 others typing…"
  /// while a broadcast typing window is open (100x P3).
  Widget _groupSubtitle(int memberCount, Color inkSoft) {
    final presence = _presence;
    final fallback = Text(
      memberCount == 1 ? '1 member' : '$memberCount members',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: inkSoft, fontSize: 11),
    );
    if (presence == null) return fallback;
    return ValueListenableBuilder<Set<String>>(
      valueListenable: presence.typingUids,
      builder: (context, typing, _) {
        if (typing.isEmpty) return fallback;
        final first = typing.first;
        final name = DizzyGroupService.memberNameFor(first);
        final label = typing.length == 1
            ? '$name is typing…'
            : '$name and ${typing.length - 1} others typing…';
        return Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: inkSoft, fontSize: 11),
        );
      },
    );
  }

  // ── Build ────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);

    final memberCount = _roster.isNotEmpty ? _roster.length : widget.memberCount;

    return Scaffold(
      backgroundColor: palette.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: palette.appBarBackgroundColor,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        title: Row(
          children: [
            CircleAvatar(
              radius: 18,
              backgroundColor: panel,
              child: Text(
                widget.groupName.isNotEmpty
                    ? widget.groupName[0].toUpperCase()
                    : '#',
                style: TextStyle(color: ink, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(width: DizzySpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.groupName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ink,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  _groupSubtitle(memberCount, inkSoft),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (_chatV2)
            IconButton(
              tooltip: ChatV2.isMuted(_mutedUntil) ? 'Unmute' : 'Mute',
              onPressed: () => unawaited(_toggleMute()),
              icon: Icon(
                ChatV2.isMuted(_mutedUntil)
                    ? Icons.notifications_off_rounded
                    : Icons.notifications_none_rounded,
                color: ink,
              ),
            ),
          if (_chatV2)
            IconButton(
              tooltip: 'Search this chat',
              icon: Icon(
                _searchOpen ? Icons.search_off_rounded : Icons.search_rounded,
                color: ink,
              ),
              onPressed: () => setState(() {
                _searchOpen = !_searchOpen;
                if (!_searchOpen) _searchQuery = '';
              }),
            ),
          IconButton(
            tooltip: 'Watch Together',
            onPressed: _partyBusy ? null : _startWatchTogether,
            icon: Icon(Icons.movie_filter_rounded, color: ink),
          ),
          IconButton(
            tooltip: 'Members',
            onPressed: _openRoster,
            icon: Icon(Icons.people_alt_rounded, color: ink),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_searchOpen) _groupSearchBar(ink, inkSoft),
          Expanded(
            child: _messages.isEmpty
                ? _emptyChat(ink, inkSoft)
                : Stack(
                    children: [
                      Builder(
                        builder: (ctx) {
                          // Server history + queued group-outbox echoes,
                          // merged chronologically (pending bubbles first
                          // class in the same reversed list).
                          final pendingEntries = GroupOutbox.forGroup(
                            GroupOutbox.entries.value,
                            widget.groupId,
                          );
                          final merged = <DizzyGroupMessage>[
                            ..._messages,
                            for (final e in pendingEntries)
                              DizzyGroupMessage(
                                id: '',
                                groupId: widget.groupId,
                                senderId: _myUid ?? '',
                                clientMsgId: 'out:${e.id}',
                                kind: e.kind,
                                body: e.body,
                                mediaRef: e.mediaPath,
                                createdAt: DateTime.fromMillisecondsSinceEpoch(
                                  e.createdAtMs,
                                ),
                                replyToId: e.replyToId,
                                replyPreview: e.replyPreview,
                                mediaMeta: DmOutbox.decodeMeta(e.metaJson),
                              ),
                          ];
                          final order = List<int>.generate(
                            merged.length,
                            (i) => i,
                          )..sort((a, b) {
                            final byTime = merged[a].createdAt.compareTo(
                              merged[b].createdAt,
                            );
                            return byTime != 0 ? byTime : a.compareTo(b);
                          });
                          final chronological = [
                            for (final i in order) merged[i],
                          ];
                          final source = _searchQuery.isEmpty
                              ? chronological
                              : chronological
                                    .where(
                                      (m) => m.body.toLowerCase().contains(
                                        _searchQuery.toLowerCase(),
                                      ),
                                    )
                                    .toList();
                          if (_searchQuery.isNotEmpty && source.isEmpty) {
                            return Center(
                              child: Text(
                                'No matches in loaded messages',
                                style: TextStyle(color: inkSoft, fontSize: 13),
                              ),
                            );
                          }
                          final items = buildChatRenderItems<DizzyGroupMessage>(
                            source,
                            senderIdOf: (m) => m.senderId,
                            timeOf: (m) => m.createdAt,
                          );
                          return ListView.builder(
                            controller: _scroll,
                            reverse: true,
                            padding: const EdgeInsets.all(DizzySpace.md),
                            itemCount:
                                items.length + (_chatV2 && _hasMore ? 1 : 0),
                            itemBuilder: (ctx, index) {
                              if (index == items.length) {
                                return Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: DizzySpace.sm,
                                  ),
                                  child: Center(
                                    child: TextButton(
                                      onPressed: _loadingOlder
                                          ? null
                                          : _loadOlder,
                                      child: Text(
                                        _loadingOlder
                                            ? 'Loading…'
                                            : 'Load older messages',
                                        style: TextStyle(
                                          color: inkSoft,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }
                              final render =
                                  items[items.length - 1 - index];
                              if (render.kind ==
                                  ChatRenderKind.daySeparator) {
                                return ChatDaySeparator(
                                  day: render.day!,
                                  color: inkSoft,
                                );
                              }
                              final msg = render.message!;
                              final isMe =
                                  _myUid != null && msg.senderId == _myUid;
                              final key = msg.clientMsgId.isNotEmpty
                                  ? 'g:${msg.clientMsgId}'
                                  : 'g:${msg.id}';
                              final Widget bubble;
                              if (msg.kind == 'media_card') {
                                bubble = _mediaCardBubble(msg, isMe);
                              } else if (msg.kind == 'image' &&
                                  (msg.mediaRef ?? '').isNotEmpty) {
                                bubble = Align(
                                  alignment: isMe
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: DizzySpace.xs,
                                    ),
                                    child: ChatImageBubble(
                                      bucket: 'group-media',
                                      path: msg.mediaRef!,
                                      isMe: isMe,
                                      ink: ink,
                                      inkSoft: inkSoft,
                                      caption: msg.body == 'Photo'
                                          ? ''
                                          : msg.body,
                                    ),
                                  ),
                                );
                              } else if (msg.kind == 'gif' &&
                                  (msg.mediaRef ?? '').isNotEmpty) {
                                bubble = Align(
                                  alignment: isMe
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: DizzySpace.xs,
                                    ),
                                    child: ChatImageBubble(
                                      bucket: 'group-media',
                                      path: msg.mediaRef!,
                                      isMe: isMe,
                                      ink: ink,
                                      inkSoft: inkSoft,
                                    ),
                                  ),
                                );
                              } else if (msg.kind == 'voice' &&
                                  (msg.mediaRef ?? '').isNotEmpty) {
                                bubble = Align(
                                  alignment: isMe
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: DizzySpace.xs,
                                    ),
                                    child: ChatVoiceBubble(
                                      bucket: 'group-media',
                                      path: msg.mediaRef!,
                                      isMe: isMe,
                                      ink: ink,
                                      inkSoft: inkSoft,
                                      durationMs:
                                          (msg.mediaMeta?['duration_ms']
                                                  as num?)
                                              ?.toInt() ??
                                          0,
                                    ),
                                  ),
                                );
                              } else {
                                bubble = _animatedIn(
                                  key,
                                  GestureDetector(
                                    onLongPress:
                                        (msg.isDeleted ||
                                            msg.clientMsgId.startsWith('out:'))
                                        ? null
                                        : () => unawaited(
                                            _showMessageSheet(msg),
                                          ),
                                    onDoubleTap:
                                        (_chatV2 &&
                                            !msg.isDeleted &&
                                            !msg.clientMsgId.startsWith('out:'))
                                        ? () => unawaited(
                                            _toggleReaction(
                                              msg,
                                              ChatV2.defaultEmoji,
                                            ),
                                          )
                                        : null,
                                    child: _textBubble(
                                      msg,
                                      isMe,
                                      showName: render.isFirstInRun,
                                      showAvatar: render.isLastInRun,
                                      tightTop: !render.isFirstInRun,
                                    ),
                                  ),
                                );
                              }
                              final flash = _flashId == msg.id;
                              final keyed = Container(
                                key: msg.id.isEmpty
                                    ? null
                                    : _messageKeys.putIfAbsent(
                                        msg.id,
                                        () => GlobalKey(),
                                      ),
                                decoration: flash
                                    ? BoxDecoration(
                                        color: DizzyGlow.gold.withValues(
                                          alpha: 0.10,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          DizzyRadius.md,
                                        ),
                                      )
                                    : null,
                                child: flash
                                    ? KeyedSubtree(
                                        key: ValueKey(
                                          'group-flash-${msg.id}',
                                        ),
                                        child: bubble,
                                      )
                                    : bubble,
                              );
                              return msg.kind == 'media_card'
                                  ? _animatedIn(key, keyed)
                                  : keyed;
                            },
                          );
                        },
                      ),
                      if (_newBelow > 0)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: DizzySpace.sm,
                          child: Center(
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: _goToBottom,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: DizzySpace.md,
                                    vertical: DizzySpace.xs,
                                  ),
                                  decoration: BoxDecoration(
                                    color: DizzyGlow.red,
                                    borderRadius: BorderRadius.circular(999),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withValues(
                                          alpha: 0.35,
                                        ),
                                        blurRadius: 8,
                                        offset: const Offset(0, 2),
                                      ),
                                    ],
                                  ),
                                  child: Text(
                                    _newBelow == 1
                                        ? '1 new message'
                                        : '$_newBelow new messages',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
          _groupTypingRow(inkSoft),
          _composerContextBar(ink, inkSoft, DizzyGlow.gold),
          // Composer
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: DizzySpace.sm,
              vertical: DizzySpace.xs,
            ),
            decoration: BoxDecoration(
              color: palette.scaffoldBackgroundColor,
              border: Border(top: BorderSide(color: hairline)),
            ),
            child: SafeArea(
              child: _recording ? _recordingBar(ink, inkSoft) : Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: DizzySpace.sm,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(24),
                        color: well,
                        border: Border.all(color: hairline),
                      ),
                      child: TextField(
                        controller: _textController,
                        onChanged: (v) =>
                            _presence?.setTyping(v.trim().isNotEmpty),
                        style: TextStyle(color: ink, fontSize: 14),
                        decoration: InputDecoration(
                          hintText: 'Message the group...',
                          hintStyle: TextStyle(color: inkSoft, fontSize: 13),
                          border: InputBorder.none,
                        ),
                        onSubmitted: (_) => _sendText(),
                      ),
                    ),
                  ),
                  if (_chatV2)
                    IconButton(
                      tooltip: 'Send picture',
                      onPressed: _uploadingMedia ? null : _sendImage,
                      icon: _uploadingMedia
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                              ),
                            )
                          : Icon(
                              Icons.image_outlined,
                              color: inkSoft,
                              size: 22,
                            ),
                    ),
                  if (_chatV2)
                    Tooltip(
                      message: 'Send a GIF',
                      child: TextButton(
                        onPressed: _uploadingMedia ? null : _sendGif,
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size(40, 48),
                        ),
                        child: Text(
                          'GIF',
                          style: TextStyle(
                            color: inkSoft,
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  if (_chatV2)
                    IconButton(
                      tooltip: 'Voice note',
                      onPressed: _uploadingMedia ? null : _startRecording,
                      icon: Icon(
                        Icons.mic_none_rounded,
                        color: inkSoft,
                        size: 22,
                      ),
                    ),
                  const SizedBox(width: DizzySpace.xs),
                  Tooltip(
                    message: 'Send message',
                    child: DizzyTactileButton(
                      width: 48,
                      height: 48,
                      padding: EdgeInsets.zero,
                      gradient: DizzyGradients.emberButton,
                      glowColor: DizzyGlow.red,
                      borderRadius: BorderRadius.circular(24),
                      onTap: _sending ? null : _sendText,
                      child: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.arrow_upward_rounded,
                              color: Colors.white,
                              size: 22,
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _composerContextBar(Color ink, Color inkSoft, Color accent) {
    final editing = _editing;
    final reply = _replyTo;
    if (editing == null && reply == null) return const SizedBox.shrink();
    final label = editing != null
        ? 'Editing message'
        : 'Replying to ${DizzyGroupService.memberNameFor(reply!.senderId)}';
    final body = (editing?.body ?? reply!.body).trim();
    return Container(
      margin: const EdgeInsets.fromLTRB(
        DizzySpace.sm,
        DizzySpace.xs,
        DizzySpace.sm,
        0,
      ),
      padding: const EdgeInsets.fromLTRB(
        DizzySpace.sm,
        DizzySpace.xxs,
        DizzySpace.xxs,
        DizzySpace.xxs,
      ),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(DizzyRadius.sm),
        border: Border(left: BorderSide(color: accent, width: 2.4)),
      ),
      child: Row(
        children: [
          Icon(
            editing != null ? Icons.edit_rounded : Icons.reply_rounded,
            size: 16,
            color: accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  body.length > 60 ? '${body.substring(0, 60)}…' : body,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: inkSoft, fontSize: 11.5),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Cancel',
            onPressed: _cancelComposerMode,
            icon: Icon(Icons.close_rounded, size: 18, color: inkSoft),
          ),
        ],
      ),
    );
  }

  Widget _emptyChat(Color ink, Color inkSoft) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(DizzySpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('👋', style: TextStyle(fontSize: 34)),
            const SizedBox(height: DizzySpace.sm),
            Text(
              'Say hi to ${widget.groupName}',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ink,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: DizzySpace.xxs),
            Text(
              'Messages show up here for everyone in the group.',
              textAlign: TextAlign.center,
              style: TextStyle(color: inkSoft, fontSize: 12.5),
            ),
          ],
        ),
      ),
    );
  }
}

/// Roster + join code + leave/delete, in one sheet.
class _RosterSheet extends StatefulWidget {
  const _RosterSheet({
    required this.groupId,
    required this.groupName,
    required this.isOwner,
    required this.roster,
    required this.myUid,
  });

  final String groupId;
  final String groupName;
  final bool isOwner;
  final List<DizzyGroupMember> roster;
  final String? myUid;

  @override
  State<_RosterSheet> createState() => _RosterSheetState();
}

class _RosterSheetState extends State<_RosterSheet> {
  bool _busy = false;
  late List<DizzyGroupMember> _roster;
  late String _groupName;
  late bool _isOwner;

  @override
  void initState() {
    super.initState();
    _roster = List<DizzyGroupMember>.of(widget.roster);
    _groupName = widget.groupName;
    _isOwner = widget.isOwner;
  }

  Future<void> _reloadRoster() async {
    final fresh = await DizzyGroupService.loadRoster(widget.groupId);
    if (!mounted || fresh.isEmpty) return;
    setState(() => _roster = fresh);
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor:
            AppThemeService.currentPalette.value.scaffoldBackgroundColor,
        title: Text(
          title,
          style: TextStyle(color: ink, fontWeight: FontWeight.w800),
        ),
        content: Text(body, style: TextStyle(color: inkSoft, fontSize: 13)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              action,
              style: const TextStyle(
                color: DizzyGlow.red,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _renameGroup() async {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final controller = TextEditingController(text: _groupName);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor:
            AppThemeService.currentPalette.value.scaffoldBackgroundColor,
        title: Text(
          'Rename group',
          style: TextStyle(color: ink, fontWeight: FontWeight.w800),
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 60,
          style: TextStyle(color: ink),
          decoration: const InputDecoration(hintText: 'Group name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () =>
                Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || name == null || name.isEmpty || name == _groupName) {
      return;
    }
    setState(() => _busy = true);
    final done = await DizzyGroupService.renameGroup(widget.groupId, name);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (done) _groupName = name;
    });
    DizzyNotify.show(
      context,
      done ? 'Group renamed.' : "Couldn't rename — check net, then try again.",
      tone: done ? NotifyTone.success : NotifyTone.warn,
    );
  }

  Future<void> _kickMember(DizzyGroupMember member) async {
    final name = DizzyGroupService.memberNameFor(member.userId);
    final ok = await _confirm(
      'Remove @$name?',
      'They will leave the group and can rejoin with the group code.',
      'Remove',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final done = await DizzyGroupService.kickMember(
      widget.groupId,
      member.userId,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (done) {
      await _reloadRoster();
    } else {
      DizzyNotify.show(
        context,
        "Couldn't remove them right now.",
        tone: NotifyTone.warn,
      );
    }
  }

  Future<void> _transferOwnership(DizzyGroupMember member) async {
    final name = DizzyGroupService.memberNameFor(member.userId);
    final ok = await _confirm(
      'Make @$name the owner?',
      'Ownership moves to them. You stay in the group as a member and will no longer be able to rename, kick or delete the group.',
      'Make owner',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final done = await DizzyGroupService.transferOwnership(
      widget.groupId,
      member.userId,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (done) _isOwner = false;
    });
    if (done) {
      await _reloadRoster();
      if (!mounted) return;
      DizzyNotify.show(
        context,
        '@$name is the owner now.',
        tone: NotifyTone.success,
      );
    } else {
      DizzyNotify.show(
        context,
        "Couldn't transfer ownership right now.",
        tone: NotifyTone.warn,
      );
    }
  }

  Future<void> _copyCode() async {
    await Clipboard.setData(ClipboardData(text: widget.groupId));
    if (!mounted) return;
    DizzyNotify.show(context, 'Code copied!', tone: NotifyTone.success);
  }

  Future<void> _confirmLeave() async {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor:
            AppThemeService.currentPalette.value.scaffoldBackgroundColor,
        title: Text(
          _isOwner ? 'Delete group?' : 'Leave group?',
          style: TextStyle(
            color: isLight ? PrismLight.ink : Colors.white,
            fontWeight: FontWeight.w800,
          ),
        ),
        content: Text(
          _isOwner
              ? 'You own this group. Deleting removes it for everyone.'
              : 'You can rejoin later with the group code.',
          style: TextStyle(color: inkSoft, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              _isOwner ? 'Delete' : 'Leave',
              style: const TextStyle(
                color: DizzyGlow.red,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    final done = await DizzyGroupService.leaveGroup(widget.groupId);
    if (!mounted) return;
    setState(() => _busy = false);
    if (!done) {
      DizzyNotify.show(
        context,
        "Couldn't do that right now — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);

    return Container(
      margin: const EdgeInsets.only(top: DizzySpace.xxl),
      decoration: BoxDecoration(
        color: palette.scaffoldBackgroundColor,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(DizzyRadius.xl),
        ),
        border: Border.all(color: hairline),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: DizzySpace.xs),
            Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: hairline,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                DizzySpace.md,
                DizzySpace.md,
                DizzySpace.md,
                DizzySpace.xs,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$_groupName · members',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: ink,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Text(
                    '${_roster.length}',
                    style: TextStyle(
                      color: inkSoft,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (_isOwner && ChatV2.enabled)
                    IconButton(
                      tooltip: 'Rename group',
                      icon: Icon(Icons.edit_rounded, color: inkSoft, size: 18),
                      onPressed: _busy ? null : _renameGroup,
                    ),
                ],
              ),
            ),
            // Join code row
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: DizzySpace.md),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: DizzySpace.sm,
                  vertical: DizzySpace.xs,
                ),
                decoration: BoxDecoration(
                  color: well,
                  borderRadius: BorderRadius.circular(DizzyRadius.md),
                  border: Border.all(color: hairline),
                ),
                child: Row(
                  children: [
                    Icon(Icons.key_rounded, size: 16, color: inkSoft),
                    const SizedBox(width: 6),
                    Expanded(
                      child: SelectableText(
                        widget.groupId,
                        maxLines: 1,
                        style: TextStyle(
                          color: ink,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _busy ? null : _copyCode,
                      child: const Text(
                        'Copy',
                        style: TextStyle(
                          color: DizzyGlow.red,
                          fontWeight: FontWeight.w800,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: DizzySpace.xs),
            Flexible(
              child: _roster.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(DizzySpace.lg),
                      child: Text(
                        'Member list is loading…',
                        style: TextStyle(color: inkSoft, fontSize: 12.5),
                      ),
                    )
                  : ValueListenableBuilder<Map<String, String>>(
                      valueListenable: DizzySocialService.resolvedNames,
                      builder: (c, _, __) {
                        return ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: DizzySpace.md,
                          ),
                          itemCount: _roster.length,
                          itemBuilder: (c, i) {
                            final m = _roster[i];
                            final me = m.userId == widget.myUid;
                            final name =
                                DizzyGroupService.memberNameFor(m.userId);
                            return Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: DizzySpace.xs,
                              ),
                              child: Row(
                                children: [
                                  PeerAvatar(
                                    avatarUrl: DizzySocialService.avatarFor(
                                      m.userId,
                                    ),
                                    fallbackName: name,
                                    radius: 16,
                                    backgroundColor: panel,
                                    textColor: ink,
                                  ),
                                  const SizedBox(width: DizzySpace.sm),
                                  Expanded(
                                    child: Text(
                                      me ? '@$name (you)' : '@$name',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: ink,
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (_isOwner && ChatV2.enabled && !me && m.role != 'owner')
                                    PopupMenuButton<String>(
                                      icon: Icon(
                                        Icons.more_vert_rounded,
                                        color: inkSoft,
                                      ),
                                      onSelected: (action) {
                                        if (action == 'kick') {
                                          unawaited(_kickMember(m));
                                        } else if (action == 'transfer') {
                                          unawaited(_transferOwnership(m));
                                        }
                                      },
                                      itemBuilder: (ctx) => [
                                        const PopupMenuItem(
                                          value: 'kick',
                                          child: Text('Remove from group'),
                                        ),
                                        const PopupMenuItem(
                                          value: 'transfer',
                                          child: Text('Make owner'),
                                        ),
                                      ],
                                    ),
                                  if (m.role == 'owner')
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: DizzyGlow.gold.withValues(
                                          alpha: 0.15,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          DizzyRadius.pill,
                                        ),
                                      ),
                                      child: const Text(
                                        'Owner',
                                        style: TextStyle(
                                          color: DizzyGlow.gold,
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            );
                          },
                        );
                      },
                    ),
            ),
            Padding(
              padding: const EdgeInsets.all(DizzySpace.md),
              child: DizzyTactileButton(
                height: 44,
                width: double.infinity,
                onTap: _busy ? null : _confirmLeave,
                border: BorderSide(
                  color: DizzyGlow.red.withValues(alpha: 0.5),
                ),
                child: Text(
                  _busy
                      ? 'Working...'
                      : (_isOwner ? 'Delete group' : 'Leave group'),
                  style: const TextStyle(
                    color: DizzyGlow.red,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
