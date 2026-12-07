import 'package:flutter/material.dart';

import 'package:dizzy/design/dizzy_tactile.dart';
import 'package:dizzy/design/dizzy_tokens.dart';
import 'package:dizzy/design/prism_tokens.dart';
import 'package:dizzy/services/social/media_upload_service.dart';
import 'package:dizzy/services/social/social_profile_service.dart';
import 'package:dizzy/widgets/common/notify.dart';
import 'package:dizzy/widgets/social/peer_avatar.dart';

import '../../services/theme/app_theme_service.dart';

/// Phase 3 (100x P5) — the small, real identity editor.
///
/// Display name, bio (150), link and a cross-device avatar. Writes only the
/// owner's `social_profiles` row; the avatar goes to the private `avatars`
/// bucket and `avatar_path` is what peers see through `resolve_usernames`.
class EditSocialProfilePage extends StatefulWidget {
  const EditSocialProfilePage({super.key});

  @override
  State<EditSocialProfilePage> createState() => _EditSocialProfilePageState();
}

class _EditSocialProfilePageState extends State<EditSocialProfilePage> {
  final _name = TextEditingController();
  final _bio = TextEditingController();
  final _link = TextEditingController();
  SocialProfile? _profile;
  String? _avatarUrl;
  bool _tastePublic = false;
  bool _showPresence = true;
  bool _loading = true;
  bool _saving = false;
  bool _avatarBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    _link.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final profile = await SocialProfileService.loadMine();
    final url = await SocialProfileService.avatarUrl(profile?.avatarPath);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _profile = profile;
      _avatarUrl = url;
      _name.text = profile?.displayName ?? '';
      _bio.text = profile?.bio ?? '';
      _link.text = profile?.link ?? '';
      _tastePublic = profile?.tastePublic ?? false;
      _showPresence = profile?.showPresence ?? true;
    });
  }

  Future<void> _pickAvatar() async {
    if (_avatarBusy) return;
    setState(() => _avatarBusy = true);
    final media = await MediaUploadService.pickImage();
    if (media == null) {
      if (mounted) setState(() => _avatarBusy = false);
      return;
    }
    final path = await SocialProfileService.uploadAvatar(media);
    if (!mounted) return;
    setState(() => _avatarBusy = false);
    if (path == null) {
      DizzyNotify.show(
        context,
        "Couldn't upload that picture — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    final url = await SocialProfileService.avatarUrl(path);
    if (!mounted) return;
    setState(() => _avatarUrl = url);
    DizzyNotify.show(context, 'Profile picture updated.', tone: NotifyTone.success);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final ok = await SocialProfileService.save(
      displayName: _name.text,
      bio: _bio.text,
      link: _link.text,
      tastePublic: _tastePublic,
      showPresence: _showPresence,
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (!ok) {
      DizzyNotify.show(
        context,
        "Couldn't save — check net, then try again.",
        tone: NotifyTone.warn,
      );
      return;
    }
    DizzyNotify.show(context, 'Profile saved.', tone: NotifyTone.success);
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppThemeService.currentPalette.value;
    final isLight = palette.isLight;
    final ink = isLight ? PrismLight.ink : Colors.white;
    final inkSoft = isLight ? PrismLight.inkSoft : Colors.white60;
    final well = isLight ? PrismLight.raisedBottom : PrismDark.sunken;
    final hairline = isLight
        ? PrismLight.borderSubtle
        : Colors.white.withValues(alpha: 0.08);
    final accent = isLight ? PrismAccent.starTextLight : DizzyGlow.gold;

    InputDecoration deco(String hint) => InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: inkSoft, fontSize: 13),
      filled: true,
      fillColor: well,
      counterStyle: TextStyle(color: inkSoft, fontSize: 10.5),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DizzyRadius.md),
        borderSide: BorderSide(color: hairline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(DizzyRadius.md),
        borderSide: BorderSide(color: hairline),
      ),
    );

    return Scaffold(
      backgroundColor: palette.scaffoldBackgroundColor,
      appBar: AppBar(
        backgroundColor: palette.appBarBackgroundColor,
        surfaceTintColor: Colors.transparent,
        title: Text(
          'Edit profile',
          style: TextStyle(color: ink, fontWeight: FontWeight.w800),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : _save,
            child: Text(
              _saving ? 'Saving…' : 'Save',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2.2))
          : ListView(
              padding: const EdgeInsets.all(DizzySpace.lg),
              children: [
                Center(
                  child: Stack(
                    children: [
                      PeerAvatar(
                        avatarUrl: _avatarUrl,
                        fallbackName: _name.text.trim().isEmpty
                            ? 'You'
                            : _name.text.trim(),
                        radius: 44,
                        textColor: ink,
                      ),
                      Positioned(
                        right: 0,
                        bottom: 0,
                        child: Material(
                          color: accent,
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: _avatarBusy ? null : _pickAvatar,
                            child: SizedBox(
                              width: 32,
                              height: 32,
                              child: Icon(
                                _avatarBusy
                                    ? Icons.hourglass_top_rounded
                                    : Icons.camera_alt_rounded,
                                size: 17,
                                color: Colors.black,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: DizzySpace.xs),
                Center(
                  child: Text(
                    _profile?.isKids == true
                        ? 'Kids profile — no public identity'
                        : 'This picture and name appear in search and chats.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: inkSoft, fontSize: 11.5),
                  ),
                ),
                const SizedBox(height: DizzySpace.lg),
                TextField(
                  controller: _name,
                  maxLength: 40,
                  style: TextStyle(color: ink),
                  onChanged: (_) => setState(() {}),
                  decoration: deco('Display name'),
                ),
                const SizedBox(height: DizzySpace.sm),
                TextField(
                  controller: _bio,
                  maxLength: 150,
                  maxLines: 3,
                  style: TextStyle(color: ink),
                  decoration: deco('A line about what you watch'),
                ),
                const SizedBox(height: DizzySpace.sm),
                TextField(
                  controller: _link,
                  maxLength: 200,
                  keyboardType: TextInputType.url,
                  style: TextStyle(color: ink),
                  decoration: deco('Link (optional)'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    'Show my taste card',
                    style: TextStyle(color: ink, fontSize: 14),
                  ),
                  subtitle: Text(
                    'Your top genres and languages — off by default.',
                    style: TextStyle(color: inkSoft, fontSize: 12),
                  ),
                  value: _tastePublic,
                  onChanged: (v) => setState(() => _tastePublic = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    "Show when I'm active",
                    style: TextStyle(color: ink, fontSize: 14),
                  ),
                  subtitle: Text(
                    'In chats with friends only. Off keeps an aging last-seen.',
                    style: TextStyle(color: inkSoft, fontSize: 12),
                  ),
                  value: _showPresence,
                  onChanged: (v) => setState(() => _showPresence = v),
                ),
                const SizedBox(height: DizzySpace.md),
                Container(
                  padding: const EdgeInsets.all(DizzySpace.sm),
                  decoration: BoxDecoration(
                    color: well,
                    borderRadius: BorderRadius.circular(DizzyRadius.md),
                    border: Border.all(color: hairline),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.lock_outline_rounded, size: 16, color: inkSoft),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Only friends can open your profile. Kids profiles never appear in search or chats.',
                          style: TextStyle(color: inkSoft, fontSize: 11.5),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}
