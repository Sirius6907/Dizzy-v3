import 'package:flutter/material.dart';

import 'package:dizzy/design/dizzy_tokens.dart';

/// Curated bundled GIFs (Phase 3) — no third-party provider, no API key,
/// no network dependency. Regenerate with
/// `dart run tool/generate_reaction_gifs.dart`.
abstract final class ChatGifPicker {
  static const List<String> assets = [
    'assets/gif/react-bounce.gif',
    'assets/gif/react-wave.gif',
    'assets/gif/react-pulse.gif',
  ];

  /// Bottom-sheet grid. Resolves with the picked asset path, or null on
  /// cancel/dismiss.
  static Future<String?> show(BuildContext context, {required Color ink}) {
    return showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(DizzySpace.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Send a GIF',
                style: TextStyle(
                  color: ink,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: DizzySpace.sm),
              Row(
                children: [
                  for (final asset in assets) ...[
                    Expanded(
                      child: InkWell(
                        borderRadius: BorderRadius.circular(DizzyRadius.md),
                        onTap: () => Navigator.of(ctx).pop(asset),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(DizzyRadius.md),
                          child: Image.asset(
                            asset,
                            height: 96,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ),
                    ),
                    if (asset != assets.last)
                      const SizedBox(width: DizzySpace.sm),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
