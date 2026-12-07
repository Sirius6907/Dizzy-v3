import 'package:flutter/material.dart';

import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/services/social/chat_v2_service.dart';

/// Shared Phase 2 chat surfaces (100x P2): quoted reply header, tombstone
/// body, and the reaction chip row. Kept here so DM and group bubbles render
/// the same truth with one implementation.
class ChatReplyQuote extends StatelessWidget {
  const ChatReplyQuote({
    super.key,
    required this.text,
    required this.isMe,
    required this.ink,
    required this.inkSoft,
    required this.accent,
    this.onTap,
  });

  /// Denormalized preview written at send time (`Name: first 80 chars`).
  final String text;
  final bool isMe;
  final Color ink;
  final Color inkSoft;
  final Color accent;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return Semantics(
      label: 'Replying to $text',
      button: onTap != null,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.only(bottom: DizzySpace.xxs),
          padding: const EdgeInsets.symmetric(
            horizontal: DizzySpace.xs,
            vertical: DizzySpace.xxs,
          ),
          decoration: BoxDecoration(
            color: (isMe ? Colors.white : ink).withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(DizzyRadius.sm),
            border: Border(
              left: BorderSide(color: accent, width: 2.4),
            ),
          ),
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: isMe ? Colors.white70 : inkSoft,
              fontSize: 11.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// Tombstone rendering: the row still exists, the text does not (the server
/// trigger scrubbed it). Never render an empty bubble.
class ChatDeletedBody extends StatelessWidget {
  const ChatDeletedBody({super.key, required this.color, this.isMe = false});

  final Color color;
  final bool isMe;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Message deleted',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.block_rounded,
            size: 13,
            color: isMe ? Colors.white70 : color,
          ),
          const SizedBox(width: 5),
          Text(
            'Message deleted',
            style: TextStyle(
              color: isMe ? Colors.white70 : color,
              fontSize: 13,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ),
    );
  }
}

/// `emoji → count + mine` chips under a bubble. Tap toggles; 48 px target is
/// provided by the padding, not the chip's visual size.
class ChatReactionBar extends StatelessWidget {
  const ChatReactionBar({
    super.key,
    required this.summaries,
    required this.onToggle,
    required this.chipColor,
    required this.ink,
    required this.accent,
    this.isMe = false,
  });

  final List<ReactionSummary> summaries;
  final ValueChanged<String> onToggle;
  final Color chipColor;
  final Color ink;
  final Color accent;
  final bool isMe;

  @override
  Widget build(BuildContext context) {
    if (summaries.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: DizzySpace.xxs),
      child: Wrap(
        spacing: 4,
        runSpacing: 4,
        alignment: isMe ? WrapAlignment.end : WrapAlignment.start,
        children: [
          for (final s in summaries)
            Semantics(
              label:
                  '${s.emoji} ${s.count}${s.mine ? ', including you' : ''}',
              button: true,
              child: GestureDetector(
                onTap: () => onToggle(s.emoji),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 28),
                  padding: const EdgeInsets.symmetric(
                    horizontal: DizzySpace.xs,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: s.mine
                        ? accent.withValues(alpha: 0.22)
                        : chipColor,
                    borderRadius: BorderRadius.circular(DizzyRadius.pill),
                    border: Border.all(
                      color: s.mine
                          ? accent.withValues(alpha: 0.6)
                          : ink.withValues(alpha: 0.10),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(s.emoji, style: const TextStyle(fontSize: 13)),
                      if (s.count > 1) ...[
                        const SizedBox(width: 4),
                        Text(
                          '${s.count}',
                          style: TextStyle(
                            color: s.mine ? accent : ink,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
