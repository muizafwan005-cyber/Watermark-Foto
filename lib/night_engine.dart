// Mesin "Mode Malam Pro" (ala HDR+/Night Sight), murni Dart tanpa Flutter.
//
// Alur:
//  1. Beberapa frame dijepret beruntun. Frame pertama = acuan.
//  2. Tiap frame berikutnya disejajarkan (global kasar -> per-tile 64 px),
//     lalu digabung dengan bobot yang menolak bagian yang bergerak (anti-ghost).
//     Menumpuk N frame menurunkan noise sekitar 1/sqrt(N).
//  3. Denoise: chroma (warna) dihaluskan kuat, luma dihaluskan dengan filter
//     bilateral yang kekuatannya mengikuti tingkat noise & seberapa banyak
//     area itu akan diterangkan.
//  4. Tone mapping lokal: bayangan diangkat sesuai kegelapan lingkungan,
//     highlight dikompres lembut agar lampu tidak makin menyilaukan.
//  5. Penajaman halus dengan "coring" supaya noise sisa tidak ikut ditajamkan.
//
// Semua kerja berat berjalan di isolate terpisah ([NightWorker]).
import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

/// Hasil akhir mesin: piksel RGBA siap pakai.
class NightResult {
  NightResult(this.rgba, this.width, this.height, this.frames);
  final Uint8List rgba;
  final int width;
  final int height;

  /// Jumlah frame yang benar-benar dipakai (1 = tanpa penumpukan).
  final int frames;
}

/// Pembungkus isolate: kirim frame satu per satu ([addFrame]), lalu [finish].
class NightWorker {
  NightWorker._(this._iso, this._send);
  final Isolate _iso;
  final SendPort _send;
  bool _closed = false;

  static Future<NightWorker> start() async {
    final boot = ReceivePort();
    final iso = await Isolate.spawn<SendPort>(_workerMain, boot.sendPort);
    final send = await boot.first as SendPort;
    return NightWorker._(iso, send);
  }

  Future<List<Object?>> _call(String cmd, Object? payload) async {
    final rp = ReceivePort();
    _send.send(<Object?>[cmd, rp.sendPort, payload]);
    final r = await rp.first as List<Object?>;
    rp.close();
    if (r[0] == 'err') throw StateError(r[1] as String);
    return r;
  }

  /// Tambah satu frame RGBA. Mengembalikan true bila frame dipakai
  /// (false = ditolak karena ukuran beda / sejajar gagal / terlalu banyak).
  ///
  /// [dark] = true untuk frame yang sengaja digelapkan (EV negatif). Frame
  /// ini hanya dipakai untuk memulihkan bagian terang yang terbakar (HDR),
  /// dan harus dikirim SETELAH minimal satu frame biasa.
  Future<bool> addFrame(Uint8List rgba, int w, int h,
      {bool dark = false}) async {
    final r = await _call('add', <Object?>[
      TransferableTypedData.fromList(<Uint8List>[rgba]),
      w,
      h,
      dark
    ]);
    return r[1] as bool;
  }

  Future<NightResult> finish({double sharpen = 0.6}) async {
    final r = await _call('finish', <Object?>[sharpen]);
    final data = (r[1] as TransferableTypedData).materialize().asUint8List();
    return NightResult(data, r[2] as int, r[3] as int, r[4] as int);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _iso.kill(priority: Isolate.immediate);
  }
}

void _workerMain(SendPort boot) {
  final port = ReceivePort();
  boot.send(port.sendPort);
  final st = NightStacker();
  port.listen((dynamic msg) {
    final m = msg as List<Object?>;
    final cmd = m[0] as String;
    final reply = m[1] as SendPort;
    try {
      final p = m[2] as List<Object?>;
      if (cmd == 'add') {
        final data = (p[0] as TransferableTypedData).materialize().asUint8List();
        final ok = st.add(data, p[1] as int, p[2] as int, dark: p[3] as bool);
        reply.send(<Object?>['ok', ok]);
      } else if (cmd == 'finish') {
        final out = st.finish(sharpen: (p[0] as num).toDouble());
        reply.send(<Object?>[
          'ok',
          TransferableTypedData.fromList(<Uint8List>[out]),
          st.width,
          st.height,
          st.used,
        ]);
      } else {
        reply.send(<Object?>['err', 'perintah tidak dikenal: $cmd']);
      }
    } catch (e) {
      reply.send(<Object?>['err', '$e']);
    }
  });
}

class _Plane {
  _Plane(this.d, this.w, this.h);
  final Uint8List d;
  final int w;
  final int h;
}

