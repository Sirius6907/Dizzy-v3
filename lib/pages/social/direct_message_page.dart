import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:dizzy/design/dizzy_tactile.dart';
import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/design/prism_tokens.dart';
import 'package:dizzy/widgets/tactile/dizzy_tactile_button.dart';
import 'package:dizzy/widgets/prism/prism_card.dart';
import 'package:dizzy/services/social/dizzy_social_service.dart';
import 'package:dizzy/services/social/dizzy_friend_service.dart';
import 'package:dizzy/services/social/social_hub_service.dart';
import 'package:dizzy/services/cloud/cloud_client.dart';
import 'package:dizzy/services/cloud/watch_party_service.dart';
import 'package:dizzy/services/cloud/remote_config_service.dart';
import 'package:dizzy/services/messaging/dm_outbox.dart';
import 'package:dizzy/services/social/presence_service.dart';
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
import '../../services/theme/app_theme_service.dart';
import '../settings/watch_party_page.dart';
import '../../widgets/common/notify.dart';

/// In-App Direct Message & Media Card Experience.
/// Pure OLED true-black, zero-lag 120 FPS message lists with one-tap Co-Experience join.
class DirectMessagePage extends StatefulWidget {
  final String recipientUid;
  final String recipientUsername;
  final String? recipientAvatar;

  /// Test-only seam (null in production): injects the state a live server
  /// would push so the screen's real render branches can be exercised.
  final DmScreenHarness? harness;

  const DirectMessagePage({
    super.key,
    required this.recipientUid,
    required this.recipientUsername,
    this.recipientAvatar,
    this.harness,
  });

  @override
  State<DirectMessagePage> createState() => _DirectMessagePageState();
}

/// One row of the rendered DM timeline: a server message or a still-queued
/// outbox entry (local echo). [pending] is non-null exactly for echoes.
class _DmItem {
  const _DmItem({
    required this.key,
    required this.senderId,
    required this.body,
    required this.kind,
    required this.mediaRef,
    required this.createdAt,
    this.id = '',
    this.deleted = false,
    this.editedAt,
    this.replyToId,
    this.replyPreview,
    this.server,
    this.pending,
  });

  final String key;
  final String senderId;
  final String body;
  final String kind;
  final String? mediaRef;
  final DateTime createdAt;

  /// Server row identity + Phase 2 durable-truth flags.
  final String id;
  final bool deleted;
  final DateTime? editedAt;
  final String? replyToId;
  final String? replyPreview;
  final DizzyDirectMessage? server;
  final OutboxEntry? pending;
}

class _DirectMessagePageState extends State<DirectMessagePage> {
  final TextEditingController _textController = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<DizzyDirectMessage> _messages = [];

  /// Keys that already played their entrance animation — scroll-backs
  /// must not replay it (100x P1 motion rule).
  final Set<String> _animSeen = <String>{};
  int _newBelow = 0;
  ChatEphemeralPresence? _presence;
  DateTime? _lastSeen;
  bool _searchOpen = false;
  String _searchQuery = '';
  final ValueNotifier<DateTime?> _noPing = ValueNotifier<DateTime?>(null);
  /// Message identity dedupe — history load and realtime inserts can
  /// overlap, and the outbox retry path can re-deliver the same row.
  final Set<String> _knownIds = {};
  bool _isSending = false;
  bool _partyBusy = false;
  bool _uploadingMedia = false;
  bool _recording = false;
  int _recordSecs = 0;
  Timer? _recordTimer;
  StreamSubscription<double>? _ampSub;
  final List<double> _amps = <double>[];
  bool _loadingOlder = false;
  bool _hasMore = true;

  /// Phase 2 surfaces (seen, reactions, replies, edit, tombstone, mute) are
  /// OFF unless the admin flag is explicitly true.
  bool _chatV2 = false;
  DateTime? _peerReadAt;
  DateTime? _mutedUntil;
  DizzyDirectMessage? _replyTo;
  DizzyDirectMessage? _editing;
  final Map<String, List<ChatReaction>> _reactionRows = {};
  final Set<String> _reactionIds = {};
  RealtimeChannel? _reactionChannel;
  final Map<String, GlobalKey> _messageKeys = {};
  String? _flashId;
  StreamSubscription<DmRealtimeEvent>? _harnessSub;
  ValueListenable<DateTime?>? _harnessSeen;

  String? _myUid;
  String _threadId = '';
  RealtimeChannel? _channel;

