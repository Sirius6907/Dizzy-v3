import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../cloud/cloud_client.dart';
import '../errors/app_log.dart';

/// A picked picture, already bounded to [MediaUploadService.maxBytes]
/// and (for stills) downscaled to the 1080p cap with a thumbnail.
class PickedMedia {
  const PickedMedia({
    required this.bytes,
    required this.extension,
    required this.contentType,
    this.width = 0,
    this.height = 0,
    this.thumbBytes,
  });

  final Uint8List bytes;
  final String extension;
  final String contentType;
  final int width;
  final int height;
  final Uint8List? thumbBytes;
}

/// What an upload produced: storage paths only, never URLs.
class MediaUploadResult {
  const MediaUploadResult({required this.path, this.thumbPath});

  final String path;
  final String? thumbPath;
}

/// Phase 3 (100x P4) — private chat media.
///
/// Buckets `dm-media` / `group-media` are private and path-scoped by the
/// Phase 2 migration: the FIRST path segment is the thread/group id, so the
/// storage policy can prove membership. The message row stores the storage
/// path only; a fresh 1-hour signed URL is minted on render (100x D7).
///
/// Stills are downscaled to a 1080p longest side and re-encoded as JPEG
/// (plus a 256px thumbnail) via the pure-Dart `image` package. GIFs keep
/// their animation: they are validated and uploaded untouched within the
/// same 8 MB cap.
abstract final class MediaUploadService {
  static const int maxBytes = 8 * 1024 * 1024;
  static const int maxDimension = 1080;
  static const int thumbDimension = 256;
  static const List<String> allowedExtensions = ['jpg', 'jpeg', 'png', 'webp'];

  /// Decodes [raw], caps the longest side at [maxDimension], re-encodes as
  /// JPEG and builds a thumbnail. Null when the bytes are not a decodable
  /// still picture. Pure and synchronous — unit-tested directly.
  static PickedMedia? processImageBytes(Uint8List raw) {
    final decoded = img.decodeImage(raw);
    if (decoded == null) return null;
    img.Image resized = decoded;
    final longest = math.max(decoded.width, decoded.height);
    if (longest > maxDimension) {
      resized = decoded.width >= decoded.height
          ? img.copyResize(decoded, width: maxDimension)
          : img.copyResize(decoded, height: maxDimension);
    }
    final thumb = decoded.width >= decoded.height
        ? img.copyResize(decoded, width: thumbDimension)
        : img.copyResize(decoded, height: thumbDimension);
    return PickedMedia(
      bytes: Uint8List.fromList(img.encodeJpg(resized, quality: 80)),
      extension: 'jpg',
      contentType: 'image/jpeg',
      width: resized.width,
      height: resized.height,
      thumbBytes: Uint8List.fromList(img.encodeJpg(thumb, quality: 70)),
    );
  }

  /// Dimensions of an animated GIF without touching its bytes. Null when
  /// the bytes are not a GIF.
  static ({int width, int height})? gifDimensions(Uint8List raw) {
    if (raw.length < 10) return null;
    final decoded = img.decodeImage(raw);
    if (decoded == null) return null;
    return (width: decoded.width, height: decoded.height);
  }

