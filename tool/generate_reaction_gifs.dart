import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart' as img;

/// One-shot generator for the three bundled reaction GIFs (160x160,
/// 12-frame loops). Run once from the repo root:
///   dart run tool/generate_reaction_gifs.dart
/// The output .gif files are the shipped assets; this script is kept so
/// they can be regenerated identically.
void main() {
  Directory('assets/gif').createSync(recursive: true);
  _bounce('assets/gif/react-bounce.gif', const [
    [255, 90, 90],
    [255, 170, 60],
    [90, 200, 120],
  ]);
  _wave('assets/gif/react-wave.gif', const [
    [80, 140, 255],
    [160, 90, 255],
    [255, 90, 180],
  ]);
  _pulse('assets/gif/react-pulse.gif', const [
    [255, 200, 60],
    [255, 120, 60],
    [255, 80, 80],
  ]);
  stdout.writeln('done');
}

img.Image _frame(int w, int h, int t, List<List<int>> palette) {
  final image = img.Image(width: w, height: h);
  // Dark stage.
  img.fill(image, color: img.ColorRgb8(24, 24, 32));
  for (var i = 0; i < palette.length; i++) {
    final c = palette[i];
    final color = img.ColorRgb8(c[0], c[1], c[2]);
    final cx = ((t * 13 + i * 52) % (w + 40)) - 20;
    final cy = (h ~/ 2) + ((i - 1) * 28);
    final r = 12 + ((t + i * 3) % 4) * 3;
    img.fillCircle(image, x: cx, y: cy, radius: r, color: color);
  }
  return image;
}

void _bounce(String path, List<List<int>> palette) =>
    _write(path, (t) => _frame(160, 160, t, palette));

void _wave(String path, List<List<int>> palette) {
  _write(path, (t) {
    final image = img.Image(width: 160, height: 160);
    img.fill(image, color: img.ColorRgb8(18, 18, 28));
    for (var x = 0; x < 160; x += 2) {
      final y = 80 + (math.sin((x + t * 14) / 160 * math.pi * 2) * 34).round();
      final c = palette[(x ~/ 40) % palette.length];
      img.fillRect(
        image,
        x1: x,
        y1: y - 6,
        x2: x + 2,
        y2: y + 6,
        color: img.ColorRgb8(c[0], c[1], c[2]),
      );
    }
    return image;
  });
}

void _pulse(String path, List<List<int>> palette) {
  _write(path, (t) {
    final image = img.Image(width: 160, height: 160);
    img.fill(image, color: img.ColorRgb8(28, 20, 24));
    final r = 26 + ((t % 6) < 3 ? 0 : 10);
    final c = palette[t % palette.length];
    img.fillCircle(
      image,
      x: 80,
      y: 80,
      radius: r,
      color: img.ColorRgb8(c[0], c[1], c[2]),
    );
    img.fillCircle(
      image,
      x: 80,
      y: 80,
      radius: (r * 0.55).round(),
      color: img.ColorRgb8(255, 255, 255),
    );
    return image;
  });
}

void _write(String path, img.Image Function(int frame) frameAt) {
  final base = frameAt(0);
  for (var t = 1; t < 12; t++) {
    base.addFrame(frameAt(t));
  }
  final bytes = img.encodeGif(base, samplingFactor: 30);
  File(path).writeAsBytesSync(bytes);
  stdout.writeln('$path ${bytes.length} bytes');
}
