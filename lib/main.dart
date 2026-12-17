import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'camera_page.dart';
import 'night_engine.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' hide TextDirection;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting('id_ID');
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WM Mark',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.amber, useMaterial3: true),
      home: const SplashPage(),
    );
  }
}

/// Layar pembuka: logo WM Mark ditampilkan sebentar lalu masuk ke aplikasi.
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});
  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ac = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 700))
    ..forward();
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer(const Duration(milliseconds: 2200), _next);
  }

  void _next() {
    if (!mounted) return;
    Navigator.of(context).pushReplacement(PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 450),
      pageBuilder: (_, __, ___) => const HomePage(),
      transitionsBuilder: (_, a, __, child) =>
          FadeTransition(opacity: a, child: child),
    ));
  }

  @override
  void dispose() {
    _t?.cancel();
    _ac.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fade = CurvedAnimation(parent: _ac, curve: Curves.easeOut);
    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFFBFBFC), Color(0xFFECF0F4)],
          ),
        ),
        child: FadeTransition(
          opacity: fade,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(fade),
            child: Image.asset(
              'assets/splash.png',
              fit: BoxFit.contain,
              filterQuality: FilterQuality.high,
            ),
          ),
        ),
      ),
    );
  }
}

/// Semua pengaturan tampilan watermark.
class WmData {
  String title = '';
  String time = '';
  String date = '';
  String address = '';
  String coords = '';
  String badge = '';
  ui.Image? logo;
  double logoScale = 1.0;
  bool showTitle = true;
  bool showTime = true;
  bool showDate = true;
  bool showAddress = true;
  bool showCoords = false;
  bool showLogo = true;
  bool showBadge = false;

  /// Salinan lengkap (logo ikut diklon) - dipakai kamera supaya jam & teks
  /// dibekukan tepat saat jepret.
  WmData clone() => WmData()
    ..title = title
    ..time = time
    ..date = date
    ..address = address
    ..coords = coords
    ..badge = badge
    ..logo = logo?.clone()
    ..logoScale = logoScale
    ..showTitle = showTitle
    ..showTime = showTime
    ..showDate = showDate
    ..showAddress = showAddress
    ..showCoords = showCoords
    ..showLogo = showLogo
    ..showBadge = showBadge;
}

/// Pengaturan jam (dipisah agar bisa dipakai bersama layar kamera).
class TimeCfg {
  bool auto = true;
  DateTime manual = DateTime.now();
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

const _defaultTitle = 'Perjalanan Dinas';
const _maxSide = 2560; // sisi terpanjang hasil (aman untuk memori HP)

const _camMaxSide = 3264; // sisi terpanjang hasil kamera (lebih tajam dari galeri)
const _nightMaxSide = 2560; // mode malam: ditumpuk banyak frame, jaga memori

Future<ui.Image> _pixelsToImage(Uint8List px, int w, int h) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(px, w, h, ui.PixelFormat.rgba8888, c.complete);
  return c.future;
}

Uint8List _encodeJpgQ(Map<String, Object> m) {
  final raw = (m['bytes'] as TransferableTypedData).materialize().asUint8List();
  final im = img.Image.fromBytes(
    width: m['w'] as int,
    height: m['h'] as int,
    bytes: raw.buffer,
    bytesOffset: raw.offsetInBytes,
    numChannels: 4,
  );
  return Uint8List.fromList(img.encodeJpg(im, quality: m['q'] as int));
}

Future<Uint8List> _encodeInIsolateQ(Uint8List raw, int w, int h, int q) {
  final args = <String, Object>{
    'w': w,
    'h': h,
    'q': q,
    'bytes': TransferableTypedData.fromList([raw]),
  };
  return Isolate.run(() => _encodeJpgQ(args));
}

Uint8List _enhanceJob(Map<String, Object> m) {
  final p = (m['data'] as TransferableTypedData).materialize().asUint8List();
  _enhanceRgba(p, m['w'] as int, m['h'] as int,
      night: m['night'] as bool, enhance: m['enhance'] as bool);
  return p;
}

Future<Uint8List> _enhanceInIsolate(
    Uint8List src, int w, int h, bool night, bool enhance) {
  final args = <String, Object>{
    'data': TransferableTypedData.fromList([src]),
    'w': w,
    'h': h,
    'night': night,
    'enhance': enhance,
  };
  return Isolate.run(() => _enhanceJob(args));
}

