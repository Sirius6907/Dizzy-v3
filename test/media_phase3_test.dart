import 'dart:io';
import 'dart:typed_data';

import 'package:dizzy/services/messaging/dm_outbox.dart';
import 'package:dizzy/services/messaging/group_outbox.dart';
import 'package:dizzy/services/social/media_upload_service.dart';
import 'package:dizzy/services/social/voice_note_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('processImageBytes (1080p downscale + thumbnail)', () {
    test('oversized still is capped, re-encoded to JPEG, thumbnailed', () {
      // Noise (not a flat fill) so the PNG is genuinely larger than JPEG.
      final big = img.Image(width: 1100, height: 800);
      var seed = 42;
      int nextByte() {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        return (seed >> 8) & 0xff;
      }

      for (var y = 0; y < big.height; y++) {
        for (var x = 0; x < big.width; x++) {
          big.setPixelRgb(x, y, nextByte(), nextByte(), nextByte());
        }
      }
      final raw = Uint8List.fromList(img.encodePng(big));

      final picked = MediaUploadService.processImageBytes(raw);

      expect(picked, isNotNull);
      expect(picked!.extension, 'jpg');
      expect(picked.contentType, 'image/jpeg');
      expect(picked.width, 1080);
      expect(picked.height, lessThanOrEqualTo(800));
      expect(picked.thumbBytes, isNotNull);
      final thumb = img.decodeImage(picked.thumbBytes!);
      expect(thumb, isNotNull);
      expect(thumb!.width, 256);
      // JPEG output is far smaller than the source PNG.
      expect(picked.bytes.length, lessThan(raw.length));
    });

    test('small images are re-encoded without resizing', () {
      final small = img.Image(width: 100, height: 50);
      img.fill(small, color: img.ColorRgb8(10, 20, 30));
      final picked = MediaUploadService.processImageBytes(
        Uint8List.fromList(img.encodePng(small)),
      );
      expect(picked, isNotNull);
      expect(picked!.width, 100);
      expect(picked.height, 50);
      expect(picked.thumbBytes, isNotNull);
    });

    test('corrupt bytes return null', () {
      expect(
        MediaUploadService.processImageBytes(Uint8List.fromList([1, 2, 3])),
        isNull,
      );
    });

    test('bundled GIFs decode to 160x160 for meta', () {
      for (final name in [
        'react-bounce.gif',
        'react-wave.gif',
        'react-pulse.gif',
      ]) {
        final bytes = File('assets/gif/$name').readAsBytesSync();
        final dims = MediaUploadService.gifDimensions(bytes);
        expect(dims, isNotNull, reason: name);
        expect(dims!.width, 160, reason: name);
        expect(dims.height, 160, reason: name);
      }
      expect(
        MediaUploadService.gifDimensions(Uint8List.fromList([9, 9, 9])),
        isNull,
      );
    });
  });

  group('voice helpers', () {
    test('duration formatting and clamping', () {
      expect(formatVoiceDuration(0), '0:00');
      expect(formatVoiceDuration(7000), '0:07');
      expect(formatVoiceDuration(65000), '1:05');
      expect(VoiceNoteService.clampDurationMs(-5), 0);
      expect(VoiceNoteService.clampDurationMs(999999), 60000);
      expect(VoiceNoteService.clampDurationMs(1234), 1234);
    });
  });

  group('outbox meta round-trip', () {
    test('DM entry meta survives encode/decode; old entries decode null', () {
      const entry = OutboxEntry(
        id: 'e1',
        recipientUid: 'u1',
        recipientUsername: 'asha',
        body: 'Photo',
        createdAtMs: 42,
        kind: 'image',
        mediaPath: 'dm:x/1.jpg',
        metaJson: '{"w":1080,"h":540}',
      );
      final decoded = DmOutbox.decode(DmOutbox.encode([entry]));
      expect(decoded.single.metaJson, '{"w":1080,"h":540}');
      expect(DmOutbox.decodeMeta(decoded.single.metaJson), {
        'w': 1080,
        'h': 540,
      });
      expect(
        DmOutbox.decode(
          '[{"id":"old","uid":"u1","user":"asha","body":"hi","ts":1}]',
        ).single.metaJson,
        isNull,
      );
      expect(DmOutbox.decodeMeta(null), isNull);
      expect(DmOutbox.decodeMeta('not json'), isNull);
    });

    test('group entry round-trip + scheduling rules', () {
      const entry = GroupOutboxEntry(
        id: 'g1',
        groupId: 'grp:x',
        body: 'Voice message',
        createdAtMs: 100,
        kind: 'voice',
        mediaPath: 'grp:x/voice.m4a',
        metaJson: '{"duration_ms":7000,"transcript":null}',
        replyToId: 'm9',
        replyPreview: 'Asha: hi',
        attempts: 2,
        lastAttemptMs: 1000,
      );
      final decoded = GroupOutbox.decode(GroupOutbox.encode([entry]));
      expect(decoded.single.kind, 'voice');
      expect(decoded.single.replyToId, 'm9');
      expect(GroupOutbox.forGroup(decoded, 'grp:x'), hasLength(1));
      expect(GroupOutbox.forGroup(decoded, 'grp:other'), isEmpty);
      expect(GroupOutbox.isDue(entry, 1000), isFalse);
      // Well past the maximum jittered backoff for attempt 2 (4s ±20%).
      expect(GroupOutbox.isDue(entry, 1000 + 10000), isTrue);
      expect(
        GroupOutbox.isExhausted(
          const GroupOutboxEntry(
            id: 'g2',
            groupId: 'grp:x',
            body: 'x',
            createdAtMs: 0,
            attempts: GroupOutbox.maxAttempts,
          ),
        ),
        isTrue,
      );
    });

    test('group entry survives reload from the persisted store', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      GroupOutbox.resetMemory();
      await GroupOutbox.enqueue(
        groupId: 'grp:persist',
        body: 'queued while offline',
        kind: 'voice',
        mediaPath: 'grp:persist/v.m4a',
        metaJson: '{"duration_ms":3000}',
      );
      // Simulate process death: memory dropped, store kept.
      GroupOutbox.resetMemory();
      GroupOutbox.entries.value = const [];
      await GroupOutbox.load();
      final restored = GroupOutbox.forGroup(
        GroupOutbox.entries.value,
        'grp:persist',
      );
      expect(restored, hasLength(1));
      expect(restored.single.body, 'queued while offline');
      expect(DmOutbox.decodeMeta(restored.single.metaJson), {
        'duration_ms': 3000,
      });
    });
  });
}
