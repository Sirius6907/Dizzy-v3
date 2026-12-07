import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';

import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/services/social/media_upload_service.dart';
import 'package:dizzy/services/social/voice_note_service.dart';

/// Phase 3 (100x P4) — one voice-note message.
///
/// The row stores a private storage path (+ `duration_ms` in media_meta);
/// playback resolves a short signed URL, or plays a local file directly
/// for a just-recorded pending echo. The player is created lazily on the
/// first tap so merely rendering a long thread costs nothing.
class ChatVoiceBubble extends StatefulWidget {
  const ChatVoiceBubble({
    super.key,
    required this.bucket,
    required this.path,
    required this.isMe,
    required this.ink,
    required this.inkSoft,
    this.durationMs = 0,
    this.localPath,
  });

  final String bucket;
  final String path;
  final bool isMe;
  final Color ink;
  final Color inkSoft;
  final int durationMs;
  final String? localPath;

  @override
  State<ChatVoiceBubble> createState() => _ChatVoiceBubbleState();
}

class _ChatVoiceBubbleState extends State<ChatVoiceBubble> {
  Player? _player;
  String? _playableUrl;
  bool _playing = false;
  int _positionMs = 0;
  int _totalMs = 0;
  final List<StreamSubscription<dynamic>> _subs = [];

  Color get _fg => widget.isMe ? Colors.white : widget.ink;

  @override
  void initState() {
    super.initState();
    _totalMs = widget.durationMs;
    _resolve();
  }

  Future<void> _resolve() async {
    final local = widget.localPath;
    if (local != null && local.isNotEmpty && File(local).existsSync()) {
      _playableUrl = local;
      return;
    }
    final url = await MediaUploadService.signedUrl(widget.bucket, widget.path);
    if (!mounted) return;
    setState(() => _playableUrl = url);
  }

  Future<void> _toggle() async {
    final url = _playableUrl;
    if (url == null) return;
    var player = _player;
    if (player == null) {
      try {
        MediaKit.ensureInitialized();
      } catch (_) {
        // Already initialized elsewhere; ensureInitialized is idempotent
        // enough for this call site.
      }
      player = Player();
      _player = player;
      _subs.add(
        player.stream.position.listen((p) {
          if (mounted) setState(() => _positionMs = p.inMilliseconds);
        }),
      );
      _subs.add(
        player.stream.duration.listen((d) {
          if (mounted && d.inMilliseconds > 0) {
            setState(() => _totalMs = d.inMilliseconds);
          }
        }),
      );
      _subs.add(
        player.stream.playing.listen((p) {
          if (mounted) setState(() => _playing = p);
        }),
      );
      _subs.add(
        player.stream.completed.listen((done) {
          if (done && mounted) {
            setState(() {
              _playing = false;
              _positionMs = 0;
            });
          }
        }),
      );
      final playable = url.startsWith('http') ? url : 'file://$url';
      await player.open(Media(playable), play: true);
      return;
    }
    if (_playing) {
      await player.pause();
    } else {
      if (_positionMs >= _totalMs && _totalMs > 0) {
        await player.seek(Duration.zero);
      }
      await player.play();
    }
  }

  @override
  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(_player?.dispose());
    super.dispose();
  }

  // Deterministic pseudo-waveform from the path hash — voice notes have no
  // stored peaks yet, and this stays stable across rebuilds.
  List<double> get _bars {
    final seed = widget.path.hashCode;
    final rnd = math.Random(seed);
    return List<double>.generate(18, (_) => 0.3 + rnd.nextDouble() * 0.7);
  }

  @override
  Widget build(BuildContext context) {
    final total = _totalMs > 0 ? _totalMs : widget.durationMs;
    final playedFraction = total <= 0
        ? 0.0
        : (_positionMs / total).clamp(0.0, 1.0);
    final bars = _bars;
    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.symmetric(
        horizontal: DizzySpace.sm,
        vertical: DizzySpace.xs,
      ),
      decoration: BoxDecoration(
        gradient: widget.isMe ? null : null,
        color: widget.isMe
            ? null
            : widget.ink.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(DizzyRadius.lg),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            icon: Icon(
              _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: _fg,
            ),
            onPressed: _playableUrl == null ? null : _toggle,
          ),
          Expanded(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < bars.length; i++)
                  Container(
                    width: 4,
                    height: 6 + bars[i] * 18,
                    margin: EdgeInsets.only(left: i == 0 ? 0 : 3),
                    decoration: BoxDecoration(
                      color: (i / bars.length) <= playedFraction
                          ? _fg
                          : _fg.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: DizzySpace.xs),
          Text(
            formatVoiceDuration(_playing || _positionMs > 0 ? _positionMs : total),
            style: TextStyle(color: _fg, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