class _Grid {
  _Grid(this.d, this.w, this.h);
  final Float32List d;
  final int w;
  final int h;
}

/// Penumpuk frame + pengolah akhir. Bisa dipakai langsung (tanpa isolate)
/// untuk pengujian.
class NightStacker {
  static const int _tile = 64;
  static const int _maxFrames = 15; // bobot 16/frame -> jumlah muat di 8 bit/16 bit

  int width = 0;
  int height = 0;
  int used = 0;
  Uint8List? _refY;
  _Plane? _refY1;
  Uint16List? _sum; // jumlah (nilai * bobot) per kanal
  Uint8List? _wsum; // jumlah bobot per piksel
  // Frame gelap (HDR): penumpuk terpisah + rasio eksposur terhadap frame biasa.
  Uint16List? _dsum;
  Uint8List? _dws;
  int _darkN = 0;
  double _darkK = 1;
  String lastInfo = '';

  static final Float32List _lin256 = () {
    final l = Float32List(256);
    for (var i = 0; i < 256; i++) {
      l[i] = math.pow(i / 255.0, 2.2).toDouble();
    }
    return l;
  }();
  static final Uint8List _gam4096 = () {
    final g = Uint8List(4096);
    for (var i = 0; i < 4096; i++) {
      g[i] = (math.pow(i / 4095.0, 1 / 2.2) * 255.0).round();
    }
    return g;
  }();

  /// Rasio kecerahan (linear) frame acuan terhadap frame gelap, dari piksel
  /// bernada tengah. 0 = tidak bisa ditaksir.
  static double _estimateK(Uint8List ref, Uint8List fy, int n) {
    double sr = 0, sd = 0;
    var cnt = 0;
    for (var i = 0; i < n; i += 7) {
      final r = ref[i], d = fy[i];
      if (r >= 40 && r <= 215 && d >= 8 && d <= 240) {
        sr += _lin256[r];
        sd += _lin256[d];
        cnt++;
      }
    }
    if (cnt < n ~/ 400 || sd <= 0) return 0;
    return sr / sd;
  }

  /// Terangkan luma frame gelap (di ruang linear) agar sebanding dengan acuan,
  /// khusus untuk penyejajaran & penilaian gerak.
  static Uint8List _normalizeDark(Uint8List fy, double k, int n) {
    final o = Uint8List(n);
    for (var i = 0; i < n; i++) {
      var v = _lin256[fy[i]] * k;
      if (v > 1) v = 1;
      o[i] = _gam4096[(v * 4095).round()];
    }
    return o;
  }