  @override
  void initState() {
    super.initState();
    _chatV2 = ChatV2.enabled;
    _myUid = widget.harness?.myUid ?? DizzyFriendService.myUid;
    ActiveThread.enter(widget.recipientUid);
    _threadId = (_myUid != null && widget.recipientUid.isNotEmpty)
        ? DizzySocialService.getThreadId(_myUid!, widget.recipientUid)
        : '';
    unawaited(_loadHistory());
    // The peer's handle and picture live in the shared resolver cache; ask
    // for this uid explicitly so opening a DM straight from a notification
    // still fills in the real identity instead of "Dizzy member".
    if (widget.recipientUid.isNotEmpty) {
      unawaited(DizzySocialService.resolveUsernames([widget.recipientUid]));
      DizzySocialService.resolvedNames.addListener(_onIdentityResolved);
    }
    // Phase 4: peer last-seen (20261212 RPC) for the header fallback.
    if (ChatV2.enabled && widget.recipientUid.isNotEmpty) {
      unawaited(
        ChatV2.peerLastSeen(widget.recipientUid).then((at) {
          if (mounted && at != null) setState(() => _lastSeen = at);
        }),
      );
    }
    // Phase 1 (100x P3): typing + foreground presence over Broadcast on
    // this thread's own channel. Zero rows; consent-gated inside.
    if (_threadId.isNotEmpty && _myUid != null) {
      _presence = ChatEphemeralPresence(
        channelName: 'chat-ephemeral:$_threadId',
        myUid: _myUid!,
      )..start();
      if (_chatV2) _presence!.peerSeen.addListener(_onPeerSeen);
    }
    // Phase E2: admin feature flag — DMs paused → Easy English line.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!RemoteConfigService.featureEnabled('dm')) {
        DizzyNotify.show(
          context,
          'Messages are paused for fixes right now. Back soon!',
          tone: NotifyTone.warn,
        );
      }
    });
  }

  /// Loads the real conversation from the server. The page previously
  /// showed only a hardcoded sample card — sends went to the DB but
  /// neither side ever saw them.
  Future<void> _loadHistory() async {
    final harness = widget.harness;
    if (harness != null) {
      _applyHarness(harness);
      return;
    }
    if (_threadId.isEmpty) return;
    final history = await DizzySocialService.loadThreadMessages(_threadId);
    if (!mounted) return;
    if (history.isNotEmpty) {
      setState(() {
        _messages
          ..clear()
          ..addAll(history);
        for (final m in _messages) {
          _remember(m);
        }
      });
      _jumpToBottom();
    }
    // Subscribe even when the thread is empty: a brand-new conversation must
    // receive its first message live.
    _subscribe();
    // Reading a thread clears its hub badge through the newest message.
    DateTime? latest;
    for (final m in history) {
      if (latest == null || m.createdAt.isAfter(latest)) latest = m.createdAt;
    }
    if (latest != null) {
      unawaited(SocialHubService.markRead(_threadId, through: latest));
    }
    if (_chatV2) {
      unawaited(_loadReceipts());
      unawaited(_loadReactions());
      unawaited(ChatV2.markDmRead(_threadId));
      unawaited(_loadMuteState());
      // Instant path: tell the peer this thread is open right now.
      _presence?.sendSeen(DateTime.now());
    }
  }

  /// Injects harness state into the exact fields the live loaders fill, then
  /// binds the peer-seen notifier and realtime stream.
  void _applyHarness(DmScreenHarness harness) {
    setState(() {
      _messages
        ..clear()
        ..addAll(harness.messages);
      for (final m in _messages) {
        _remember(m);
      }
      _peerReadAt = harness.peerReadAt;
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
    _jumpToBottom();
    final seen = harness.peerSeen;
    if (seen != null) {
      _harnessSeen = seen;
      seen.addListener(_onHarnessSeen);
    }
    _harnessSub = harness.realtimeEvents?.listen(_onHarnessEvent);
  }

  void _onHarnessSeen() {
    final at = _harnessSeen?.value;
    if (!mounted || at == null) return;
    if (_peerReadAt != null && !at.isAfter(_peerReadAt!)) return;
    setState(() => _peerReadAt = at);
  }

  void _onHarnessEvent(DmRealtimeEvent event) {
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

  /// Cold-start Seen from `dm_thread_receipts` (the peer's server cursor).
  Future<void> _loadReceipts() async {
    if (!_chatV2 || _threadId.isEmpty) return;
    final at = await ChatV2.dmPeerReadAt(_threadId, widget.recipientUid);
    if (!mounted || at == null) return;
    setState(() {
      if (_peerReadAt == null || at.isAfter(_peerReadAt!)) _peerReadAt = at;
    });
  }

  void _onPeerSeen() {
    final at = _presence?.peerSeen.value;
    if (!mounted || at == null) return;
    if (_peerReadAt != null && !at.isAfter(_peerReadAt!)) return;
    setState(() => _peerReadAt = at);
  }

  Future<void> _loadMuteState() async {
    if (!_chatV2 || _threadId.isEmpty) return;
    final until = await ChatV2.dmMutedUntil(_threadId);
    if (!mounted) return;
    setState(() => _mutedUntil = until);
  }

  Future<void> _loadReactions() async {
    if (!_chatV2) return;
    final ids = _messages
        .map((m) => m.id)
        .where((e) => e.isNotEmpty)
        .toList();
    final rows = await ChatV2.loadDmReactions(ids);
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
    _reactionChannel = ChatV2.subscribeDmReactions(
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

  Future<void> _toggleReaction(DizzyDirectMessage msg, String emoji) async {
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
        : await ChatV2.toggleDmReaction(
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
    if (ctx == null) {
      DizzyNotify.show(
        context,
        'That message is older than what is loaded.',
        tone: NotifyTone.warn,
      );
      return;
    }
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

  /// Live thread updates. Sends and receives now share one source of
  /// truth; dedupe keeps history + realtime + retries from doubling rows.
  void _subscribe() {
    if (_channel != null || _threadId.isEmpty || !CloudClient.isReady) return;
    _channel = DizzySocialService.subscribeToThread(
      _threadId,
      onMessage: (m) {
        if (_isDuplicate(m) || !mounted) return;
        _remember(m);
        setState(() => _messages.add(m));
        if (m.senderId != _myUid) {
          unawaited(SocialHubService.markRead(_threadId, through: m.createdAt));
          if (_chatV2) {
            unawaited(ChatV2.markDmRead(_threadId));
            _presence?.sendSeen(DateTime.now());
          }
          _followTail();
        }
      },
      // Phase 2: edits and tombstones are UPDATEs; a hard delete is rare but
      // must not leave a ghost bubble.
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
  }

  void _remember(DizzyDirectMessage m) {
    if (m.id.isNotEmpty) {
      _knownIds.add('id:${m.id}');
      if (_chatV2) _reactionIds.add(m.id);
    }
    if (m.clientMsgId.isNotEmpty) _knownIds.add('cmid:${m.clientMsgId}');
  }

  bool _isDuplicate(DizzyDirectMessage m) =>
      (m.id.isNotEmpty && _knownIds.contains('id:${m.id}')) ||
      (m.clientMsgId.isNotEmpty &&
          _knownIds.contains('cmid:${m.clientMsgId}'));

  void _onIdentityResolved() {
    if (mounted) setState(() {});
  }

  /// Human name for the app bar: resolved display name, then the handle the
  /// caller passed in, then a neutral label.
  String get _peerName {
    final resolved = DizzySocialService.displayNameFor(widget.recipientUid);
    if (resolved != 'Dizzy member' && resolved != 'You') return resolved;
    return widget.recipientUsername.isNotEmpty
        ? widget.recipientUsername
        : resolved;
  }

  /// Peer avatar: whatever the caller passed, else the resolver cache.
  String? get _peerAvatar {
    final passed = widget.recipientAvatar?.trim() ?? '';
    if (passed.isNotEmpty) return passed;
    return DizzySocialService.avatarFor(widget.recipientUid);
  }

  /// Handle for the '@' line: resolved handle first, else the one passed in.
  String get _peerHandle {
    final resolved = DizzySocialService.usernameFor(widget.recipientUid);
    return resolved.isNotEmpty ? resolved : widget.recipientUsername;
  }

  /// Reversed list: pixel 0 is the newest message (the tail).
  bool get _nearBottom => !_scroll.hasClients || _scroll.position.pixels <= 140;

  void _jumpToBottom() {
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

  @override
  void dispose() {
    DizzySocialService.resolvedNames.removeListener(_onIdentityResolved);
    _presence?.peerSeen.removeListener(_onPeerSeen);
    _harnessSeen?.removeListener(_onHarnessSeen);
    unawaited(_harnessSub?.cancel());
    final reactions = _reactionChannel;
    _reactionChannel = null;
    if (reactions != null && CloudClient.isReady) {
      unawaited(CloudClient.db.removeChannel(reactions));
    }
    unawaited(_presence?.dispose());
    _presence = null;
    ActiveThread.leave(widget.recipientUid);
    final channel = _channel;
    _channel = null;
    if (channel != null && CloudClient.isReady) {
      unawaited(CloudClient.db.removeChannel(channel));
    }
    _recordTimer?.cancel();
    unawaited(_ampSub?.cancel());
    if (_recording) unawaited(VoiceNoteService.cancelRecording());
    _textController.dispose();
    _noPing.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _sendMessage() async {
    // Phase E2: admin feature flag — never queue into a dead channel.
    if (!RemoteConfigService.featureEnabled('dm')) {
      if (mounted) {
        DizzyNotify.show(
          context,
          'Messages are paused for fixes right now. Back soon!',
          tone: NotifyTone.warn,
        );
      }
      return;
    }
    final text = _textController.text.trim();
    if (text.isEmpty || _isSending) return;

    // Phase 2 edit: updates the row, never appends a new message.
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
      setState(() => _isSending = true);
      _presence?.stopTyping();
      final editHook = widget.harness?.edit;
      final ok = editHook != null
          ? await editHook(editing.id, text)
          : await ChatV2.editDmMessage(editing.id, text);
      if (!mounted) return;
      setState(() {
        _isSending = false;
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

    // Phase 2 reply: the outbox echo cannot carry a quoted header, so a
    // reply is sent directly; plain text keeps the durable outbox path.
    final reply = _replyTo;
    if (_chatV2 && reply != null) {
      setState(() => _isSending = true);
      _textController.clear();
      _presence?.stopTyping();
      unawaited(HapticFeedback.lightImpact());
      final myName = DizzySocialService.currentUsername.value?.trim() ?? '';
      final preview = ChatV2.replyPreviewFor(
        myName.isEmpty ? 'Someone' : myName,
        reply.body,
      );
      final sendHook = widget.harness?.sendReply;
      final ok = sendHook != null
          ? await sendHook(
              body: text,
              replyToId: reply.id,
              replyPreview: preview,
            )
          : await DizzySocialService.sendDirectMessage(
              recipientUid: widget.recipientUid,
              body: text,
              replyToId: reply.id,
              replyPreview: preview,
            );
      if (!mounted) return;
      setState(() {
        _isSending = false;
        if (ok) _replyTo = null;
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

    setState(() => _isSending = true);
    _textController.clear();
    _presence?.stopTyping();
    unawaited(HapticFeedback.lightImpact());

    // Phase K4: written to disk BEFORE the network attempt, so a process
    // kill mid-send leaves a record the next launch retries instead of a
    // message that silently disappears. The list renders this entry as
    // the local echo (clock tick) the moment it lands in the outbox.
    final entry = await DmOutbox.enqueue(
      recipientUid: widget.recipientUid,
      recipientUsername: widget.recipientUsername,
      body: text,
    );
    _goToBottom();

    final success = await DizzySocialService.sendDirectMessage(
      recipientUid: widget.recipientUid,
      body: text,
    );

    if (success) {
      await DmOutbox.markSent(entry.id);
      if (mounted) setState(() => _isSending = false);
      // The outbox echo hands over to the server row realtime delivers:
      // ticks go clock -> double-check with no gap in between, and a
      // failed send stays visible as a retryable bubble instead of the
      // old fail-soft echo that vanished with no way back.
      return;
    }

    // Still queued: the outbox scheduler keeps trying, the pending bar
    // above the composer shows it, and tapping it retries immediately.
    await DmOutbox.recordFailure(entry.id);
    if (!mounted) return;
    setState(() => _isSending = false);
    DizzyNotify.show(
      context,
      "Couldn't send yet — saved, Dizzy will keep trying.",
      tone: NotifyTone.warn,
    );
  }

  void _startEdit(DizzyDirectMessage msg) {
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

  Future<void> _deleteMessage(DizzyDirectMessage msg) async {
    final deleteHook = widget.harness?.remove;
    final ok = deleteHook != null
        ? await deleteHook(msg.id)
        : await ChatV2.deleteDmMessage(msg.id);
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

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMore || _messages.isEmpty || _threadId.isEmpty) {
      return;
    }
    setState(() => _loadingOlder = true);
    final oldest = _messages.first.createdAt;
    final older = await DizzySocialService.loadThreadMessages(
      _threadId,
      limit: 50,
      before: oldest,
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
    if (!_chatV2 || _uploadingMedia || _threadId.isEmpty) return;
    final media = await MediaUploadService.pickImage();
    if (media == null || !mounted) return;
    setState(() => _uploadingMedia = true);
    final uploaded = await MediaUploadService.uploadDmFull(
      threadId: _threadId,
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
    // Queued before the send attempt: a kill here retries from the outbox
    // (already-uploaded bytes are reused via the stored path).
    final entry = await DmOutbox.enqueue(
      recipientUid: widget.recipientUid,
      recipientUsername: widget.recipientUsername,
      body: 'Photo',
      kind: 'image',
      mediaPath: uploaded.path,
      metaJson: jsonEncode(meta),
    );
    _goToBottom();
    final ok = await DizzySocialService.sendDirectMessage(
      recipientUid: widget.recipientUid,
      body: 'Photo',
      kind: 'image',
      mediaRef: uploaded.path,
      mediaMeta: meta,
    );
    if (ok) {
      await DmOutbox.markSent(entry.id);
    } else {
      await DmOutbox.recordFailure(entry.id);
    }
    if (!mounted) return;
    setState(() => _uploadingMedia = false);
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't send that picture yet — saved, Dizzy will keep trying.",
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
      bucket: 'dm-media',
      scopeId: _threadId,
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
    final entry = await DmOutbox.enqueue(
      recipientUid: widget.recipientUid,
      recipientUsername: widget.recipientUsername,
      body: 'Voice message',
      kind: 'voice',
      mediaPath: path,
      metaJson: jsonEncode(meta),
    );
    _goToBottom();
    final ok = await DizzySocialService.sendDirectMessage(
      recipientUid: widget.recipientUid,
      body: 'Voice message',
      kind: 'voice',
      mediaRef: path,
      mediaMeta: meta,
    );
    if (ok) {
      await DmOutbox.markSent(entry.id);
    } else {
      await DmOutbox.recordFailure(entry.id);
    }
    if (!mounted) return;
    setState(() => _uploadingMedia = false);
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't send that voice note yet — saved, Dizzy will keep trying.",
        tone: NotifyTone.warn,
      );
    }
  }

  Future<void> _sendGif() async {
    if (!_chatV2 || _uploadingMedia || _threadId.isEmpty) return;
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
      bucket: 'dm-media',
      scopeId: _threadId,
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
    final entry = await DmOutbox.enqueue(
      recipientUid: widget.recipientUid,
      recipientUsername: widget.recipientUsername,
      body: 'GIF',
      kind: 'gif',
      mediaPath: path,
      metaJson: jsonEncode(meta),
    );
    _goToBottom();
    final ok = await DizzySocialService.sendDirectMessage(
      recipientUid: widget.recipientUid,
      body: 'GIF',
      kind: 'gif',
      mediaRef: path,
      mediaMeta: meta,
    );
    if (ok) {
      await DmOutbox.markSent(entry.id);
    } else {
      await DmOutbox.recordFailure(entry.id);
    }
    if (!mounted) return;
    setState(() => _uploadingMedia = false);
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't send that GIF yet — saved, Dizzy will keep trying.",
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

  Future<void> _reportMessage(DizzyDirectMessage msg) async {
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
      threadId: _threadId,
    );
    if (!mounted) return;
    DizzyNotify.show(
      context,
      ok ? 'Report sent. Thank you.' : "Couldn't send that report.",
      tone: ok ? NotifyTone.success : NotifyTone.warn,
    );
    if (!ok || msg.senderId == _myUid) return;
    final block = await _offerBlock(msg.senderId);
    if (block != true || !mounted) return;
    final blocked = await DizzyFriendService.blockUser(msg.senderId);
    if (!mounted) return;
    DizzyNotify.show(
      context,
      blocked ? 'Blocked — they can no longer DM you.' : "Couldn't block right now.",
      tone: blocked ? NotifyTone.success : NotifyTone.warn,
    );
  }

  Future<bool?> _offerBlock(String uid) {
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
          'They will not be able to message you, and existing threads stop syncing here.',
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

  Future<void> _toggleMute() async {
    final muted = ChatV2.isMuted(_mutedUntil);
    final until = muted ? null : DateTime.now().add(const Duration(hours: 8));
    final muteHook = widget.harness?.setMuted;
    final ok = muteHook != null
        ? await muteHook(until)
        : await ChatV2.setDmMuted(_threadId, until);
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

  /// Phase K4 — the retry surface for messages still in the outbox for
  /// this conversation. Tapping retries right now; otherwise the scheduler
  /// retries on its own.
  Future<void> _retryPending() async {
    await DmOutbox.flush(
      send: (e) => DizzySocialService.sendDirectMessage(
        recipientUid: e.recipientUid,
        body: e.body,
        kind: e.kind,
        mediaRef: e.mediaPath,
        mediaMeta: DmOutbox.decodeMeta(e.metaJson),
      ),
    );
  }

  Widget _pendingBar() {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final gold = isLight ? PrismAccent.starTextLight : DizzyGlow.gold;
    return ValueListenableBuilder<List<OutboxEntry>>(
      valueListenable: DmOutbox.entries,
      builder: (context, list, _) {
        final mine = DmOutbox.forRecipient(list, widget.recipientUid);
        if (mine.isEmpty) return const SizedBox.shrink();
        return InkWell(
          onTap: _retryPending,
          child: Container(
            margin: const EdgeInsets.fromLTRB(
              DizzySpace.md,
              DizzySpace.xs,
              DizzySpace.md,
              0,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: DizzySpace.sm,
              vertical: DizzySpace.xs,
            ),
            decoration: BoxDecoration(
              color: gold.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(DizzyRadius.sm),
              border: Border.all(color: gold.withValues(alpha: 0.4)),
            ),
            child: Row(
              children: [
                Icon(Icons.schedule_rounded, size: 14, color: gold),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    mine.length == 1
                        ? '1 message not sent yet — tap to retry now'
                        : '${mine.length} messages not sent yet — tap to retry',
                    style: TextStyle(
                      color: gold,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(Icons.refresh_rounded, size: 14, color: gold),
              ],
            ),
          ),
        );
      },
    );
  }

  /// DM media card → real Watch Together.
  ///
  /// Room invite (`mediaRef: 'party:CODE'`) → join THAT room — tapping
  /// your friend's invite must take you to their room, not spin up a new
  /// one. Any other card → create a fresh room and send the invite back.
  Future<void> _watchTogetherFromCard(DizzyDirectMessage msg) async {
    if (_partyBusy) return;
    if (!WatchPartyService.isAvailable) {
      if (!mounted) return;
      DizzyNotify.show(
        context,
        'Watch Together needs net + sign-in. Then try again.',
        tone: NotifyTone.warn,
      );
      return;
    }
    setState(() => _partyBusy = true);
    try {
      final ref = (msg.mediaRef != null && msg.mediaRef!.isNotEmpty)
          ? msg.mediaRef!
          : 'dm:${widget.recipientUsername}';

      // Friend's invite: join their live room.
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
        DizzyNotify.show(
          context,
          'Joined room ${room.roomId} 🎬',
          tone: NotifyTone.success,
        );
        Navigator.of(
          context,
        ).push(MaterialPageRoute(builder: (_) => const WatchPartyPage()));
        return;
      }

      final room = await WatchPartyService.createRoom(
        title: 'Watching with @${widget.recipientUsername}',
        isPrivate: false,
      );
      if (room == null) {
        if (!mounted) return;
        DizzyNotify.show(
          context,
          "Couldn't start the room — check net, then try again.",
          tone: NotifyTone.warn,
        );
        return;
      }
      await WatchPartyService.updateCurrentMedia(
        roomId: room.roomId,
        ref: ref,
        title: msg.body,
      );
      await DizzySocialService.sendDirectMessage(
        recipientUid: widget.recipientUid,
        body: 'Join my Watch Together room: ${room.roomId}',
        kind: 'media_card',
        mediaRef: 'party:${room.roomId}',
      );
      if (!mounted) return;
      DizzyNotify.show(
        context,
        'Room ${room.roomId} is live — invite sent!',
        tone: NotifyTone.success,
      );
      Navigator.of(
        context,
      ).push(MaterialPageRoute(builder: (_) => const WatchPartyPage()));
    } finally {
      if (mounted) setState(() => _partyBusy = false);
    }
  }

  Widget _buildMediaCardBubble(DizzyDirectMessage msg, bool isMe) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final ref = msg.mediaRef ?? '';
    final isPartyInvite = ref.startsWith('party:');
    final roomCode = isPartyInvite ? ref.substring('party:'.length).trim() : null;
    final title = isPartyInvite
        ? 'Watch Together'
        : (msg.body.isNotEmpty ? msg.body : 'Media invite');
    final sub = isPartyInvite
        ? 'Room $roomCode — tap to join.'
        : 'Tap to watch together.';
    final buttonLabel = isPartyInvite ? 'Join room' : 'Watch Together';
    return Container(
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
                        style: TextStyle(
                          color: ink,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
                    _partyBusy ? 'Working...' : buttonLabel,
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
    );
  }

  /// Chronological merge of server history and still-queued outbox
  /// entries for this peer, decorated with day separators and run flags.
  List<ChatRenderItem<_DmItem>> _renderItems(List<OutboxEntry> outbox) {
    final merged = <_DmItem>[
      for (final m in _messages)
        _DmItem(
          key: m.clientMsgId.isNotEmpty ? 'srv:${m.clientMsgId}' : 'srv:${m.id}',
          senderId: m.senderId,
          body: m.body,
          kind: m.kind,
          mediaRef: m.mediaRef,
          createdAt: m.createdAt,
          id: m.id,
          deleted: m.isDeleted,
          editedAt: m.editedAt,
          replyToId: m.replyToId,
          replyPreview: m.replyPreview,
          server: m,
        ),
      for (final e in DmOutbox.forRecipient(outbox, widget.recipientUid))
        _DmItem(
          key: 'out:${e.id}',
          senderId: _myUid ?? '',
          body: e.body,
          kind: e.kind,
          mediaRef: e.mediaPath,
          createdAt: DateTime.fromMillisecondsSinceEpoch(e.createdAtMs),
          pending: e,
        ),
    ];
    final order = List<int>.generate(merged.length, (i) => i);
    order.sort((a, b) {
      final byTime = merged[a].createdAt.compareTo(merged[b].createdAt);
      return byTime != 0 ? byTime : a.compareTo(b);
    });
    var chronological = [for (final i in order) merged[i]];
    if (_searchQuery.isNotEmpty) {
      final q = _searchQuery.toLowerCase();
      chronological = chronological
          .where((m) => m.body.toLowerCase().contains(q))
          .toList();
    }
    return buildChatRenderItems<_DmItem>(
      chronological,
      senderIdOf: (m) => m.senderId,
      timeOf: (m) => m.createdAt,
    );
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

  /// Time + delivery state under the last bubble of a run. Pending echoes
  /// carry the outbox truth: clock while sending, red when exhausted.
  Widget _bubbleMeta(_DmItem item, Color inkSoft, Color accent) {
    final pending = item.pending;
    final exhausted =
        pending != null && DmOutbox.isExhausted(pending);
    // Phase 2 Seen: only for my server rows, and only on proof (the peer's
    // read cursor covers this message). Never guessed.
    final seen = _chatV2 &&
        pending == null &&
        item.id.isNotEmpty &&
        item.senderId == _myUid &&
        !item.deleted &&
        ChatV2.isSeen(_peerReadAt, item.createdAt);
    final label = exhausted
        ? '${formatChatClock(item.createdAt)} · Not sent — tap to retry'
        : seen
            ? '${formatChatClock(item.createdAt)} · Seen'
            : formatChatClock(item.createdAt);
    final tint = exhausted
        ? DizzyGlow.red
        : seen
            ? accent
            : inkSoft;
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(color: tint, fontSize: 10.5),
          ),
          if (item.editedAt != null && !item.deleted) ...[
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
          const SizedBox(width: 4),
          Icon(
            pending != null
                ? (exhausted
                      ? Icons.error_outline_rounded
                      : Icons.schedule_rounded)
                : Icons.done_all_rounded,
            size: 13,
            color: tint,
          ),
        ],
      ),
    );
  }

  /// Long-press sheet with only actions Phase 1 can honour for real:
  /// copy always; retry/remove for queued echoes. Report and mute need
  /// server state (100x P6/P2) and are deliberately absent — no dead
  /// buttons.
  Future<void> _showMessageSheet(_DmItem item) async {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final isPending = item.pending != null;
    final msg = item.server;
    // Phase 2 actions exist only when the schema does and the row is live.
    final canV2 = _chatV2 && msg != null && !item.deleted && !isPending;
    final mine = msg != null && msg.senderId == _myUid;
    if (item.deleted) return;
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
            if (item.body.trim().isNotEmpty)
              ListTile(
                leading: Icon(Icons.copy_rounded, color: ink),
                title: Text('Copy', style: TextStyle(color: ink)),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: item.body));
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
            if (canV2 && mine)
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
            if (_chatV2)
              ListTile(
                leading: Icon(
                  ChatV2.isMuted(_mutedUntil)
                      ? Icons.notifications_active_rounded
                      : Icons.notifications_off_rounded,
                  color: ink,
                ),
                title: Text(
                  ChatV2.isMuted(_mutedUntil)
                      ? 'Unmute this chat'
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
            if (isPending)
              ListTile(
                leading: Icon(Icons.refresh_rounded, color: ink),
                title: Text('Retry now', style: TextStyle(color: ink)),
                onTap: () {
                  Navigator.of(sheetCtx).pop();
                  unawaited(_retryPending());
                },
              ),
            if (isPending)
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: DizzyGlow.red,
                ),
                title: const Text(
                  'Remove from queue',
                  style: TextStyle(color: DizzyGlow.red),
                ),
                onTap: () async {
                  Navigator.of(sheetCtx).pop();
                  await DmOutbox.remove(item.pending!.id);
                  if (mounted) {
                    DizzyNotify.show(
                      context,
                      'Removed. It was never sent.',
                      tone: NotifyTone.warn,
                    );
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  /// An exhausted queued echo retries on tap; everything else is inert.
  Widget exhaustedTapWrap(_DmItem item, Widget bubble) {
    final pending = item.pending;
    if (pending == null || !DmOutbox.isExhausted(pending)) return bubble;
    return GestureDetector(onTap: _retryPending, child: bubble);
  }

  /// Phase 2 composer mode: "Replying to X" or "Editing message" above the
  /// input, with a cancel target that is bigger than the text.
  Widget _composerContextBar(Color ink, Color inkSoft, Color accent) {
    final editing = _editing;
    final reply = _replyTo;
    if (editing == null && reply == null) return const SizedBox.shrink();
    final label = editing != null
        ? 'Editing message'
        : 'Replying to ${DizzySocialService.displayNameFor(reply!.senderId)}';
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
        border: Border(
          left: BorderSide(color: accent, width: 2.4),
        ),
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

  Widget _typingRow(Color inkSoft) {
    final presence = _presence;
    if (presence == null) return const SizedBox.shrink();
    return ValueListenableBuilder<bool>(
      valueListenable: presence.peerTyping,
      builder: (context, typing, _) {
        if (!typing) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            DizzySpace.md,
            DizzySpace.xs,
            DizzySpace.md,
            0,
          ),
          child: Semantics(
            label: '$_peerName is typing',
            child: Row(
              children: [
                PeerAvatar(
                  avatarUrl: _peerAvatar,
                  fallbackName: _peerName,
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

  Widget _buildTextMessageBubble(
    _DmItem item,
    bool isMe, {
    required bool showAvatar,
    required bool showMeta,
    required bool tightTop,
  }) {
    final isLight = AppThemeService.currentPalette.value.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final panel = isLight ? PrismLight.raisedTop : PrismDark.raised;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final exhausted =
        item.pending != null && DmOutbox.isExhausted(item.pending!);
    final accent = isLight ? PrismAccent.starTextLight : DizzyGlow.gold;
    final summaries =
        _chatV2 && !item.deleted ? _reactionsFor(item.id) : const <ReactionSummary>[];

    final bubble = Container(
      constraints: const BoxConstraints(maxWidth: 300),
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
        border: isMe
            ? null
            : Border.all(
                color: exhausted ? DizzyGlow.red : hairline,
              ),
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
          if (_chatV2 &&
              !item.deleted &&
              (item.replyPreview ?? '').trim().isNotEmpty)
            ChatReplyQuote(
              text: item.replyPreview!,
              isMe: isMe,
              ink: ink,
              inkSoft: inkSoft,
              accent: isMe ? Colors.white : accent,
              onTap: (item.replyToId ?? '').isEmpty
                  ? null
                  : () => _jumpToMessage(item.replyToId!),
            ),
          if (item.deleted)
            ChatDeletedBody(
              color: inkSoft,
              isMe: isMe,
            )
          else
            Text(
              item.body,
              style: TextStyle(
                color: isMe ? Colors.white : ink,
                fontSize: 14,
              ),
            ),
        ],
      ),
    );

    final meta = showMeta ? _bubbleMeta(item, inkSoft, accent) : null;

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
                  avatarUrl: _peerAvatar,
                  fallbackName: _peerName,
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
                  bubble,
                  if (meta != null) meta,
                  if (summaries.isNotEmpty)
                    ChatReactionBar(
                      summaries: summaries,
                      onToggle: (emoji) {
                        final server = item.server;
                        if (server != null) {
                          unawaited(_toggleReaction(server, emoji));
                        }
                      },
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

  Widget _searchBar(Color ink, Color inkSoft) {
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

  /// Foreground truth only (100x P3): typing, or active-in-this-chat.
  /// Peer last-seen is owner-only RLS today, so when both broadcast
  /// sources are silent the honest fallback is the handle — never a
  /// fake "Online". Last-seen joins with the P2 RPC.
  Widget _presenceSubtitle(Color online, Color inkSoft) {
    final presence = _presence;
    if (presence == null) {
      return Text(
        _peerHandle.isNotEmpty ? '@$_peerHandle' : 'Offline',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: inkSoft, fontSize: 11),
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: presence.peerTyping,
      builder: (context, typing, _) {
        return ValueListenableBuilder<DateTime?>(
          valueListenable: presence.peerLastPing,
          builder: (context, lastPing, _) {
            final fresh =
                lastPing != null &&
                DateTime.now().difference(lastPing) <
                    const Duration(seconds: 45);
            final String label;
            final Color color;
            if (typing) {
              label = 'typing…';
              color = online;
            } else if (fresh) {
              label = 'Active now';
              color = online;
            } else if (_lastSeen != null) {
              label = ChatV2.formatRelativeSeen(_lastSeen)!;
              color = inkSoft;
            } else if (_peerHandle.isNotEmpty) {
              label = '@$_peerHandle';
              color = inkSoft;
            } else {
              label = 'Offline';
              color = inkSoft;
            }
            return Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: color, fontSize: 11),
            );
          },
        );
      },
    );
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
    final online = isLight ? PrismAccent.successTextLight : DizzyGlow.volt;
    final accent = isLight ? PrismAccent.starTextLight : DizzyGlow.gold;
    return Scaffold(
      backgroundColor: palette.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: palette.appBarBackgroundColor,
        elevation: 0,
        titleSpacing: 0,
        title: Row(
          children: [
            ValueListenableBuilder<DateTime?>(
              valueListenable: _presence?.peerLastPing ?? _noPing,
              builder: (context, lastPing, _) {
                final fresh =
                    lastPing != null &&
                    DateTime.now().difference(lastPing) <
                        const Duration(seconds: 45);
                return Stack(
                  children: [
                    PeerAvatar(
                      avatarUrl: _peerAvatar,
                      fallbackName: _peerName,
                      radius: 18,
                      backgroundColor: panel,
                      textColor: ink,
                    ),
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: fresh ? DizzyGlow.volt : Colors.grey,
                          border: Border.all(
                            color: palette.appBarBackgroundColor,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(width: DizzySpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _peerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: ink,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  _presenceSubtitle(online, inkSoft),
                ],
              ),
            ),
          ],
        ),
        actions: [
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
        ],
      ),
      body: Column(
        children: [
          if (_searchOpen) _searchBar(ink, inkSoft),
          Expanded(
            child: Stack(
              children: [
                ValueListenableBuilder<List<OutboxEntry>>(
                  valueListenable: DmOutbox.entries,
                  builder: (context, outbox, _) {
                    final items = _renderItems(outbox);
                    return GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () =>
                          FocusManager.instance.primaryFocus?.unfocus(),
                      child: ListView.builder(
                        controller: _scroll,
                        reverse: true,
                        padding: const EdgeInsets.all(DizzySpace.md),
                        itemCount:
                            items.length + (_chatV2 && _hasMore ? 1 : 0),
                        itemBuilder: (ctx, index) {
                          // Reversed list: the extra last index is the visual
                          // top, where "load older" belongs.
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
                          // Reversed list: index 0 is the newest item.
                          final render = items[items.length - 1 - index];
                          if (render.kind == ChatRenderKind.daySeparator) {
                            return ChatDaySeparator(
                              day: render.day!,
                              color: inkSoft,
                            );
                          }
                          final item = render.message!;
                          final isMe =
                              _myUid != null && item.senderId == _myUid;
                          final Widget bubble;
                          if (item.kind == 'media_card' &&
                              item.server != null) {
                            bubble = Align(
                              alignment: isMe
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: _buildMediaCardBubble(
                                item.server!,
                                isMe,
                              ),
                            );
                          } else if (item.kind == 'image' &&
                              (item.mediaRef ?? '').isNotEmpty) {
                            bubble = Align(
                              alignment: isMe
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: DizzySpace.xs,
                                ),
                                child: ChatImageBubble(
                                  bucket: 'dm-media',
                                  path: item.mediaRef!,
                                  isMe: isMe,
                                  ink: ink,
                                  inkSoft: inkSoft,
                                  caption: item.body == 'Photo'
                                      ? ''
                                      : item.body,
                                ),
                              ),
                            );
                          } else if (item.kind == 'gif' &&
                              (item.mediaRef ?? '').isNotEmpty) {
                            bubble = Align(
                              alignment: isMe
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: DizzySpace.xs,
                                ),
                                child: ChatImageBubble(
                                  bucket: 'dm-media',
                                  path: item.mediaRef!,
                                  isMe: isMe,
                                  ink: ink,
                                  inkSoft: inkSoft,
                                ),
                              ),
                            );
                          } else if (item.kind == 'voice' &&
                              (item.mediaRef ?? '').isNotEmpty) {
                            final meta = item.pending != null
                                ? DmOutbox.decodeMeta(item.pending!.metaJson)
                                : item.server?.mediaMeta;
                            bubble = Align(
                              alignment: isMe
                                  ? Alignment.centerRight
                                  : Alignment.centerLeft,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: DizzySpace.xs,
                                ),
                                child: ChatVoiceBubble(
                                  bucket: 'dm-media',
                                  path: item.mediaRef!,
                                  isMe: isMe,
                                  ink: ink,
                                  inkSoft: inkSoft,
                                  durationMs:
                                      (meta?['duration_ms'] as num?)?.toInt() ??
                                      0,
                                ),
                              ),
                            );
                          } else {
                            bubble = _buildTextMessageBubble(
                              item,
                              isMe,
                              showAvatar: render.isLastInRun,
                              showMeta: render.isLastInRun,
                              tightTop: !render.isFirstInRun,
                            );
                          }
                          final server = item.server;
                          final row = GestureDetector(
                            onLongPress: item.deleted
                                ? null
                                : () => unawaited(_showMessageSheet(item)),
                            onDoubleTap: (_chatV2 &&
                                    server != null &&
                                    !item.deleted &&
                                    item.pending == null)
                                ? () => unawaited(
                                      _toggleReaction(
                                        server,
                                        ChatV2.defaultEmoji,
                                      ),
                                    )
                                : null,
                            child: exhaustedTapWrap(item, bubble),
                          );
                          final flash = _flashId == item.id;
                          return _animatedIn(
                            item.key,
                            Container(
                              key: item.id.isEmpty
                                  ? null
                                  : _messageKeys.putIfAbsent(
                                      item.id,
                                      () => GlobalKey(),
                                    ),
                              decoration: flash
                                  ? BoxDecoration(
                                      color: accent.withValues(alpha: 0.10),
                                      borderRadius: BorderRadius.circular(
                                        DizzyRadius.md,
                                      ),
                                    )
                                  : null,
                              child: flash
                                  ? KeyedSubtree(
                                      key: ValueKey('dm-flash-${item.id}'),
                                      child: row,
                                    )
                                  : row,
                            ),
                          );
                        },
                      ),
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
                                  color: Colors.black.withValues(alpha: 0.35),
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
          _typingRow(inkSoft),
          _composerContextBar(ink, inkSoft, accent),
          _pendingBar(),
          // Bottom Tactile Input Bar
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
                          hintText: 'Message or share title...',
                          hintStyle: TextStyle(color: inkSoft, fontSize: 13),
                          border: InputBorder.none,
                        ),
                        onSubmitted: (_) => _sendMessage(),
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
                      onTap: _sendMessage,
                      child: const Icon(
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
}