  static String? contentTypeFor(String ext) {
    switch (ext.toLowerCase()) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      default:
        return null;
    }
  }

  /// Opens the device picker. Null means cancelled or failed; the caller
  /// shows nothing on cancel (the existing picker convention).
  static Future<PickedMedia?> pickImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: allowedExtensions,
        withData: true,
      );
      final file = result?.files.isNotEmpty == true ? result!.files.single : null;
      if (file == null) return null;

      final ext = p
          .extension(file.name.isNotEmpty ? file.name : (file.path ?? ''))
          .replaceFirst('.', '')
          .toLowerCase();
      if (!allowedExtensions.contains(ext)) return null;
      final contentType = contentTypeFor(ext);
      if (contentType == null) return null;

      var bytes = file.bytes;
      if (bytes == null && file.path != null) {
        final f = File(file.path!);
        if (!await f.exists()) return null;
        bytes = await f.readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) return null;
      if (bytes.length > maxBytes) {
        AppLog.d('MediaUploadService: file over 8 MB, refused');
        return null;
      }
      // Downscale + re-encode (1080p cap, JPEG) with a 256px thumbnail.
      // Undecodable bytes fail soft to null (picker shows nothing).
      return processImageBytes(bytes);
    } catch (e) {
      AppLog.d('MediaUploadService.pickImage: $e');
      return null;
    }
  }

  /// Uploads into `<threadId>/<clientMsgId>.<ext>`. Returns the storage path
  /// (what belongs in `dm_messages.media_ref`), or null on failure.
  static Future<String?> uploadDm({
    required String threadId,
    required String clientMsgId,
    required PickedMedia media,
  }) => _upload(
    bucket: 'dm-media',
    scopeId: threadId,
    clientMsgId: clientMsgId,
    media: media,
  );

  static Future<String?> uploadGroup({
    required String groupId,
    required String clientMsgId,
    required PickedMedia media,
  }) => _upload(
    bucket: 'group-media',
    scopeId: groupId,
    clientMsgId: clientMsgId,
    media: media,
  );

  /// Full upload: main file plus the `<stem>_thumb.jpg` sidecar when the
  /// picked media carries one. A thumbnail failure never fails the send.
  static Future<MediaUploadResult?> uploadDmFull({
    required String threadId,
    required String clientMsgId,
    required PickedMedia media,
  }) => _uploadFull(
    bucket: 'dm-media',
    scopeId: threadId,
    clientMsgId: clientMsgId,
    media: media,
  );

  static Future<MediaUploadResult?> uploadGroupFull({
    required String groupId,
    required String clientMsgId,
    required PickedMedia media,
  }) => _uploadFull(
    bucket: 'group-media',
    scopeId: groupId,
    clientMsgId: clientMsgId,
    media: media,
  );

  static Future<MediaUploadResult?> _uploadFull({
    required String bucket,
    required String scopeId,
    required String clientMsgId,
    required PickedMedia media,
  }) async {
    final path = await _upload(
      bucket: bucket,
      scopeId: scopeId,
      clientMsgId: clientMsgId,
      media: media,
    );
    if (path == null) return null;
    String? thumbPath;
    final thumb = media.thumbBytes;
    if (thumb != null && thumb.isNotEmpty && CloudClient.isReady) {
      final tp = '$scopeId/${clientMsgId}_thumb.jpg';
      try {
        await CloudClient.db.storage.from(bucket).uploadBinary(
          tp,
          thumb,
          fileOptions: const FileOptions(contentType: 'image/jpeg'),
        );
        thumbPath = tp;
      } catch (e) {
        AppLog.d('MediaUploadService: thumbnail upload failed (soft): $e');
      }
    }
    return MediaUploadResult(path: path, thumbPath: thumbPath);
  }

  /// Raw-bytes upload for voice notes and GIFs: same private buckets and
  /// path discipline (`<scope>/<stem>.<ext>`), same 8 MB cap.
  static Future<String?> uploadBytes({
    required String bucket,
    required String scopeId,
    required String fileStem,
    required Uint8List bytes,
    required String extension,
    required String contentType,
  }) async {
    if (!CloudClient.isReady ||
        scopeId.isEmpty ||
        fileStem.isEmpty ||
        bytes.isEmpty ||
        bytes.length > maxBytes) {
      return null;
    }
    final path = '$scopeId/$fileStem.$extension';
    try {
      await CloudClient.db.storage.from(bucket).uploadBinary(
        path,
        bytes,
        fileOptions: FileOptions(contentType: contentType),
      );
      return path;
    } catch (e) {
      AppLog.d('MediaUploadService.uploadBytes($bucket): $e');
      return null;
    }
  }

  static Future<String?> _upload({
    required String bucket,
    required String scopeId,
    required String clientMsgId,
    required PickedMedia media,
  }) async {
    if (!CloudClient.isReady || scopeId.isEmpty || clientMsgId.isEmpty) {
      return null;
    }
    final path = '$scopeId/$clientMsgId.${media.extension}';
    try {
      await CloudClient.db.storage.from(bucket).uploadBinary(
        path,
        media.bytes,
        fileOptions: FileOptions(contentType: media.contentType),
      );
      return path;
    } catch (e) {
      AppLog.d('MediaUploadService.upload($bucket): $e');
      return null;
    }
  }

  /// 1-hour signed URL for a stored path. Null when unavailable.
  static Future<String?> signedUrl(
    String bucket,
    String path, {
    int seconds = 3600,
  }) async {
    if (!CloudClient.isReady || bucket.isEmpty || path.isEmpty) return null;
    try {
      return await CloudClient.db.storage
          .from(bucket)
          .createSignedUrl(path, seconds);
    } catch (e) {
      AppLog.d('MediaUploadService.signedUrl: $e');
      return null;
    }
  }
}
