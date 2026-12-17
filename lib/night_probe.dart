import 'dart:io';
import 'dart:ui' as ui;

/// Ringkasan kecerahan satu frame (dari versi mini 160 px, sangat cepat).
class FrameStats {
  const FrameStats(this.p30, this.clip);

  /// Kecerahan (0-255) yang dilampaui 70% piksel -> seberapa gelap bayangan.
  final double p30;

  /// Porsi piksel yang terbakar (putih mati), 0..1.
  final double clip;
}

/// Baca frame [f] dalam ukuran kecil lalu hitung [FrameStats]. null bila gagal.
Future<FrameStats?> probeFrame(File f) async {
  try {
    final bytes = await f.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 160);
    final fi = await codec.getNextFrame();
    final img = fi.image;
    final w = img.width, h = img.height;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    img.dispose();
    codec.dispose();
    if (bd == null || w * h == 0) return null;
    final p = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
    final hist = List<int>.filled(256, 0);
    var clip = 0;
    final n = w * h;
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      final r = p[o], g = p[o + 1], b = p[o + 2];
      hist[(r * 77 + g * 150 + b * 29) >> 8]++;
      if (r >= 250 || g >= 250 || b >= 250) clip++;
    }
    var acc = 0, p30 = 0;
    for (var v = 0; v < 256; v++) {
      acc += hist[v];
      if (acc >= n * 0.3) {
        p30 = v;
        break;
      }
    }
    return FrameStats(p30.toDouble(), clip / n);
  } catch (_) {
    return null;
  }
}