/// Perbaikan foto (di isolate, langsung pada piksel RGBA):
/// 1) auto-levels + gamma adaptif (mengangkat bayangan; kuat di mode malam),
/// 2) kurva kontras lembut + saturasi,
/// 3) normal: penajaman halus / malam: peredam noise halus.
void _enhanceRgba(Uint8List p, int w, int h,
    {required bool night, required bool enhance}) {
  final n = w * h;
  if (n <= 0) return;
  // --- histogram kecerahan (disampel) ---
  final hist = List<int>.filled(256, 0);
  var count = 0;
  for (var i = 0; i < n; i += 7) {
    final o = i * 4;
    final l = (p[o] * 54 + p[o + 1] * 183 + p[o + 2] * 19) >> 8;
    hist[l]++;
    count++;
  }
  if (count == 0) return;
  int pct(double f) {
    final target = (count * f).round();
    var acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += hist[v];
      if (acc >= target) return v;
    }
    return 255;
  }

  var lo = pct(0.005);
  var hi = pct(0.995);
  if (hi - lo < 64) {
    lo = 0;
    hi = 255;
  }
  lo = math.min(lo, 40);
  hi = math.max(hi, 200);
  double stretch(int v) => ((v - lo) / (hi - lo)).clamp(0.0, 1.0).toDouble();
  var mean = 0.0;
  for (var v = 0; v < 256; v++) {
    mean += hist[v] * stretch(v);
  }
  mean /= count;
  final target = night ? 0.45 : 0.40;
  final gMin = night ? 0.45 : 0.80;
  var gamma = 1.0;
  if (mean > 0.01 && mean < 0.99) {
    gamma = (math.log(target) / math.log(mean)).clamp(gMin, 1.0).toDouble();
  }
  final k = night ? 0.15 : 0.25; // kekuatan kurva-S
  final lut = Uint8List(256);
  for (var v = 0; v < 256; v++) {
    var x = stretch(v);
    x = math.pow(x, gamma).toDouble();
    final sm = x * x * (3 - 2 * x);
    x = x * (1 - k) + sm * k;
    lut[v] = (x * 255).round().clamp(0, 255).toInt();
  }
  final satQ = ((night ? 1.22 : 1.12) * 256).round();
  for (var o = 0; o < p.length; o += 4) {
    var r = lut[p[o]];
    var g = lut[p[o + 1]];
    var b = lut[p[o + 2]];
    final l = (r * 54 + g * 183 + b * 19) >> 8;
    r = l + (((r - l) * satQ) >> 8);
    g = l + (((g - l) * satQ) >> 8);
    b = l + (((b - l) * satQ) >> 8);
    p[o] = r < 0 ? 0 : (r > 255 ? 255 : r);
    p[o + 1] = g < 0 ? 0 : (g > 255 ? 255 : g);
    p[o + 2] = b < 0 ? 0 : (b > 255 ? 255 : b);
  }
  // --- tajam (positif) / redam noise (negatif), kernel 3x3 ---
  final amt = night ? -0.30 : (enhance ? 0.60 : 0.0);
  if (amt == 0.0 || w < 3 || h < 3) return;
  final amtQ = (amt * 256).round();
  final stride = w * 4;
  final prev = Uint8List(stride);
  final cur = Uint8List(stride);
  for (var y = 0; y < h; y++) {
    final base = y * stride;
    cur.setRange(0, stride, p, base);
    final up = y > 0 ? prev : cur;
    final hasDn = y < h - 1;
    final dn = hasDn ? p : cur;
    final dOff = hasDn ? base + stride : 0;
    for (var x = 1; x < w - 1; x++) {
      final i = x * 4;
      for (var c = 0; c < 3; c++) {
        final q = i + c;
        final sum = up[q - 4] +
            up[q] +
            up[q + 4] +
            cur[q - 4] +
            cur[q] +
            cur[q + 4] +
            dn[dOff + q - 4] +
            dn[dOff + q] +
            dn[dOff + q + 4];
        final blur = sum ~/ 9;
        final v = cur[q] + (((cur[q] - blur) * amtQ) >> 8);
        p[base + q] = v < 0 ? 0 : (v > 255 ? 255 : v);
      }
    }
    prev.setRange(0, stride, cur);
  }
}

/// Mode malam: tumpuk semua frame burst (disejajarkan & digabung tanpa ghost),
/// lalu denoise + angkat bayangan. Frame dikirim satu per satu ke isolate
/// supaya memori HP tetap aman. Frame yang gagal dibaca dilewati.
Future<ui.Image> _nightPhoto(
    Stream<BurstFrame> frames, int maxSide, bool enhance) async {
  final ms = maxSide >= _camMaxSide ? _nightMaxSide : 1920;
  final worker = await NightWorker.start();
  try {
    var got = 0;
    Object? firstErr;
    // Frame diproses begitu tiba (kamera masih menjepret frame berikutnya).
    await for (final bf in frames) {
      ui.Image? im;
      try {
        im = await loadUiImage(bf.file, ms);
        final bd = await im.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (bd == null) continue;
        final px = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
        final ok = await worker.addFrame(px, im.width, im.height,
            dark: bf.dark);
        if (ok && !bf.dark) got++;
      } catch (e) {
        firstErr ??= e;
      } finally {
        im?.dispose();
      }
    }
    if (got == 0) throw (firstErr ?? 'tidak ada frame yang bisa diproses');
    final r = await worker.finish(sharpen: enhance ? 0.6 : 0.0);
    return await _pixelsToImage(r.rgba, r.width, r.height);
  } finally {
    worker.close();
  }
}

