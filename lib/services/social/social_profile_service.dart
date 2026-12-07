import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../cloud/cloud_client.dart';
import '../errors/app_log.dart';
import 'media_upload_service.dart';

/// Opt-in taste facts (`taste_profiles` roll-up), present on the wire only
/// when the owner set `taste_public`.
class TasteInfo {
  const TasteInfo({
    this.genres = const [],
    this.langs = const [],
    this.titles = const [],
    this.events = 0,
  });

  final List<String> genres;
  final List<String> langs;
  final List<String> titles;
  final int events;

  static List<String> _strings(dynamic v) =>
      v is List ? v.map((e) => e.toString()).toList() : const [];

  factory TasteInfo.fromJson(Map<String, dynamic> json) => TasteInfo(
    genres: _strings(json['genres']),
    langs: _strings(json['langs']),
    titles: _strings(json['titles']),
    events: (json['events'] as num?)?.toInt() ?? 0,
  );
}

/// Phase 3 (100x P5) profile fields. `social_profiles` is owner-only RLS;
/// peers are read through the security-definer RPC `social_profile_get`.
class SocialProfile {
  const SocialProfile({
    this.displayName,
    this.bio,
    this.link,
    this.avatarPath,
    this.bannerPath,
    this.isKids = false,
    this.showPresence = true,
    this.tastePublic = false,
    this.friends = 0,
    this.mutual = 0,
    this.pinnedTitles = const [],
    this.taste,
  });

  final String? displayName;
  final String? bio;
  final String? link;
  final String? avatarPath;
  final String? bannerPath;
  final bool isKids;
  final bool showPresence;
  final bool tastePublic;
  final int friends;
  final int mutual;

  /// Up to 4 owner-pinned titles: `{id, title, poster}` maps.
  final List<Map<String, dynamic>> pinnedTitles;
  final TasteInfo? taste;

  factory SocialProfile.fromJson(Map<String, dynamic> json) => SocialProfile(
    displayName: json['display_name']?.toString(),
    bio: json['bio']?.toString(),
    link: json['link']?.toString(),
    avatarPath: json['avatar_path']?.toString(),
    bannerPath: json['banner_path']?.toString(),
    isKids: json['is_kids'] == true,
    showPresence: json['show_presence'] != false,
    tastePublic: json['taste_public'] == true,
    friends: (json['friends'] as num?)?.toInt() ?? 0,
    mutual: (json['mutual'] as num?)?.toInt() ?? 0,
    pinnedTitles: json['pinned_titles'] is List
        ? (json['pinned_titles'] as List)
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList()
        : const [],
    taste: json['taste'] is Map
        ? TasteInfo.fromJson(Map<String, dynamic>.from(json['taste'] as Map))
        : null,
  );

  SocialProfile copyWith({
    String? displayName,
    String? bio,
    String? link,
    String? avatarPath,
    String? bannerPath,
    bool? showPresence,
    bool? tastePublic,
    List<Map<String, dynamic>>? pinnedTitles,
  }) => SocialProfile(
    displayName: displayName ?? this.displayName,
    bio: bio ?? this.bio,
    link: link ?? this.link,
    avatarPath: avatarPath ?? this.avatarPath,
    bannerPath: bannerPath ?? this.bannerPath,
    isKids: isKids,
    showPresence: showPresence ?? this.showPresence,
    tastePublic: tastePublic ?? this.tastePublic,
    friends: friends,
    mutual: mutual,
    pinnedTitles: pinnedTitles ?? this.pinnedTitles,
    taste: taste,
  );
}

/// Fail-soft CRUD for the signed-in user's social profile, plus the peer read
/// and the cross-device avatar upload from the Phase 0 design.
abstract final class SocialProfileService {
  static final ValueNotifier<SocialProfile?> mine =
      ValueNotifier<SocialProfile?>(null);

  static String? get _uid => CloudClient.isReady
      ? CloudClient.db.auth.currentUser?.id
      : null;

