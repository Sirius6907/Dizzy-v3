import 'package:flutter/material.dart';

import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/services/social/media_upload_service.dart';

/// Phase 3 (100x P4) — one image message.
///
/// The row stores a private storage path; this widget mints a short signed
/// URL on first build and renders through the project's capped image widget.
/// A missing URL is a quiet placeholder, never a broken icon or a spinner
/// that never resolves.
class ChatImageBubble extends StatefulWidget {
  const ChatImageBubble({
    super.key,
    required this.bucket,
    required this.path,
    required this.isMe,
    required this.ink,
    required this.inkSoft,
    this.caption = '',
  });

  final String bucket;
  final String path;
  final bool isMe;
  final Color ink;
  final Color inkSoft;
  final String caption;

  @override
  State<ChatImageBubble> createState() => _ChatImageBubbleState();
}

class _ChatImageBubbleState extends State<ChatImageBubble> {
  String? _url;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant ChatImageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path || oldWidget.bucket != widget.bucket) {
      _url = null;
      _loading = true;
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final url = await MediaUploadService.signedUrl(
      widget.bucket,
      widget.path,
    );
    if (!mounted) return;
    setState(() {
      _url = url;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final url = _url;
    return Container(
      constraints: const BoxConstraints(maxWidth: 260, maxHeight: 320),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: widget.isMe
            ? Colors.black.withValues(alpha: 0.18)
            : widget.ink.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(DizzyRadius.lg),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(DizzyRadius.md),
            child: _loading
                ? _placeholder()
                : url == null
                ? _placeholder(label: 'Picture unavailable')
                : Image.network(
                    url,
                    fit: BoxFit.cover,
                    width: 250,
                    height: 280,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) =>
                        _placeholder(label: 'Picture unavailable'),
                    loadingBuilder: (context, child, progress) =>
                        progress == null ? child : _placeholder(),
                  ),
          ),
          if (widget.caption.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 4),
              child: Text(
                widget.caption,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: widget.isMe ? Colors.white : widget.ink,
                  fontSize: 13,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _placeholder({String? label}) => Container(
    width: 250,
    height: 180,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: widget.ink.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(DizzyRadius.md),
    ),
    child: label == null
        ? SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: widget.inkSoft,
            ),
          )
        : Text(
            label,
            style: TextStyle(color: widget.inkSoft, fontSize: 12),
          ),
  );
}
