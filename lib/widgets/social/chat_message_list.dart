import 'package:flutter/material.dart';

/// Pure grouping for chat lists (100x P1): day separators, sender runs,
/// and the flags bubbles need (avatar on the last message of a run, time
/// under it, tighter spacing inside a run). Kept free of widget types so
/// the logic is unit-testable and shared by DM and group lists.
///
/// Input must be chronological (oldest first). Render with a reversed
/// list by indexing from the end.
enum ChatRenderKind { daySeparator, message }

class ChatRenderItem<T> {
  const ChatRenderItem({
    required this.kind,
    this.message,
    this.day,
    this.isFirstInRun = false,
    this.isLastInRun = false,
  });

  final ChatRenderKind kind;
  final T? message;

  /// Local midnight of the separator (daySeparator items only).
  final DateTime? day;

  /// First message of a same-sender run split by >[runGap] or a new day.
  final bool isFirstInRun;

  /// Last message of such a run: carries the avatar and the time/ticks.
  final bool isLastInRun;
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

List<ChatRenderItem<T>> buildChatRenderItems<T>(
  List<T> chronological, {
  required String Function(T item) senderIdOf,
  required DateTime Function(T item) timeOf,
  Duration runGap = const Duration(minutes: 5),
}) {
  final out = <ChatRenderItem<T>>[];
  for (var i = 0; i < chronological.length; i++) {
    final item = chronological[i];
    final at = timeOf(item);
    final dayChanged =
        i == 0 || !_sameDay(at, timeOf(chronological[i - 1]));
    if (dayChanged) {
      out.add(
        ChatRenderItem<T>(
          kind: ChatRenderKind.daySeparator,
          day: DateTime(at.year, at.month, at.day),
        ),
      );
    }
    final prevBreaksRun = i == 0 ||
        dayChanged ||
        senderIdOf(item) != senderIdOf(chronological[i - 1]) ||
        at.difference(timeOf(chronological[i - 1])) > runGap;
    final nextBreaksRun = i == chronological.length - 1 ||
        !_sameDay(at, timeOf(chronological[i + 1])) ||
        senderIdOf(item) != senderIdOf(chronological[i + 1]) ||
        timeOf(chronological[i + 1]).difference(at) > runGap;
    out.add(
      ChatRenderItem<T>(
        kind: ChatRenderKind.message,
        message: item,
        isFirstInRun: prevBreaksRun,
        isLastInRun: nextBreaksRun,
      ),
    );
  }
  return out;
}

/// `h:mm am/pm` — the one clock format chat bubbles use.
String formatChatClock(DateTime at) {
  final h = at.hour % 12 == 0 ? 12 : at.hour % 12;
  final m = at.minute.toString().padLeft(2, '0');
  return '$h:$m ${at.hour < 12 ? 'am' : 'pm'}';
}

/// Today / Yesterday / `3 Dec 2026` for day separators.
String formatChatDayLabel(DateTime day, {DateTime? now}) {
  final today = now ?? DateTime.now();
  final todayMidnight = DateTime(today.year, today.month, today.day);
  final yesterday = todayMidnight.subtract(const Duration(days: 1));
  if (_sameDay(day, todayMidnight)) return 'Today';
  if (_sameDay(day, yesterday)) return 'Yesterday';
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${day.day} ${months[day.month - 1]} ${day.year}';
}

/// Centered day pill between message groups.
class ChatDaySeparator extends StatelessWidget {
  const ChatDaySeparator({super.key, required this.day, required this.color});

  final DateTime day;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            formatChatDayLabel(day),
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

/// Three-dot typing pulse (900 ms loop, staggered). Purely decorative —
/// always pair with a semantics label at the call site.
class TypingIndicator extends StatefulWidget {
  const TypingIndicator({super.key, required this.color});

  final Color color;

  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.of(context).disableAnimations;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final t = reduce ? 0.0 : _controller.value;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: EdgeInsets.only(left: i == 0 ? 0 : 4),
                child: Opacity(
                  opacity: 0.25 + 0.75 * _pulse(t, i),
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: widget.color,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  double _pulse(double t, int index) {
    final phase = (t + index * 0.18) % 1.0;
    // Triangle wave: rises then falls over the loop.
    return phase < 0.5 ? phase * 2 : (1.0 - phase) * 2;
  }
}