  /// Loads the signed-in user's own row. Null when offline/old schema.
  static Future<SocialProfile?> loadMine() async {
    final uid = _uid;
    if (uid == null) return null;
    try {
      final row = await CloudClient.db
          .from('social_profiles')
          .select()
          .eq('user_id', uid)
          .maybeSingle();
      if (row == null) return null;
      final profile = SocialProfile.fromJson(
        Map<String, dynamic>.from(row as Map),
      );
      mine.value = profile;
      return profile;
    } catch (e) {
      AppLog.d('SocialProfileService.loadMine: $e');
      return null;
    }
  }

  /// Peer read through `social_profile_get` (kids-only accounts return null).
  static Future<SocialProfile?> loadPeer(String userId) async {
    if (!CloudClient.isReady || userId.isEmpty) return null;
    try {
      final res = await CloudClient.db.rpc(
        'social_profile_get',
        params: {'p_user_id': userId},
      );
      if (res is Map && res.isNotEmpty) {
        return SocialProfile.fromJson(Map<String, dynamic>.from(res));
      }
      return null;
    } catch (e) {
      AppLog.d('SocialProfileService.loadPeer: $e');
      return null;
    }
  }

  /// Saves display name / bio / link (+ optional toggles). Empty strings
  /// are stored as null so the column checks (40/150/200) only see content.
  static Future<bool> save({
    String? displayName,
    String? bio,
    String? link,
    bool? tastePublic,
    bool? showPresence,
  }) async {
    final uid = _uid;
    if (uid == null) return false;
    String? clean(String? v) {
      final t = (v ?? '').trim();
      return t.isEmpty ? null : t;
    }

    try {
      await CloudClient.db.from('social_profiles').upsert({
        'user_id': uid,
        'display_name': clean(displayName),
        'bio': clean(bio),
        'link': clean(link),
        if (tastePublic != null) 'taste_public': tastePublic,
        if (showPresence != null) 'show_presence': showPresence,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'user_id');
      final current = mine.value;
      mine.value = (current ?? const SocialProfile()).copyWith(
        displayName: clean(displayName) ?? '',
        bio: clean(bio) ?? '',
        link: clean(link) ?? '',
        showPresence: showPresence,
        tastePublic: tastePublic,
      );
      // copyWith treats '' as a value; normalize empty back to null views
      // are cosmetic only — readers already null/empty-check these fields.
      return true;
    } catch (e) {
      AppLog.d('SocialProfileService.save: $e');
      return false;
    }
  }

  /// Saves the owner's pinned favourites (max 4, enforced here and in UI).
  static Future<bool> savePinnedTitles(
    List<Map<String, dynamic>> pinned,
  ) async {
    final uid = _uid;
    if (uid == null) return false;
    final trimmed = pinned.take(4).toList();
    try {
      await CloudClient.db.from('social_profiles').upsert({
        'user_id': uid,
        'pinned_titles': trimmed,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'user_id');
      mine.value = (mine.value ?? const SocialProfile()).copyWith(
        pinnedTitles: trimmed,
      );
      return true;
    } catch (e) {
      AppLog.d('SocialProfileService.savePinnedTitles: $e');
      return false;
    }
  }

  /// Uploads to the private `avatars` bucket under `<uid>/<timestamp>.<ext>`
  /// and writes `avatar_path` in the same call. Returns the path on success.
  static Future<String?> uploadAvatar(PickedMedia media) async {
    final uid = _uid;
    if (uid == null) return null;
    final path =
        '$uid/${DateTime.now().millisecondsSinceEpoch}.${media.extension}';
    try {
      await CloudClient.db.storage.from('avatars').uploadBinary(
        path,
        media.bytes,
        fileOptions: FileOptions(contentType: media.contentType),
      );
      await CloudClient.db.from('social_profiles').upsert({
        'user_id': uid,
        'avatar_path': path,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'user_id');
      final current = mine.value;
      mine.value = (current ?? const SocialProfile()).copyWith(
        avatarPath: path,
      );
      return path;
    } catch (e) {
      AppLog.d('SocialProfileService.uploadAvatar: $e');
      return null;
    }
  }

  /// Signed URL for a stored avatar path (private bucket).
  static Future<String?> avatarUrl(String? path) async {
    if (path == null || path.trim().isEmpty) return null;
    return MediaUploadService.signedUrl('avatars', path.trim());
  }
}