/// Muat gambar ke ui.Image, otomatis dikecilkan bila sisi terpanjang > maxSide.
Future<ui.Image> loadUiImage(File f, int maxSide) async {
  final bytes = await f.readAsBytes();
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  try {
    final desc = await ui.ImageDescriptor.encoded(buffer);
    try {
      int? tw;
      int? th;
      if (desc.width >= desc.height) {
        if (desc.width > maxSide) tw = maxSide;
      } else {
        if (desc.height > maxSide) th = maxSide;
      }
      final codec = await desc.instantiateCodec(targetWidth: tw, targetHeight: th);
      try {
        final frame = await codec.getNextFrame();
        return frame.image;
      } finally {
        codec.dispose();
      }
    } finally {
      desc.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Uint8List _encodeJpg(Map<String, Object> m) {
  final raw = m['bytes'] as Uint8List;
  final im = img.Image.fromBytes(
    width: m['w'] as int,
    height: m['h'] as int,
    bytes: raw.buffer,
    bytesOffset: raw.offsetInBytes,
    numChannels: 4,
  );
  return Uint8List.fromList(img.encodeJpg(im, quality: 92));
}

/// Encode JPEG di isolate terpisah supaya UI tidak macet.
Future<Uint8List> _encodeInIsolate(Uint8List raw, int w, int h) {
  final args = <String, Object>{'w': w, 'h': h, 'bytes': raw};
  return Isolate.run(() => _encodeJpg(args));
}

class _HomePageState extends State<HomePage> {
  final _picker = ImagePicker();
  final _titleCtrl = TextEditingController(text: _defaultTitle);
  final _addressCtrl = TextEditingController();
  final _badgeCtrl = TextEditingController(text: 'Dokumentasi Kegiatan');
  final _wm = WmData();
  SharedPreferences? _prefs;
  String _savedTitle = _defaultTitle;
  List<File> _photos = [];
  int _index = 0;
  int _progress = 0;
  List<String> _results = [];
  ui.Image? _preview;
  int _previewToken = 0;
  File? get _photo => _photos.isEmpty ? null : _photos[_index];
  double? _lat;
  double? _lng;
  final _timeCfg = TimeCfg();
  bool get _autoTime => _timeCfg.auto;
  set _autoTime(bool v) => _timeCfg.auto = v;
  DateTime get _manualTime => _timeCfg.manual;
  set _manualTime(DateTime v) => _timeCfg.manual = v;
  DateTime _now = DateTime.now();
  // Berdenyut setiap setState -> pratinjau kamera & panel edit ikut diperbarui.
  final ValueNotifier<int> _bump = ValueNotifier<int>(0);
  Future<void> _shotQueue = Future.value();
  int _shotSeq = 0;
  Timer? _ticker;
  bool _loadingLoc = false;
  bool _saving = false;
  DateTime get _shownTime => _autoTime ? _now : _manualTime;

  @override
  void initState() {
    super.initState();
    _loadSettings();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_autoTime && !_saving && mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _titleCtrl.dispose();
    _addressCtrl.dispose();
    _badgeCtrl.dispose();
    _preview?.dispose();
    _wm.logo?.dispose();
    _bump.dispose();
    super.dispose();
  }

  // ---------- Penyimpanan pengaturan ----------
  Future<void> _loadSettings() async {
    try {
      final p = await SharedPreferences.getInstance();
      _prefs = p;
      final title = p.getString('title') ?? _defaultTitle;
      ui.Image? logo;
      final logoPath = p.getString('logoPath');
      if (logoPath != null && File(logoPath).existsSync()) {
        try {
          logo = await loadUiImage(File(logoPath), 800);
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _savedTitle = title;
        _titleCtrl.text = title;
        _badgeCtrl.text = p.getString('badge') ?? _badgeCtrl.text;
        _wm
          ..showTitle = p.getBool('showTitle') ?? _wm.showTitle
          ..showTime = p.getBool('showTime') ?? _wm.showTime
          ..showDate = p.getBool('showDate') ?? _wm.showDate
          ..showAddress = p.getBool('showAddress') ?? _wm.showAddress
          ..showCoords = p.getBool('showCoords') ?? _wm.showCoords
          ..showLogo = p.getBool('showLogo') ?? _wm.showLogo
          ..showBadge = p.getBool('showBadge') ?? _wm.showBadge
          ..logoScale = p.getDouble('logoScale') ?? _wm.logoScale
          ..logo = logo;
      });
    } catch (_) {
      // gagal baca pengaturan: pakai default
    }
  }

  /// Simpan pengaturan tampilan (selain judul, judul punya tombol sendiri).
  Future<void> _persist() async {
    final p = _prefs;
    if (p == null) return;
    await p.setString('badge', _badgeCtrl.text);
    await p.setBool('showTitle', _wm.showTitle);
    await p.setBool('showTime', _wm.showTime);
    await p.setBool('showDate', _wm.showDate);
    await p.setBool('showAddress', _wm.showAddress);
    await p.setBool('showCoords', _wm.showCoords);
    await p.setBool('showLogo', _wm.showLogo);
    await p.setBool('showBadge', _wm.showBadge);
    await p.setDouble('logoScale', _wm.logoScale);
  }

  Future<void> _saveTitle() async {
    final t = _titleCtrl.text.trim();
    if (t.isEmpty) {
      _toast('Judul tidak boleh kosong');
      return;
    }
    final p = _prefs ?? await SharedPreferences.getInstance();
    _prefs = p;
    await p.setString('title', t);
    await _persist();
    if (!mounted) return;
    setState(() {
      _savedTitle = t;
      _titleCtrl.text = t;
    });
    FocusScope.of(context).unfocus();
    _toast('Judul "$t" tersimpan. Akan dipakai saat aplikasi dibuka lagi.');
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }


  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _bump.value++;
  }

  // ---------- Kamera ----------
  Future<void> _openCamera({bool front = false}) async {
    if (_saving) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => CameraPage(
        startFront: front,
        wm: _wm,
        changes: _bump,
        syncData: _syncData,
        snapshot: _snapshotWm,
        editorBuilder: _settingsWidgets,
        process: _processShot,
        onReady: () {
          if (_addressCtrl.text.trim().isEmpty) _fetchLocation();
        },
      ),
    ));
  }

  /// Kamera bawaan HP (HDR / mode malam bawaan pabrikan), lalu diberi watermark.
  Future<void> _takeWithPhoneCamera() async {
    try {
      final x = await _picker.pickImage(source: ImageSource.camera);
      if (x == null) return;
      setState(() {
        _photos = [File(x.path)];
        _index = 0;
      });
      _loadPreview();
      if (_addressCtrl.text.trim().isEmpty) _fetchLocation();
    } catch (e) {
      _toast('Gagal membuka kamera bawaan: $e');
    }
  }

  WmData _snapshotWm() {
    _now = DateTime.now();
    _syncData();
    return _wm.clone();
  }

  /// Antrian: foto diproses satu per satu supaya memori HP aman,
  /// sementara pengguna boleh terus memotret.
  Future<String> _processShot(Stream<BurstFrame> frames, WmData? wm,
      {required bool night,
      required bool enhance,
      required bool mirror,
      required int turns}) {
    final c = Completer<String>();
    _shotQueue = _shotQueue.then((_) async {
      try {
        c.complete(
            await _processShotNow(frames, wm, night, enhance, mirror, turns));
      } catch (e, st) {
        c.completeError(e, st);
      }
    });
    return c.future;
  }

  Future<String> _processShotNow(Stream<BurstFrame> frames, WmData? wm,
      bool night, bool enhance, bool mirror, int turns) async {
    // Semua frame yang tiba dicatat (untuk ulang bila memori kurang & untuk
    // dihapus di akhir), sambil diteruskan ke pengolah yang sudah berjalan.
    final seen = <BurstFrame>[];
    final fwd = StreamController<BurstFrame>();
    final done = Completer<void>();
    frames.listen(
      (f) {
        seen.add(f);
        fwd.add(f);
      },
      onError: (Object e, StackTrace st) => fwd.addError(e, st),
      onDone: () {
        fwd.close();
        if (!done.isCompleted) done.complete();
      },
    );
    try {
      Uint8List bytes;
      try {
        bytes = await _composeShot(
            fwd.stream, wm, night, enhance, mirror, turns, _camMaxSide);
      } catch (_) {
        // memori kurang -> ulangi dengan ukuran lebih kecil
        await done.future;
        bytes = await _composeShot(Stream<BurstFrame>.fromIterable(List.of(seen)),
            wm, night, enhance, mirror, turns, _maxSide);
      }
      final dir = await getTemporaryDirectory();
      final f = File(
          '${dir.path}/cam_${DateTime.now().millisecondsSinceEpoch}_${_shotSeq++}.jpg');
      await f.writeAsBytes(bytes, flush: true);
      if (!await Gal.hasAccess()) await Gal.requestAccess();
      await Gal.putImage(f.path, album: 'WM Mark');
      if (mounted) setState(() => _results = [..._results, f.path]);
      return f.path;
    } finally {
      wm?.logo?.dispose();
      await done.future; // pastikan semua frame sudah tiba sebelum dihapus
      for (final r in seen) {
        try {
          await r.file.delete();
        } catch (_) {}
      }
    }
  }

  /// Foto mentah -> (perbaikan kualitas) -> watermark -> JPEG kualitas 95.
  Future<Uint8List> _composeShot(Stream<BurstFrame> frames, WmData? wm,
      bool night, bool enhance, bool mirror, int turns, int maxSide) async {
    // Mode malam: semua frame ditumpuk + denoise + tone mapping (night_engine).
    var photo = night
        ? await _nightPhoto(frames, maxSide, enhance)
        : await loadUiImage((await frames.first).file, maxSide);
    try {
      final w = photo.width;
      final h = photo.height;
      if (!night && enhance) {
        final bd = await photo.toByteData(format: ui.ImageByteFormat.rawRgba);
        if (bd == null) throw 'gagal membaca foto';
        final src = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
        final fixed = await _enhanceInIsolate(src, w, h, false, enhance);
        final better = await _pixelsToImage(fixed, w, h);
        photo.dispose();
        photo = better;
      }
      // Watermark digambar SETELAH perbaikan, jadi warnanya tidak berubah.
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      // Foto kamera selalu berpiksel potret tegak. Di sini diputar sesuai arah
      // HP saat jepret (turns = putaran searah jarum jam, kelipatan 90 derajat),
      // lalu watermark digambar pada hasil yang sudah tegak.
      final t = turns % 4;
      final ow = t.isOdd ? h : w;
      final oh = t.isOdd ? w : h;
      final size = Size(ow.toDouble(), oh.toDouble());
      if (t == 0 && !mirror) {
        WatermarkPainter(photo: photo, d: wm ?? WmData()).paint(canvas, size);
      } else {
        canvas.save();
        if (t == 1) {
          canvas.translate(h.toDouble(), 0);
          canvas.rotate(math.pi / 2);
        } else if (t == 2) {
          canvas.translate(w.toDouble(), h.toDouble());
          canvas.rotate(math.pi);
        } else if (t == 3) {
          canvas.translate(0, w.toDouble());
          canvas.rotate(-math.pi / 2);
        }
        if (mirror) {
          // cerminkan FOTO saja; teks watermark tetap normal (tidak terbalik)
          canvas.translate(w.toDouble(), 0);
          canvas.scale(-1, 1);
        }
        canvas.drawImage(photo, Offset.zero, Paint());
        canvas.restore();
        WatermarkPainter(photo: null, d: wm ?? WmData()).paint(canvas, size);
      }
      final pic = rec.endRecording();
      final out = await pic.toImage(ow, oh);
      pic.dispose();
      final bd2 = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
      out.dispose();
      if (bd2 == null) throw 'gagal membuat gambar';
      final px = bd2.buffer.asUint8List(bd2.offsetInBytes, bd2.lengthInBytes);
      return await _encodeInIsolateQ(px, ow, oh, 95);
    } finally {
      photo.dispose();
    }
  }

  // ---------- Foto & logo ----------
  Future<void> _pickPhoto() async {
    try {
      final xs = await _picker.pickMultiImage();
      if (xs.isEmpty) return;
      setState(() {
        _photos = xs.map((x) => File(x.path)).toList();
        _index = 0;
      });
      _loadPreview();
      if (_addressCtrl.text.trim().isEmpty) _fetchLocation();
    } catch (e) {
      _toast('Gagal memilih foto: $e');
    }
  }

  Future<void> _loadPreview() async {
    final f = _photo;
    final token = ++_previewToken;
    if (f == null) return;
    try {
      final im = await loadUiImage(f, 1280);
      if (!mounted || token != _previewToken) {
        im.dispose();
        return;
      }
      final old = _preview;
      setState(() => _preview = im);
      // beri waktu 1 frame sebelum membuang gambar lama
      Future.delayed(const Duration(milliseconds: 300), () => old?.dispose());
    } catch (e) {
      _toast('Foto tidak bisa ditampilkan: $e');
    }
  }

  void _selectIndex(int i) {
    setState(() => _index = i);
    _loadPreview();
  }

  Future<void> _pickLogo() async {
    try {
      final x = await _picker.pickImage(source: ImageSource.gallery);
      if (x == null) return;
      // salin ke penyimpanan aplikasi supaya tetap ada setelah aplikasi ditutup
      final dir = await getApplicationSupportDirectory();
      final ext = x.path.contains('.') ? x.path.split('.').last : 'png';
      final saved = await File(x.path).copy(
          '${dir.path}/logo_${DateTime.now().millisecondsSinceEpoch}.$ext');
      final im = await loadUiImage(saved, 800);
      final oldPath = _prefs?.getString('logoPath');
      final oldImg = _wm.logo;
      setState(() {
        _wm.logo = im;
        _wm.showLogo = true;
      });
      Future.delayed(const Duration(milliseconds: 300), () => oldImg?.dispose());
      final p = _prefs ?? await SharedPreferences.getInstance();
      _prefs = p;
      await p.setString('logoPath', saved.path);
      await _persist();
      if (oldPath != null && oldPath != saved.path) {
        try {
          await File(oldPath).delete();
        } catch (_) {}
      }
    } catch (e) {
      _toast('Gagal memuat logo: $e');
    }
  }

  Future<void> _removeLogo() async {
    final old = _wm.logo;
    setState(() => _wm.logo = null);
    Future.delayed(const Duration(milliseconds: 300), () => old?.dispose());
    await _prefs?.remove('logoPath');
  }

  /// Alamat dari koordinat lewat OpenStreetMap Nominatim (butuh internet).
  Future<String?> _reverseGeocode(double lat, double lng) async {
    final client = HttpClient()..userAgent = 'WatermarkFotoApp/1.0';
    try {
      final uri = Uri.parse(
          'https://nominatim.openstreetmap.org/reverse?format=jsonv2'
          '&addressdetails=1&accept-language=id&lat=$lat&lon=$lng');
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 10));
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final body = await res.transform(utf8.decoder).join();
      final json = jsonDecode(body) as Map<String, dynamic>;
      final a = (json['address'] as Map?)?.cast<String, dynamic>() ?? {};
      String? pick(List<String> keys) {
        for (final k in keys) {
          final v = a[k];
          if (v is String && v.trim().isNotEmpty) return v;
        }
        return null;
      }
      final parts = <String?>[
        pick(['village', 'suburb', 'neighbourhood', 'hamlet']),
        pick(['municipality', 'city_district', 'town']),
        pick(['county', 'city', 'regency']),
        pick(['state']),
        pick(['postcode']),
      ].whereType<String>().toList();
      if (parts.isNotEmpty) return parts.join(', ');
      final dn = json['display_name'];
      return dn is String ? dn : null;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<void> _fetchLocation() async {
    setState(() => _loadingLoc = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw 'GPS HP belum aktif';
      }
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        throw 'Izin lokasi ditolak';
      }
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 20),
        ),
      );
      _lat = pos.latitude;
      _lng = pos.longitude;
      var text =
          '${pos.latitude.toStringAsFixed(6)}, ${pos.longitude.toStringAsFixed(6)}';
      final addr = await _reverseGeocode(pos.latitude, pos.longitude);
      if (addr != null) text = addr; // tanpa internet: tetap koordinat
      _addressCtrl.text = text;
    } catch (e) {
      _toast('Gagal ambil lokasi: $e');
    } finally {
      if (mounted) setState(() => _loadingLoc = false);
    }
  }

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _manualTime,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d == null) return;
    setState(() => _manualTime = DateTime(
        d.year, d.month, d.day, _manualTime.hour, _manualTime.minute));
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_manualTime),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (t == null) return;
    setState(() => _manualTime = DateTime(_manualTime.year, _manualTime.month,
        _manualTime.day, t.hour, t.minute));
  }

  /// Gambar 1 foto + watermark -> JPEG (tanpa widget di layar, jadi stabil).
  Future<Uint8List> _renderOne(File f) async {
    final photo = await loadUiImage(f, _maxSide);
    try {
      final w = photo.width;
      final h = photo.height;
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      WatermarkPainter(photo: photo, d: _wm)
          .paint(canvas, Size(w.toDouble(), h.toDouble()));
      final pic = rec.endRecording();
      final out = await pic.toImage(w, h);
      pic.dispose();
      final bd = await out.toByteData(format: ui.ImageByteFormat.rawRgba);
      out.dispose();
      if (bd == null) throw 'gagal membuat gambar';
      final raw = bd.buffer.asUint8List(bd.offsetInBytes, bd.lengthInBytes);
      return await _encodeInIsolate(raw, w, h);
    } finally {
      photo.dispose();
    }
  }

  /// Render semua foto satu per satu (dan simpan ke galeri bila diminta).
  /// Foto yang gagal dilewati, yang lain tetap diproses.
  Future<({List<String> paths, int failed})> _renderAll(
      {required bool toGallery}) async {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final dir = await getTemporaryDirectory();
    final paths = <String>[];
    var failed = 0;
    setState(() {
      _now = DateTime.now(); // jam sama untuk semua foto
      _saving = true;
      _progress = 0;
    });
    try {
      if (toGallery && !await Gal.hasAccess()) await Gal.requestAccess();
      for (var i = 0; i < _photos.length; i++) {
        if (mounted) setState(() => _progress = i + 1);
        try {
          final bytes = await _renderOne(_photos[i]);
          final f = File('${dir.path}/wm_${stamp}_${i + 1}.jpg');
          await f.writeAsBytes(bytes, flush: true);
          if (toGallery) {
            await Gal.putImage(f.path, album: 'WM Mark');
          }
          paths.add(f.path);
        } catch (_) {
          failed++;
        }
        // beri napas ke UI & garbage collector antar foto
        await Future.delayed(const Duration(milliseconds: 50));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    return (paths: paths, failed: failed);
  }

  String _summary(int ok, int failed) => failed == 0
      ? '$ok foto tersimpan di galeri (album WM Mark)'
      : '$ok foto tersimpan, $failed gagal. Coba simpan ulang yang gagal.';

  Future<void> _save() async {
    if (_photos.isEmpty) return;
    try {
      final r = await _renderAll(toGallery: true);
      if (mounted) setState(() => _results = r.paths);
      _toast(_summary(r.paths.length, r.failed));
    } catch (e) {
      _toast('Gagal menyimpan: $e');
    }
  }

  Future<void> _share() async {
    if (_photos.isEmpty) return;
    try {
      final r = await _renderAll(toGallery: false);
      if (r.paths.isEmpty) {
        _toast('Gagal membuat foto untuk dibagikan');
        return;
      }
      if (r.failed > 0) _toast('${r.failed} foto gagal diproses');
      await SharePlus.instance.share(
        ShareParams(
          files: r.paths.map((e) => XFile(e, mimeType: 'image/jpeg')).toList(),
        ),
      );
    } catch (e) {
      _toast('Gagal membagikan: $e');
    }
  }

  void _showResults() {
    if (_results.isEmpty) {
      _toast('Belum ada hasil. Tekan Simpan dulu.');
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          ResultsPage(paths: _results, onOpenGallery: _openGallery),
    ));
  }

  Future<void> _openGallery() async {
    // Cara 1: buka daftar gambar lewat intent VIEW (paling kompatibel).
    if (Platform.isAndroid) {
      try {
        final intent = AndroidIntent(
          action: 'action_view',
          data: 'content://media/external/images/media',
          type: 'image/*',
          flags: <int>[Flag.FLAG_ACTIVITY_NEW_TASK],
        );
        await intent.launch();
        return;
      } catch (_) {
        // lanjut ke cara 2
      }
    }
    // Cara 2: bawaan paket gal.
    try {
      await Gal.open();
    } catch (e) {
      _toast('Tidak bisa membuka galeri: $e');
    }
  }

  void _syncData() {
    final t = _shownTime;
    _wm
      ..title = _titleCtrl.text
      ..time = DateFormat('HH:mm').format(t)
      ..date = DateFormat('EEEE, dd MMMM yyyy', 'id_ID').format(t)
      ..address = _addressCtrl.text
      ..badge = _badgeCtrl.text
      ..coords = (_lat != null && _lng != null)
          ? 'Lat ${_lat!.toStringAsFixed(6)}  Long ${_lng!.toStringAsFixed(6)}'
          : '';
  }

  Widget _chip(String label, bool value, void Function(bool) onChanged) {
    return FilterChip(
      label: Text(label),
      selected: value,
      onSelected: (v) {
        setState(() => onChanged(v));
        _persist();
      },
    );
  }

  /// Panel pengaturan watermark. Dipakai di layar utama DAN di dalam kamera.
  List<Widget> _settingsWidgets() => [
          Text('Tampilkan / sembunyikan', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              _chip('Judul', _wm.showTitle, (v) => _wm.showTitle = v),
              _chip('Jam', _wm.showTime, (v) => _wm.showTime = v),
              _chip('Tanggal', _wm.showDate, (v) => _wm.showDate = v),
              _chip('Alamat', _wm.showAddress, (v) => _wm.showAddress = v),
              _chip('Koordinat', _wm.showCoords, (v) => _wm.showCoords = v),
              _chip('Logo', _wm.showLogo, (v) => _wm.showLogo = v),
              _chip('Teks pojok', _wm.showBadge, (v) => _wm.showBadge = v),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _titleCtrl,
            decoration: InputDecoration(
              labelText: 'Judul (mis. Perjalanan Dinas)',
              border: const OutlineInputBorder(),
              helperText: _titleCtrl.text.trim() == _savedTitle
                  ? 'Judul tersimpan: $_savedTitle'
                  : 'Belum disimpan - tekan "Simpan judul"',
            ),
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _saveTitle(),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.tonalIcon(
              onPressed: _titleCtrl.text.trim() == _savedTitle ? null : _saveTitle,
              icon: const Icon(Icons.bookmark_added_outlined),
              label: const Text('Simpan judul'),
            ),
          ),
          if (_wm.showBadge) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _badgeCtrl,
              decoration: const InputDecoration(
                  labelText: 'Teks pojok kiri atas',
                  border: OutlineInputBorder()),
              onChanged: (_) {
                setState(() {});
                _persist();
              },
            ),
          ],
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Pakai jam & tanggal HP saat ini'),
            subtitle: const Text('Matikan untuk mengisi sendiri'),
            value: _autoTime,
            onChanged: (v) => setState(() {
              _autoTime = v;
              if (!v) _manualTime = DateTime.now();
            }),
          ),
          if (!_autoTime)
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickDate,
                    icon: const Icon(Icons.calendar_today),
                    label: Text(DateFormat('dd MMM yyyy', 'id_ID')
                        .format(_manualTime)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _pickTime,
                    icon: const Icon(Icons.access_time),
                    label: Text(DateFormat('HH:mm').format(_manualTime)),
                  ),
                ),
              ],
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _addressCtrl,
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              labelText: 'Lokasi / alamat (bisa diedit)',
              border: const OutlineInputBorder(),
              suffixIcon: _loadingLoc
                  ? const Padding(
                      padding: EdgeInsets.all(12),
                      child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  : IconButton(
                      tooltip: 'Ambil lokasi HP sekarang',
                      icon: const Icon(Icons.my_location),
                      onPressed: _fetchLocation,
                    ),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 16),
          Text('Logo', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _pickLogo,
                  icon: const Icon(Icons.add_photo_alternate),
                  label: Text(_wm.logo == null ? 'Pilih logo' : 'Ganti logo'),
                ),
              ),
              if (_wm.logo != null) ...[
                const SizedBox(width: 8),
                IconButton.outlined(
                  tooltip: 'Hapus logo',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _removeLogo,
                ),
              ],
            ],
          ),
          if (_wm.logo != null) ...[
            const SizedBox(height: 6),
            Text('Logo tersimpan otomatis, tetap ada saat aplikasi dibuka lagi.',
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            Row(
              children: [
                const Text('Ukuran'),
                Expanded(
                  child: Slider(
                    min: 0.6,
                    max: 2.0,
                    value: _wm.logoScale,
                    onChanged: (v) => setState(() => _wm.logoScale = v),
                    onChangeEnd: (_) => _persist(),
                  ),
                ),
              ],
            ),
          ],
      ];

  @override
  Widget build(BuildContext context) {
    _syncData();
    return Scaffold(
      appBar: AppBar(title: const Text('WM Mark  v2.1')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FilledButton.icon(
            onPressed: _saving ? null : () => _openCamera(),
            icon: const Icon(Icons.photo_camera),
            label: const Text('Buka kamera (watermark langsung)'),
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: _saving ? null : () => _openCamera(front: true),
            icon: const Icon(Icons.face),
            label: const Text('Kamera depan (absen / selfie)'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _saving ? null : _takeWithPhoneCamera,
            icon: const Icon(Icons.camera_alt_outlined),
            label: const Text('Kamera bawaan HP (HDR/malam bawaan)'),
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: _saving ? null : _pickPhoto,
            icon: const Icon(Icons.photo_library),
            label: Text(_photos.isEmpty
                ? 'Pilih foto (bisa banyak sekaligus)'
                : 'Ganti foto (${_photos.length} dipilih)'),
          ),
          if (_photos.length > 1) ...[
            const SizedBox(height: 8),
            Text(
              'Foto ${_index + 1} dari ${_photos.length} - pengaturan berlaku untuk semua foto',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 64,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _photos.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) => GestureDetector(
                  onTap: _saving ? null : () => _selectIndex(i),
                  child: Container(
                    decoration: BoxDecoration(
                      border: Border.all(
                        color: i == _index
                            ? Theme.of(context).colorScheme.primary
                            : Colors.transparent,
                        width: 3,
                      ),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: Image.file(_photos[i],
                          width: 64, height: 58, fit: BoxFit.cover,
                          cacheWidth: 160),
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (_photo != null)
            _preview == null
                ? const SizedBox(
                    height: 200,
                    child: Center(child: CircularProgressIndicator()))
                : AspectRatio(
                    aspectRatio: _preview!.width / _preview!.height,
                    child: CustomPaint(
                      painter: WatermarkPainter(photo: _preview, d: _wm),
                    ),
                  ),
          const SizedBox(height: 16),
          ..._settingsWidgets(),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: (_photo == null || _saving) ? null : _save,
            icon: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.save_alt),
            label: Text(_saving
                ? 'Menyimpan $_progress/${_photos.length}...'
                : (_photos.length > 1
                    ? 'Simpan semua (${_photos.length}) ke galeri'
                    : 'Simpan ke galeri')),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _saving ? null : _showResults,
                  icon: const Icon(Icons.photo_library_outlined),
                  label: const Text('Lihat hasil'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: (_photos.isEmpty || _saving) ? null : _share,
                  icon: const Icon(Icons.share),
                  label: const Text('Bagikan'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Melukis foto + watermark ala Timemark.
/// Dipakai untuk pratinjau DAN hasil akhir, jadi tampilannya selalu sama.
class WatermarkPainter extends CustomPainter {
  WatermarkPainter({required this.photo, required this.d});
  final ui.Image? photo;
  final WmData d;
  @override
  void paint(Canvas canvas, Size size) {
    final p = photo;
    if (p != null) {
      canvas.drawImageRect(
        p,
        Rect.fromLTWH(0, 0, p.width.toDouble(), p.height.toDouble()),
        Offset.zero & size,
        Paint()..filterQuality = FilterQuality.medium,
      );
    }
    drawWatermark(canvas, size, d);
  }
  @override
  bool shouldRepaint(covariant WatermarkPainter oldDelegate) => true;
}

const _amber = Color(0xFFFFC107);
const _navy = Color(0xFF0D2B5E);

TextPainter _tp(String text, TextStyle style, double maxWidth, {int? maxLines}) {
  final p = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: ui.TextDirection.ltr,
    maxLines: maxLines,
    ellipsis: maxLines != null ? '...' : null,
  );
  p.layout(maxWidth: math.max(1, maxWidth));
  return p;
}

/// Ukuran watermark mengikuti SISI TERPENDEK foto (bukan lebar), dan lebar
/// kotak dibatasi tetap, sehingga potret & lanskap tampil sama besar.
void drawWatermark(Canvas canvas, Size size, WmData d) {
  final u = math.min(size.width, size.height) / 400; // 1 "unit desain"
  final marginX = 14 * u;
  final marginBottom = math.max(18 * u, size.height * 0.05);
  final maxW = math.min(size.width - 2 * marginX, 372 * u);
  TextStyle st(double fs,
          {bool bold = false, Color color = Colors.white, bool shadow = true}) =>
      TextStyle(
        color: color,
        fontSize: fs * u,
        fontWeight: bold ? FontWeight.bold : FontWeight.normal,
        height: 1.25,
        shadows: shadow
            ? [Shadow(blurRadius: 3 * u, color: Colors.black87, offset: Offset(0, u))]
            : null,
      );
  final logo = d.showLogo ? d.logo : null;
  final title = d.title.trim();
  final showTitle = d.showTitle && title.isNotEmpty;
  final showTime = d.showTime && d.time.isNotEmpty;
  final showBox = showTitle || showTime;
  final showDate = d.showDate && d.date.isNotEmpty;
  final showAddr = d.showAddress && d.address.trim().isNotEmpty;
  final showCoords = d.showCoords && d.coords.isNotEmpty;
  final showTextBlock = showDate || showAddr || showCoords;
  // Teks pojok kiri atas
  if (d.showBadge && d.badge.trim().isNotEmpty) {
    final t = _tp(d.badge.trim(), st(13, bold: true), maxW);
    t.paint(canvas, Offset(marginX, math.max(14 * u, size.height * 0.03)));
  }
  var bottom = size.height - marginBottom;
  // Blok teks (tanggal, alamat, koordinat) dengan garis kuning di kiri
  if (showTextBlock) {
    final barW = 3 * u;
    final gap = 8 * u;
    final textW = maxW - barW - gap;
    final tps = <TextPainter>[
      if (showDate) _tp(d.date, st(15, bold: true), textW),
      if (showAddr) _tp(d.address.trim(), st(13), textW),
      if (showCoords) _tp(d.coords, st(12), textW),
    ];
    final h = tps.fold<double>(0, (a, t) => a + t.height);
    final top = bottom - h;
    canvas.drawRect(Rect.fromLTWH(marginX, top, barW, h), Paint()..color = _amber);
    var y = top;
    for (final t in tps) {
      t.paint(canvas, Offset(marginX + barW + gap, y));
      y += t.height;
    }
    bottom = top - 8 * u;
  }
  // Baris atas: logo + kotak (judul kuning + jam)
  if (logo != null || showBox) {
    final logoH = logo != null ? 42 * u * d.logoScale : 0.0;
    final logoW = logo != null ? logoH * logo.width / logo.height : 0.0;
    final logoGap = (logo != null && showBox) ? 8 * u : 0.0;
    final pad = 3 * u;
    TextPainter? titleTp;
    TextPainter? timeTp;
    var titleBoxW = 0.0, titleBoxH = 0.0, timeW = 0.0, innerH = 0.0;
    var boxW = 0.0, boxH = 0.0;
    if (showBox) {
      final availInner = maxW - logoW - logoGap - 2 * pad;
      if (showTime) {
        timeTp = _tp(d.time, st(26, bold: true, color: _navy, shadow: false), availInner);
        timeW = timeTp.width + 16 * u;
      }
      if (showTitle) {
        titleTp = _tp(title, st(15, bold: true, color: Colors.black, shadow: false),
            math.max(40 * u, availInner - timeW - 16 * u),
            maxLines: 1);
        titleBoxW = titleTp.width + 16 * u;
        titleBoxH = titleTp.height + 8 * u;
      }
      innerH = math.max(titleBoxH, timeTp?.height ?? 0);
      boxW = titleBoxW + timeW + 2 * pad;
      boxH = innerH + 2 * pad;
    }
    final rowH = math.max(logoH, boxH);
    final rowTop = bottom - rowH;
    var x = marginX;
    if (logo != null) {
      canvas.drawImageRect(
        logo,
        Rect.fromLTWH(0, 0, logo.width.toDouble(), logo.height.toDouble()),
        Rect.fromLTWH(x, rowTop + (rowH - logoH) / 2, logoW, logoH),
        Paint()..filterQuality = FilterQuality.high,
      );
      x += logoW + logoGap;
    }
    if (showBox) {
      final boxTop = rowTop + (rowH - boxH) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
            Rect.fromLTWH(x, boxTop, boxW, boxH), Radius.circular(5 * u)),
        Paint()..color = Colors.white,
      );
      var cx = x + pad;
      final innerTop = boxTop + pad;
      if (titleTp != null) {
        final yTop = innerTop + (innerH - titleBoxH) / 2;
        canvas.drawRect(Rect.fromLTWH(cx, yTop, titleBoxW, titleBoxH),
            Paint()..color = _amber);
        titleTp.paint(canvas, Offset(cx + 8 * u, yTop + 4 * u));
        cx += titleBoxW;
      }
      if (timeTp != null) {
        timeTp.paint(
            canvas, Offset(cx + 8 * u, innerTop + (innerH - timeTp.height) / 2));
      }
    }
  }
}

/// Daftar hasil foto (tampil di dalam aplikasi, tanpa membuka galeri HP).
class ResultsPage extends StatelessWidget {
  const ResultsPage(
      {super.key, required this.paths, required this.onOpenGallery});
  final List<String> paths;
  final VoidCallback onOpenGallery;
  Future<void> _shareAll() => SharePlus.instance.share(ShareParams(
      files: paths.map((e) => XFile(e, mimeType: 'image/png')).toList()));
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Hasil (${paths.length})'),
        actions: [
          IconButton(
            tooltip: 'Bagikan semua',
            icon: const Icon(Icons.share),
            onPressed: _shareAll,
          ),
          IconButton(
            tooltip: 'Coba buka galeri HP',
            icon: const Icon(Icons.photo_library_outlined),
            onPressed: onOpenGallery,
          ),
        ],
      ),
      body: GridView.builder(
        padding: const EdgeInsets.all(8),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
        ),
        itemCount: paths.length,
        itemBuilder: (_, i) => GestureDetector(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ViewerPage(paths: paths, index: i),
          )),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.file(File(paths[i]), fit: BoxFit.cover, cacheWidth: 500),
          ),
        ),
      ),
    );
  }
}

/// Penampil foto layar penuh: geser kiri/kanan, cubit untuk zoom.
class ViewerPage extends StatefulWidget {
  const ViewerPage({super.key, required this.paths, required this.index});
  final List<String> paths;
  final int index;
  @override
  State<ViewerPage> createState() => _ViewerPageState();
}

class _ViewerPageState extends State<ViewerPage> {
  late final PageController _pc = PageController(initialPage: widget.index);
  late int _i = widget.index;
  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text('${_i + 1} / ${widget.paths.length}'),
        actions: [
          IconButton(
            tooltip: 'Bagikan foto ini',
            icon: const Icon(Icons.share),
            onPressed: () => SharePlus.instance.share(ShareParams(
                files: [XFile(widget.paths[_i], mimeType: 'image/png')])),
          ),
        ],
      ),
      body: PageView.builder(
        controller: _pc,
        itemCount: widget.paths.length,
        onPageChanged: (i) => setState(() => _i = i),
        itemBuilder: (_, i) => InteractiveViewer(
          child: Center(child: Image.file(File(widget.paths[i]))),
        ),
      ),
    );
  }
}