  static Uint8List _luma(Uint8List p, int n) {
    final y = Uint8List(n);
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      y[i] = (p[o] * 77 + p[o + 1] * 150 + p[o + 2] * 29) >> 8;
    }
    return y;
  }

  static _Plane _down2(Uint8List s, int w, int h) {
    final w2 = w >> 1, h2 = h >> 1;
    final d = Uint8List(w2 * h2);
    for (var y = 0; y < h2; y++) {
      final r0 = 2 * y * w;
      for (var x = 0; x < w2; x++) {
        final i = r0 + 2 * x;
        d[y * w2 + x] = (s[i] + s[i + 1] + s[i + w] + s[i + w + 1] + 2) >> 2;
      }
    }
    return _Plane(d, w2, h2);
  }

  /// Cari (dx,dy) sehingga b[y+dy][x+dx] paling mirip a[y][x].
  static (int, int) _globalSearch(
      Uint8List a, Uint8List b, int w, int h, int cx, int cy, int r) {
    final int m = r + math.max<int>(cx.abs(), cy.abs()) + 1;
    if (w - 2 * m < 16 || h - 2 * m < 16) return (cx, cy);
    final samples = ((w - 2 * m + 1) >> 1) * ((h - 2 * m + 1) >> 1);
    final pen = samples * 0.2; // lebih suka pergeseran kecil bila ragu
    var best = double.infinity;
    var bx = cx, by = cy;
    for (var dy = cy - r; dy <= cy + r; dy++) {
      for (var dx = cx - r; dx <= cx + r; dx++) {
        final p = pen * ((dx - cx).abs() + (dy - cy).abs());
        var sad = 0;
        var skip = false;
        for (var y = m; y < h - m; y += 2) {
          final ra = y * w, rb = (y + dy) * w + dx;
          for (var x = m; x < w - m; x += 2) {
            final d = a[ra + x] - b[rb + x];
            sad += d < 0 ? -d : d;
          }
          if (sad + p >= best) {
            skip = true;
            break;
          }
        }
        if (!skip && sad + p < best) {
          best = sad + p;
          bx = dx;
          by = dy;
        }
      }
    }
    return (bx, by);
  }

  /// Selisih rata-rata satu tile pada pergeseran (dx,dy). -1 = di luar gambar,
  /// 1e9 = lebih buruk dari batas [limit] (dihentikan lebih awal).
  static double _tileMad(Uint8List a, Uint8List b, int w, int h, int x0, int y0,
      int x1, int y1, int dx, int dy, double limit) {
    if (x0 + dx < 0 || x1 + dx > w || y0 + dy < 0 || y1 + dy > h) return -1;
    final cols = ((x1 - x0) + 1) >> 1;
    final rows = ((y1 - y0) + 1) >> 1;
    final total = rows * cols;
    final limSum = limit * total;
    var sad = 0;
    for (var y = y0; y < y1; y += 2) {
      final ra = y * w, rb = (y + dy) * w + dx;
      for (var x = x0; x < x1; x += 2) {
        final d = a[ra + x] - b[rb + x];
        sad += d < 0 ? -d : d;
      }
      if (sad > limSum) return 1e9;
    }
    return sad / total;
  }

  /// Tambah frame. Pertama = acuan. Mengembalikan true bila dipakai.
  bool add(Uint8List rgba, int fw, int fh, {bool dark = false}) {
    if (used == 0) {
      if (dark) return false; // frame gelap butuh acuan biasa dulu
      width = fw;
      height = fh;
      final n = fw * fh;
      final y = _luma(rgba, n);
      _refY = y;
      _refY1 = _down2(y, fw, fh);
      final sum = Uint16List(n * 3);
      final ws = Uint8List(n);
      for (var i = 0, o = 0, s = 0; i < n; i++, o += 4, s += 3) {
        sum[s] = rgba[o] * 16;
        sum[s + 1] = rgba[o + 1] * 16;
        sum[s + 2] = rgba[o + 2] * 16;
        ws[i] = 16;
      }
      _sum = sum;
      _wsum = ws;
      used = 1;
      lastInfo = 'acuan';
      return true;
    }
    if (fw != width || fh != height) return false;
    if (dark ? _darkN >= 2 : used >= _maxFrames) return false;
    final w = width, h = height, n = w * h;
    final ref = _refY!;
    var fy = _luma(rgba, n);
    var kEst = 1.0;
    if (dark) {
      kEst = _estimateK(ref, fy, n);
      if (kEst < 1.4 || kEst > 24) {
        lastInfo = 'frame gelap ditolak (K=${kEst.toStringAsFixed(2)})';
        return false;
      }
      fy = _normalizeDark(fy, kEst, n);
    }

    // --- 1) pergeseran global (kasar ke halus) ---
    final f1 = _down2(fy, w, h);
    final f2 = _down2(f1.d, f1.w, f1.h);
    final f3 = _down2(f2.d, f2.w, f2.h);
    final r1 = _refY1!;
    final r2 = _down2(r1.d, r1.w, r1.h);
    final r3 = _down2(r2.d, r2.w, r2.h);
    var (gx, gy) = _globalSearch(r3.d, f3.d, r3.w, r3.h, 0, 0, 10);
    (gx, gy) = _globalSearch(r2.d, f2.d, r2.w, r2.h, gx * 2, gy * 2, 2);
    (gx, gy) = _globalSearch(r1.d, f1.d, r1.w, r1.h, gx * 2, gy * 2, 2);
    gx *= 2;
    gy *= 2;

    // --- 2) pergeseran per tile ---
    final tx = (w + _tile - 1) ~/ _tile, ty = (h + _tile - 1) ~/ _tile;
    final tdx = Int32List(tx * ty), tdy = Int32List(tx * ty);
    final tmad = Float32List(tx * ty);
    for (var j = 0; j < ty; j++) {
      final y0 = j * _tile, y1 = math.min(h, y0 + _tile);
      for (var i = 0; i < tx; i++) {
        final x0 = i * _tile, x1 = math.min(w, x0 + _tile);
        final base = _tileMad(ref, fy, w, h, x0, y0, x1, y1, gx, gy, 1e9);
        var bestCost = base < 0 ? 1e9 : base;
        var bestMad = base;
        var bdx = gx, bdy = gy;
        for (var dy = gy - 3; dy <= gy + 3; dy++) {
          for (var dx = gx - 3; dx <= gx + 3; dx++) {
            if (dx == gx && dy == gy) continue;
            final pen = 0.5 * ((dx - gx).abs() + (dy - gy).abs());
            final m = _tileMad(ref, fy, w, h, x0, y0, x1, y1, dx, dy,
                bestCost - pen);
            if (m < 0) continue;
            if (m + pen < bestCost) {
              bestCost = m + pen;
              bestMad = m;
              bdx = dx;
              bdy = dy;
            }
          }
        }
        final k = j * tx + i;
        if (base >= 0 && base - bestMad < 1.0) {
          // tile datar / tidak meyakinkan -> ikut pergeseran global
          tdx[k] = gx;
          tdy[k] = gy;
          tmad[k] = base;
        } else if (bestCost >= 1e8) {
          tdx[k] = gx;
          tdy[k] = gy;
          tmad[k] = 1e9;
        } else {
          tdx[k] = bdx;
          tdy[k] = bdy;
          tmad[k] = bestMad;
        }
      }
    }

    // --- 3) ambang anti-ghost mengikuti tingkat noise frame ini ---
    final mads = <double>[
      for (final v in tmad)
        if (v < 1e8) v
    ]..sort();
    if (mads.isEmpty) {
      lastInfo = 'gagal sejajar';
      return false;
    }
    final noiseMad = mads[mads.length ~/ 2];
    final t1 = math.max(12.0, noiseMad * 3.0);
    final t2 = t1 * 2.0;
    final tileGate = math.max(18.0, noiseMad * 1.8 + 4);
    var good = 0;
    for (final v in tmad) {
      if (v <= tileGate) good++;
    }
    if (good < tmad.length * 0.30) {
      lastInfo = 'frame ditolak (terlalu banyak bergerak)';
      return false;
    }

    // --- 4) gabungkan ---
    Uint16List sum;
    Uint8List ws;
    if (dark) {
      sum = _dsum ??= Uint16List(n * 3);
      ws = _dws ??= Uint8List(n);
    } else {
      sum = _sum!;
      ws = _wsum!;
    }
    final ti1 = t1.round(), ti2 = t2.round();
    final span = math.max(1, ti2 - ti1);
    for (var j = 0; j < ty; j++) {
      final y0 = j * _tile, y1 = math.min(h, y0 + _tile);
      for (var i = 0; i < tx; i++) {
        final k = j * tx + i;
        if (tmad[k] > tileGate) continue;
        final x0 = i * _tile, x1 = math.min(w, x0 + _tile);
        final dx = tdx[k], dy = tdy[k];
        final xs = math.max(x0, -dx), xe = math.min(x1, w - dx);
        for (var y = y0; y < y1; y++) {
          final sy = y + dy;
          if (sy < 0 || sy >= h) continue;
          final ro = y * w, so = sy * w + dx;
          for (var x = xs; x < xe; x++) {
            final p = ro + x, q = so + x;
            var d = fy[q] - ref[p];
            if (d < 0) d = -d;
            int wt;
            if (d <= ti1 || (dark && ref[p] >= 245)) {
              // (acuan terbakar: justru di sini frame gelap dibutuhkan)
              wt = 16;
            } else if (d >= ti2) {
              continue;
            } else {
              wt = (16 * (ti2 - d)) ~/ span;
              if (wt <= 0) continue;
            }
            final s = p * 3, o = q * 4;
            sum[s] += rgba[o] * wt;
            sum[s + 1] += rgba[o + 1] * wt;
            sum[s + 2] += rgba[o + 2] * wt;
            ws[p] += wt;
          }
        }
      }
    }
    if (dark) {
      _darkN++;
      _darkK = (_darkK * (_darkN - 1) + kEst) / _darkN;
    } else {
      used++;
    }
    lastInfo = '${dark ? 'GELAP K=${kEst.toStringAsFixed(2)} ' : ''}g=($gx,$gy) noiseMad=${noiseMad.toStringAsFixed(1)} '
        'tileOK=$good/${tmad.length}';
    return true;
  }

  /// Hanya untuk pengujian: rata-rata berbobot mentah (tanpa pengolahan lain).
  Uint8List debugAverage() {
    final n = width * height;
    final sum = _sum!, ws = _wsum!;
    final o = Uint8List(n * 4);
    for (var i = 0, s = 0; i < n; i++, s += 3) {
      final inv = 1.0 / ws[i];
      o[i * 4] = (sum[s] * inv).round();
      o[i * 4 + 1] = (sum[s + 1] * inv).round();
      o[i * 4 + 2] = (sum[s + 2] * inv).round();
      o[i * 4 + 3] = 255;
    }
    return o;
  }

  // ------------------------------------------------------------------
  // Pengolahan akhir
  // ------------------------------------------------------------------

  static _Grid _downBlur(Float32List src, int w, int h, int f, int passes) {
    final gw = (w + f - 1) ~/ f, gh = (h + f - 1) ~/ f;
    var g = Float32List(gw * gh);
    for (var gy = 0; gy < gh; gy++) {
      final y0 = gy * f, y1 = math.min(h, y0 + f);
      for (var gx = 0; gx < gw; gx++) {
        final x0 = gx * f, x1 = math.min(w, x0 + f);
        double s = 0;
        for (var y = y0; y < y1; y++) {
          final ro = y * w;
          for (var x = x0; x < x1; x++) {
            s += src[ro + x];
          }
        }
        g[gy * gw + gx] = s / ((y1 - y0) * (x1 - x0));
      }
    }
    for (var p = 0; p < passes; p++) {
      g = _blur3(g, gw, gh);
    }
    return _Grid(g, gw, gh);
  }

  static Float32List _blur3(Float32List s, int w, int h) {
    final t = Float32List(w * h), o = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      final ro = y * w;
      for (var x = 0; x < w; x++) {
        final l = x > 0 ? x - 1 : 0, r = x < w - 1 ? x + 1 : w - 1;
        t[ro + x] = (s[ro + l] + s[ro + x] + s[ro + r]) / 3;
      }
    }
    for (var y = 0; y < h; y++) {
      final u = (y > 0 ? y - 1 : 0) * w, d = (y < h - 1 ? y + 1 : h - 1) * w;
      final ro = y * w;
      for (var x = 0; x < w; x++) {
        o[ro + x] = (t[u + x] + t[ro + x] + t[d + x]) / 3;
      }
    }
    return o;
  }

  /// Perbesar grid kecil ke ukuran penuh (bilinear, titik tengah piksel).
  static Float32List _up(_Grid g, int w, int h, int f) {
    final out = Float32List(w * h);
    final xi = Int32List(w);
    final xt = Float32List(w);
    for (var x = 0; x < w; x++) {
      var fx = (x + 0.5) / f - 0.5;
      if (fx < 0) fx = 0;
      var i0 = fx.floor();
      double t;
      if (i0 >= g.w - 1) {
        i0 = g.w - 1;
        t = 0;
      } else {
        t = fx - i0;
      }
      xi[x] = i0;
      xt[x] = t;
    }
    for (var y = 0; y < h; y++) {
      var fy = (y + 0.5) / f - 0.5;
      if (fy < 0) fy = 0;
      var j0 = fy.floor();
      double ty;
      if (j0 >= g.h - 1) {
        j0 = g.h - 1;
        ty = 0;
      } else {
        ty = fy - j0;
      }
      final j1 = ty == 0 ? j0 : j0 + 1;
      final r0 = j0 * g.w, r1 = j1 * g.w, ro = y * w;
      for (var x = 0; x < w; x++) {
        final i0 = xi[x];
        final i1 = xt[x] == 0 ? i0 : i0 + 1;
        final t = xt[x];
        final top = g.d[r0 + i0] * (1 - t) + g.d[r0 + i1] * t;
        final bot = g.d[r1 + i0] * (1 - t) + g.d[r1 + i1] * t;
        out[ro + x] = top * (1 - ty) + bot * ty;
      }
    }
    return out;
  }

  static Float32List _lowpass(Float32List s, int w, int h, int f, int passes) =>
      _up(_downBlur(s, w, h, f, passes), w, h, f);

  /// Perkiraan sigma noise luma (Immerkaer, memakai median agar tahan tepi).
  static double _estimateSigma(Float32List y, int w, int h) {
    if (w < 8 || h < 8) return 8;
    final hist = List<int>.filled(2048, 0);
    var cnt = 0;
    for (var j = 1; j < h - 1; j += 3) {
      for (var i = 1; i < w - 1; i += 3) {
        final o = j * w + i;
        final r = 4 * y[o] -
            2 * (y[o - 1] + y[o + 1] + y[o - w] + y[o + w]) +
            (y[o - w - 1] + y[o - w + 1] + y[o + w - 1] + y[o + w + 1]);
        var a = r < 0 ? -r : r;
        if (a > 2047) a = 2047;
        hist[a.toInt()]++;
        cnt++;
      }
    }
    var acc = 0, med = 0;
    for (var v = 0; v < hist.length; v++) {
      acc += hist[v];
      if (acc * 2 >= cnt) {
        med = v;
        break;
      }
    }
    return (med + 0.5) / (0.6745 * 6);
  }

  /// Buang piksel "garam-merica": bila beda jauh dari rata-rata 8 tetangga,
  /// diganti rata-rata tetangga (bilateral biasa menganggapnya tepi).
  static void _despeckle(Float32List y, int w, int h, double thr) {
    for (var j = 1; j < h - 1; j++) {
      final ro = j * w;
      for (var i = 1; i < w - 1; i++) {
        final o = ro + i;
        final m = (y[o - w - 1] + y[o - w] + y[o - w + 1] + y[o - 1] +
                y[o + 1] + y[o + w - 1] + y[o + w] + y[o + w + 1]) /
            8;
        final d = y[o] - m;
        if (d > thr || d < -thr) y[o] = m;
      }
    }
  }

  static Float32List _bilateral(
      Float32List src, int w, int h, Float32List gain, double sigmaR) {
    const r = 2;
    final pw = w + 2 * r;
    final pad = Float32List(pw * (h + 2 * r));
    for (var y = 0; y < h + 2 * r; y++) {
      var sy = y - r;
      if (sy < 0) {
        sy = 0;
      } else if (sy >= h) {
        sy = h - 1;
      }
      final so = sy * w, po = y * pw;
      for (var x = 0; x < pw; x++) {
        var sx = x - r;
        if (sx < 0) {
          sx = 0;
        } else if (sx >= w) {
          sx = w - 1;
        }
        pad[po + x] = src[so + sx];
      }
    }
    final ws = Float32List(25);
    for (var dy = -r; dy <= r; dy++) {
      for (var dx = -r; dx <= r; dx++) {
        ws[(dy + r) * 5 + dx + r] =
            math.exp(-(dx * dx + dy * dy) / (2 * 1.3 * 1.3));
      }
    }
    const mult = <double>[1.0, 1.4, 1.9];
    final luts = <Float32List>[];
    for (final m in mult) {
      final s = sigmaR * m;
      final l = Float32List(256);
      for (var d = 0; d < 256; d++) {
        l[d] = math.exp(-(d * d) / (2 * s * s));
      }
      luts.add(l);
    }
    final out = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final c = pad[(y + r) * pw + x + r];
        final g = gain[y * w + x];
        final lut = g < 1.4 ? luts[0] : (g < 2.3 ? luts[1] : luts[2]);
        double sw = 0, sv = 0;
        var k = 0;
        for (var dy = 0; dy < 5; dy++) {
          final ro = (y + dy) * pw + x;
          for (var dx = 0; dx < 5; dx++) {
            final v = pad[ro + dx];
            var d = v - c;
            if (d < 0) d = -d;
            var di = d.toInt();
            if (di > 255) di = 255;
            final wt = ws[k++] * lut[di];
            sw += wt;
            sv += wt * v;
          }
        }
        out[y * w + x] = sv / sw;
      }
    }
    return out;
  }

  /// Rata-ratakan lalu rapikan: denoise + tone mapping + penajaman.
  /// Mengembalikan RGBA (alpha 255) berukuran [width] x [height].
  Uint8List finish({double sharpen = 0.6}) {
    if (used == 0) throw StateError('belum ada frame');
    final sw = Stopwatch()..start();
    final tm = <String>[];
    void lap(String n) {
      tm.add('$n=${sw.elapsedMilliseconds}');
      sw.reset();
    }

    final w = width, h = height, n = w * h;
    final sum = _sum!, ws = _wsum!;
    final stacked = used >= 3;

    // 1) rata-rata berbobot (+ gabung HDR bila ada frame gelap) -> Y, Cb, Cr
    final dsum = _dsum, dws = _dws;
    final hdr = dsum != null && dws != null && _darkN > 0;
    final kk = _darkK;
    final lin1 = Float32List(1021);
    for (var i = 0; i < 1021; i++) {
      lin1[i] = math.pow(i / 4.0 / 255.0, 2.2).toDouble();
    }
    final emax = math.max(1.5, kk);
    const knee = 0.75;
    var hdrPix = 0;
    final yP = Float32List(n), cbP = Float32List(n), crP = Float32List(n);
    for (var i = 0, s = 0; i < n; i++, s += 3) {
      final inv = 1.0 / ws[i];
      var r = sum[s] * inv, g = sum[s + 1] * inv, b = sum[s + 2] * inv;
      if (hdr) {
        // bobot frame biasa: 1 di area normal, 0 di area terbakar
        final v = r > g ? (r > b ? r : b) : (g > b ? g : b);
        var wn = (250 - v) / 45;
        wn = wn < 0 ? 0 : (wn > 1 ? 1 : wn);
        final dw = dws[i];
        if (dw == 0) wn = 1;
        var lr = lin1[(r * 4).round()];
        var lg = lin1[(g * 4).round()];
        var lb = lin1[(b * 4).round()];
        if (wn < 1) {
          final di = 1.0 / dw;
          final f = 1 - wn;
          lr = lr * wn + lin1[(dsum[s] * di * 4).round()] * kk * f;
          lg = lg * wn + lin1[(dsum[s + 1] * di * 4).round()] * kk * f;
          lb = lb * wn + lin1[(dsum[s + 2] * di * 4).round()] * kk * f;
        }
        final lum = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb;
        if (wn < 1 || lum > knee) {
          if (lum > knee) {
            // kompres highlight HDR ke rentang tampilan, detail lampu tetap ada
            var t = (lum - knee) / (emax - knee);
            if (t > 1) t = 1;
            final nl = knee + (1 - knee) * math.pow(t, 0.55);
            final sc = nl / lum;
            lr *= sc;
            lg *= sc;
            lb *= sc;
          }
          r = _gam4096[_idx(lr * 4095, 4095)].toDouble();
          g = _gam4096[_idx(lg * 4095, 4095)].toDouble();
          b = _gam4096[_idx(lb * 4095, 4095)].toDouble();
          hdrPix++;
        }
      }
      final y = 0.299 * r + 0.587 * g + 0.114 * b;
      yP[i] = y;
      cbP[i] = (b - y) * 0.564;
      crP[i] = (r - y) * 0.713;
    }
    _sum = null;
    _wsum = null;
    _dsum = null;
    _dws = null;
    _refY = null;
    _refY1 = null;

    lap('avg${hdr ? '(hdr:$hdrPix)' : ''}');
    // 2) peta gain tone mapping dari kecerahan lokal (sebelum denoise)
    final sigma = _estimateSigma(yP, w, h);
    final f = math.max(8, math.min(w, h) ~/ 100 * 2); // ~ skala lingkungan
    final base = _downBlur(yP, w, h, f, 3);
    const target = 0.17, alpha = 0.55, gMin = 0.92;
    final gMax = used >= 5 ? 4.5 : (stacked ? 3.6 : 2.6);
    final gs = Float32List(base.w * base.h);
    for (var i = 0; i < gs.length; i++) {
      var v = base.d[i] / 255.0;
      if (v < 0) v = 0;
      final lin = math.pow(v, 2.2).toDouble();
      var g = math.pow(target / math.max(lin, 0.012), alpha).toDouble();
      if (g < gMin) g = gMin;
      if (g > gMax) g = gMax;
      gs[i] = g;
    }
    final gain = _up(_Grid(gs, base.w, base.h), w, h, f);

    lap('gain');
    // 3) denoise luma (bilateral) & chroma (lowpass sadar tepi)
    // Noise JPEG kamera menggumpal (berkorelasi), jadi taksiran lokal sering
    // terlalu kecil -> beri batas bawah menurut jumlah frame.
    final floorR = used >= 8
        ? 10.0
        : (used >= 5
            ? 12.0
            : (used >= 3 ? 15.0 : (used >= 2 ? 18.0 : 30.0)));
    final sigmaR = math.max(sigma * 2.5, floorR).clamp(4.0, 60.0).toDouble();
    _despeckle(yP, w, h, sigmaR * 1.2);
    var yD = _bilateral(yP, w, h, gain, sigmaR);
    if (!stacked) {
      yD = _bilateral(yD, w, h, gain, sigmaR * 0.8);
    }
    // Area datar: noise gumpalan dirata-ratakan lebih luas; tepi & detail
    // kontras tinggi dibiarkan.
    final flatStrength =
        used >= 8 ? 0.55 : (used >= 5 ? 0.65 : (used >= 3 ? 0.75 : 0.9));
    final lp3 = _lowpass(yD, w, h, 3, 1);
    for (var i = 0; i < n; i++) {
      final d = yD[i] - lp3[i];
      var e = 1 - (d < 0 ? -d : d) / (1.6 * sigmaR);
      if (e < 0) e = 0;
      yD[i] += (lp3[i] - yD[i]) * e * flatStrength;
    }
    lastInfo = 'sigma=${sigma.toStringAsFixed(1)} sigmaR=${sigmaR.toStringAsFixed(1)}';
    lap('luma');
    final yLp = _lowpass(yD, w, h, 4, 1);
    final cb4 = _lowpass(cbP, w, h, 4, 2), cr4 = _lowpass(crP, w, h, 4, 2);
    final cb2 = _lowpass(cbP, w, h, 2, 1), cr2 = _lowpass(crP, w, h, 2, 1);
    final cbD = cbP, crD = crP; // dipakai ulang sebagai keluaran
    for (var i = 0; i < n; i++) {
      var e = ((yD[i] - yLp[i]).abs() - 6) / 40; // dekat tepi terang/gelap
      if (e < 0) e = 0;
      if (e > 1) e = 1;
      cbD[i] = cb4[i] * (1 - e) + cb2[i] * e;
      crD[i] = cr4[i] * (1 - e) + cr2[i] * e;
    }

    lap('chroma');
    // 4) tone mapping + saturasi + kurva kontras
    final toLin = Float32List(1021);
    for (var i = 0; i < 1021; i++) {
      toLin[i] = math.pow(i / 4.0 / 255.0, 2.2).toDouble();
    }
    final fromLin = Float32List(4096);
    for (var i = 0; i < 4096; i++) {
      fromLin[i] = (math.pow(i / 4095.0, 1 / 2.2) * 255.0).toDouble();
    }
    final curve = Float32List(256);
    const k = 0.14;
    for (var v = 0; v < 256; v++) {
      final x = v / 255.0;
      final sm = x * x * (3 - 2 * x);
      curve[v] = (x * (1 - k) + sm * k) * 255.0;
    }
    final sat = stacked ? 1.12 : 1.10;
    final out = Uint8List(n * 4);
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      final y = yD[i], cb = cbD[i], cr = crD[i];
      var r = y + 1.402 * cr;
      var b = y + 1.772 * cb;
      var g = y - 0.344136 * cb - 0.714136 * cr;
      r = r < 0 ? 0 : (r > 255 ? 255 : r);
      g = g < 0 ? 0 : (g > 255 ? 255 : g);
      b = b < 0 ? 0 : (b > 255 ? 255 : b);
      final gn = gain[i];
      var lr = toLin[(r * 4).round()] * gn;
      var lg = toLin[(g * 4).round()] * gn;
      var lb = toLin[(b * 4).round()] * gn;
      final lum = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb;
      if (lum > 0.8) {
        final nl = 0.8 + 0.2 * (1 - math.exp(-(lum - 0.8) / 0.2));
        final s = nl / lum;
        lr *= s;
        lg *= s;
        lb *= s;
      }
      var gr = fromLin[_idx(lr * 4095, 4095)];
      var gg = fromLin[_idx(lg * 4095, 4095)];
      var gb = fromLin[_idx(lb * 4095, 4095)];
      final ym = 0.299 * gr + 0.587 * gg + 0.114 * gb;
      gr = ym + (gr - ym) * sat;
      gg = ym + (gg - ym) * sat;
      gb = ym + (gb - ym) * sat;
      out[o] = curve[_idx(gr, 255)].round();
      out[o + 1] = curve[_idx(gg, 255)].round();
      out[o + 2] = curve[_idx(gb, 255)].round();
      out[o + 3] = 255;
    }

    lap('tone');
    // 5) penajaman halus dengan coring
    if (sharpen > 0) _sharpen(out, w, h, sharpen * 1.5, stacked ? 2.0 : 3.0);
    lap('sharp');
    lastInfo = '$lastInfo ${tm.join(' ')}';
    return out;
  }

  static int _idx(double v, int max) {
    final k = v.round();
    return k < 0 ? 0 : (k > max ? max : k);
  }

  static void _sharpen(Uint8List p, int w, int h, double amt, double core) {
    final n = w * h;
    final ly = Uint8List(n);
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      ly[i] = (p[o] * 77 + p[o + 1] * 150 + p[o + 2] * 29) >> 8;
    }
    final t = Uint16List(n);
    for (var y = 0; y < h; y++) {
      final ro = y * w;
      for (var x = 0; x < w; x++) {
        final l = x > 0 ? x - 1 : 0, r = x < w - 1 ? x + 1 : w - 1;
        t[ro + x] = ly[ro + l] + ly[ro + x] + ly[ro + r];
      }
    }
    for (var y = 0; y < h; y++) {
      final u = (y > 0 ? y - 1 : 0) * w, d = (y < h - 1 ? y + 1 : h - 1) * w;
      final ro = y * w;
      for (var x = 0; x < w; x++) {
        final blur = (t[u + x] + t[ro + x] + t[d + x]) / 9.0;
        final diff = ly[ro + x] - blur;
        final mag = diff < 0 ? -diff : diff;
        if (mag <= core) continue;
        final dlt = (diff < 0 ? -1 : 1) * (mag - core) * amt;
        final o = (ro + x) * 4;
        for (var c = 0; c < 3; c++) {
          final v = p[o + c] + dlt;
          p[o + c] = v < 0 ? 0 : (v > 255 ? 255 : v.round());
        }
      }
    }
  }
}
