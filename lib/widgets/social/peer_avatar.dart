import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/social/dizzy_social_service.dart';

/// True only for avatar values that are real remote pictures. The
/// `profiles.avatar` column also holds preset monogram keys (e.g. `?`),
/// and a device-local photo path must never reach `NetworkImage` —
/// those all fall back to the initial/token rendering below.
bool isNetworkAvatarUrl(String? value) {
  final v = value?.trim() ?? '';
  return v.startsWith('https://') || v.startsWith('http://');
}

/// The one avatar used for other people everywhere social: chat header,
/// message bubbles, inbox rows, search results, group roster.
///
/// - A real URL renders as the photo (initial stays underneath while it
///   loads or if it dies).
/// - A synced cross-device photo arrives as a **storage path**
///   (`social_profiles.avatar_path`): it is signed (1 h) via
///   [DizzySocialService.signedAvatarUrl], cached, then rendered.
/// - A short preset token (emoji / two-letter monogram) renders as text.
/// - Anything else falls back to the person's initial letter.
class PeerAvatar extends StatefulWidget {
  const PeerAvatar({
    super.key,
    required this.avatarUrl,
    required this.fallbackName,
    this.radius = 18,
    this.backgroundColor,
    this.textColor,
    this.signedUrlResolver,
  });

  /// Raw avatar value from the resolver cache / search result. May be a
  /// URL, a storage path, a preset token, or null — this widget sorts it out.
  final String? avatarUrl;
  final String fallbackName;
  final double radius;
  final Color? backgroundColor;
  final Color? textColor;

  /// Test seam / custom signer for storage paths. Defaults to
  /// [DizzySocialService.signedAvatarUrl].
  final Future<String?> Function(String raw)? signedUrlResolver;

  @override
  State<PeerAvatar> createState() => _PeerAvatarState();
}

class _PeerAvatarState extends State<PeerAvatar> {
  String? _resolvedUrl;
  String? _resolvingFor;

  String get _raw => widget.avatarUrl?.trim() ?? '';

  String get _label {
    final raw = _raw;
    if (raw.isNotEmpty &&
        !isNetworkAvatarUrl(raw) &&
        !DizzySocialService.isAvatarStoragePath(raw) &&
        raw != 'default' &&
        raw != '?' &&
        raw.length <= 2) {
      return raw;
    }
    final name = widget.fallbackName.trim();
    return name.isEmpty ? '?' : name[0].toUpperCase();
  }

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(PeerAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.avatarUrl ?? '').trim() != _raw) {
      _resolvedUrl = null;
      _resolvingFor = null;
      _resolve();
    }
  }

  void _resolve() {
    final raw = _raw;
    if (isNetworkAvatarUrl(raw)) {
      _resolvedUrl = raw;
      return;
    }
    final cached = DizzySocialService.cachedSignedAvatar(raw);
    if (cached != null) {
      _resolvedUrl = cached;
      return;
    }
    if (!DizzySocialService.isAvatarStoragePath(raw)) return;
    if (_resolvingFor == raw) return;
    _resolvingFor = raw;
    final resolver = widget.signedUrlResolver ?? DizzySocialService.signedAvatarUrl;
    unawaited(() async {
      String? url;
      try {
        url = await resolver(raw);
      } catch (_) {
        url = null; // fail-soft: initial underneath stays the rendering.
      }
      if (!mounted || _raw != raw) return;
      setState(() {
        _resolvedUrl = url;
        _resolvingFor = null;
      });
    }());
  }

  @override
  Widget build(BuildContext context) {
    final url = isNetworkAvatarUrl(_raw) ? _raw : _resolvedUrl;
    return CircleAvatar(
      radius: widget.radius,
      backgroundColor: widget.backgroundColor,
      foregroundImage: url == null ? null : NetworkImage(url),
      child: Text(
        _label,
        style: TextStyle(
          color: widget.textColor,
          fontWeight: FontWeight.bold,
          fontSize: widget.radius * 0.85,
        ),
      ),
    );
  }
}
