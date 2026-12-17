import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sensors_plus/sensors_plus.dart';

import 'main.dart' show WmData, WatermarkPainter, ViewerPage;
import 'night_probe.dart';

/// Satu frame hasil jepretan. [dark] = frame sengaja digelapkan (HDR mode malam).
class BurstFrame {
  const BurstFrame(this.file, {this.dark = false});
  final File file;
  final bool dark;
}

/// Fungsi (dari layar utama) yang memproses satu hasil jepretan:
/// perbaikan kualitas + watermark (bila [wm] tidak null) + simpan ke galeri.
/// [frames] berisi 1 foto, atau beberapa frame burst (mode malam) yang
/// dikirim satu per satu SAAT dijepret, sehingga penumpukan sudah berjalan
/// sementara frame berikutnya masih diambil. Stream ditutup setelah frame
/// terakhir. Mengembalikan path file hasil.
typedef ShotProcessor = Future<String> Function(
  Stream<BurstFrame> frames,
  WmData? wm, {
  required bool night,
  required bool enhance,
  required bool mirror,
  required int turns,
});

/// Kamera dalam aplikasi: pratinjau langsung dengan watermark, centang
/// watermark, edit watermark, hitung mundur, flash, mode malam, zoom, fokus.
class CameraPage extends StatefulWidget {
  const CameraPage({
    super.key,
    required this.wm,
    required this.changes,
    required this.syncData,
    required this.snapshot,
    required this.editorBuilder,
    required this.process,
    required this.onReady,
    this.startFront = false,
  });

  /// true -> langsung buka kamera depan (mis. untuk absen selfie).
  final bool startFront;

  /// Data watermark yang sama dengan layar utama (pengaturan dibagi bersama).
  final WmData wm;

  /// Berubah setiap kali pengaturan / jam berubah -> pratinjau digambar ulang.
  final Listenable changes;

  /// Mengisi [wm] dari kolom isian & jam sekarang.
  final void Function() syncData;

  /// Salinan watermark pada detik jepret (jam dibekukan).
  final WmData Function() snapshot;

  /// Isi panel "Edit watermark" (sama persis dengan layar utama).
  final List<Widget> Function() editorBuilder;

  final ShotProcessor process;

  /// Dipanggil sekali setelah kamera siap (mis. untuk mengambil lokasi).
  final void Function() onReady;

  @override
  State<CameraPage> createState() => _CameraPageState();
}

class _CameraPageState extends State<CameraPage> with WidgetsBindingObserver {
  List<CameraDescription> _cams = [];
  int _camIndex = 0;
  CameraController? _c;
  bool _initing = true;
  bool _starting = false;
  String? _error;
  bool _readyFired = false;

  bool _hiRes = true;
  FlashMode _flash = FlashMode.off;
  bool _night = false;
  bool _enhance = true;
  bool _wmOn = true;
  bool _mirror = true; // selfie: hasil dicerminkan seperti pratinjau
  int _timerSec = 0;
  bool _bursting = false;
  int _burstDone = 0;
  int _burstTotal = 0;

  int _count = 0;
  int _cdToken = 0;
  bool _counting = false;
  bool _capturing = false;
  bool _screenFlash = false;
  int _pending = 0;
  final List<String> _shots = [];

  double _minZoom = 1;
  double _maxZoom = 1;
  double _zoom = 1;
  double _baseZoom = 1;
  double _maxExp = 0;
  double _minExp = 0;
  Offset? _focusPt;
  Timer? _focusTimer;
  // Arah HP dari sensor: berapa kali foto/pratinjau (piksel kamera) harus
  // diputar SEARAH jarum jam (x90 derajat) agar tegak di dunia nyata (0..3).
  //   0 = HP tegak, 1 = HP miring ke kanan (atas HP ke kanan),
  //   2 = HP terbalik, 3 = HP miring ke kiri (atas HP ke kiri).
  int _q = 0;
  double _fx = 0; // percepatan x/y yang sudah dihaluskan
  double _fy = 9.8;
  StreamSubscription<AccelerometerEvent>? _accSub;
  String? _msg; // pesan singkat (ikut berputar bersama layar)
  Timer? _msgTimer;

  bool get _isFront =>
      _cams.isNotEmpty &&
      _cams[_camIndex].lensDirection == CameraLensDirection.front;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Layar kamera selalu potret; arah foto ditentukan sendiri dari sensor
    // (lebih andal daripada rotasi layar / plugin).
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    try {
      _accSub = accelerometerEventStream(
              samplingPeriod: SensorInterval.normalInterval)
          .listen(_onAcc, onError: (_) {});
    } catch (_) {}
    _initCameras();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusTimer?.cancel();
    _msgTimer?.cancel();
    _accSub?.cancel();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    _cdToken++;
    _c?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _c;
    if (state == AppLifecycleState.inactive) {
      if (c != null && c.value.isInitialized) {
        setState(() => _c = null);
        c.dispose();
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_c == null && !_initing && !_starting && _cams.isNotEmpty &&
          _error == null) {
        _startCamera();
      }
    }
  }

  /// Pesan singkat di dalam layar kamera (ikut berputar mengikuti arah HP,
  /// berbeda dengan SnackBar yang selalu mengikuti layar potret).
  void _toast(String msg, {int ms = 2000}) {
    if (!mounted) return;
    setState(() => _msg = msg);
    _msgTimer?.cancel();
    _msgTimer = Timer(Duration(milliseconds: ms), () {
      if (mounted) setState(() => _msg = null);
    });
  }

  Future<void> _safe(Future<void> Function() f) async {
    try {
      await f();
    } catch (_) {}
  }

  bool _isPermissionError(Object e) =>
      e is CameraException &&
      (e.code.contains('Denied') || e.code.contains('Restricted'));

  // ---------- Menyalakan kamera ----------
  Future<void> _initCameras() async {
    if (mounted) {
      setState(() {
        _initing = true;
        _error = null;
      });
    }
    try {
      _cams = await availableCameras();
      if (_cams.isEmpty) {
        if (mounted) {
          setState(() {
            _initing = false;
            _error = 'Kamera tidak ditemukan di HP ini';
          });
        }
        return;
      }
      final want = widget.startFront
          ? CameraLensDirection.front
          : CameraLensDirection.back;
      final first = _cams.indexWhere((c) => c.lensDirection == want);
      _camIndex = first < 0 ? 0 : first;
      if (widget.startFront && _isFront) _flash = FlashMode.off;
      await _startCamera();
    } catch (e) {
      _fail(e);
    }
  }

  void _fail(Object e) {
    if (!mounted) return;
    String msg;
    if (_isPermissionError(e)) {
      msg = 'Izin kamera ditolak. Aktifkan izin Kamera di Pengaturan HP > '
          'Aplikasi > WM Mark, lalu coba lagi.';
    } else if (e is CameraException) {
      msg = 'Kamera gagal dibuka (${e.description ?? e.code})';
    } else {
      msg = 'Kamera gagal dibuka: $e';
    }
    setState(() {
      _initing = false;
      _error = msg;
      _c = null;
    });
  }

  Future<void> _startCamera() async {
    if (_starting || _cams.isEmpty) return;
    _starting = true;
    final old = _c;
    if (mounted) {
      setState(() {
        _initing = true;
        _error = null;
        _c = null;
      });
    }
    try {
      try {
        await old?.dispose();
      } catch (_) {}
      final presets = _hiRes
          ? [ResolutionPreset.max, ResolutionPreset.veryHigh]
          : [ResolutionPreset.veryHigh, ResolutionPreset.high];
      CameraController? ctrl;
      Object? lastErr;
      for (final pr in presets) {
        final c = CameraController(
          _cams[_camIndex],
          pr,
          enableAudio: false,
          imageFormatGroup: ImageFormatGroup.jpeg,
        );
        try {
          await c.initialize();
          ctrl = c;
          break;
        } catch (e) {
          lastErr = e;
          try {
            await c.dispose();
          } catch (_) {}
          if (_isPermissionError(e)) break;
        }
      }
      if (ctrl == null) throw (lastErr ?? 'tidak diketahui');
      final cam = ctrl;
      if (!mounted) {
        await cam.dispose();
        return;
      }
      var minZ = 1.0;
      var maxZ = 1.0;
      var maxE = 0.0;
      var minE = 0.0;
      try {
        minZ = await cam.getMinZoomLevel();
        maxZ = await cam.getMaxZoomLevel();
      } catch (_) {}
      try {
        maxE = await cam.getMaxExposureOffset();
        minE = await cam.getMinExposureOffset();
      } catch (_) {}
      if (!_isFront) {
        await _safe(() => cam.setFlashMode(_flash));
      }
      _maxExp = maxE;
      _minExp = minE;
      await _applyNight(cam);
      if (!mounted) {
        await cam.dispose();
        return;
      }
      await _safe(() => cam.lockCaptureOrientation(DeviceOrientation.portraitUp));
      setState(() {
        _c = cam;
        _initing = false;
        _minZoom = math.min(minZ, 1.0);
        _maxZoom = math.max(maxZ, 1.0);
        _zoom = 1.0;
      });
      if (!_readyFired) {
        _readyFired = true;
        widget.onReady();
      }
    } catch (e) {
      _fail(e);
    } finally {
      _starting = false;
    }
  }

  void _onAcc(AccelerometerEvent e) {
    // Haluskan dulu supaya tidak "loncat" saat HP bergetar / digoyang.
    _fx = _fx * 0.7 + e.x * 0.3;
    _fy = _fy * 0.7 + e.y * 0.3;
    final ax = _fx.abs();
    final ay = _fy.abs();
    var nq = _q;
    if (ay > ax + 2.5 && ay > 5) {
      nq = _fy > 0 ? 0 : 2; // tegak / terbalik
    } else if (ax > ay + 2.5 && ax > 5) {
      // Android: x > 0 berarti sisi kanan HP menghadap ke atas = HP diputar
      // berlawanan arah jarum jam (atas HP ke kiri). Gambar kamera lalu harus
      // diputar 90 derajat BERLAWANAN jarum jam (= 3 putaran searah) agar
      // tegak. Sebaliknya untuk x < 0.
      nq = _fx > 0 ? 3 : 1;
    }
    if (nq != _q && mounted) setState(() => _q = nq);
  }

  /// Putaran seluruh tampilan kamera (tombol, pratinjau, dll.) agar terlihat
  /// tegak bagi pengguna, mirip Timemark. Kebalikan dari putaran gambar.
  int get _uiTurns => (4 - _q) % 4;

  /// Putaran pratinjau. Pratinjau kamera depan sudah tercermin oleh plugin,
  /// jadi saat landscape perlu +180 agar cerminnya tetap kiri-kanan.
  int get _previewTurns =>
      (_isFront && _q.isOdd) ? (_q + 2) % 4 : _q;

  /// Titik pada layar (0..1, sudah tegak) -> titik pada pratinjau asli.
  Offset _toSensorPoint(Offset n, int k) {
    switch (k % 4) {
      case 1:
        return Offset(n.dy, 1 - n.dx);
      case 2:
        return Offset(1 - n.dx, 1 - n.dy);
      case 3:
        return Offset(1 - n.dy, n.dx);
      default:
        return n;
    }
  }

  /// Mode malam: eksposur dibiarkan normal (EV 0) supaya lampu tidak
  /// terbakar & noise tidak diperkuat sensor. Terangnya foto diperoleh dari
  /// penumpukan beberapa frame + tone mapping setelah jepret (night_engine.dart).
  Future<void> _applyNight([CameraController? ctrl]) async {
    final c = ctrl ?? _c;
    if (c == null) return;
    await _safe(() async {
      await c.setExposureOffset(0.0);
    });
  }

  // ---------- Kontrol ----------
  Future<void> _cycleFlash() async {
    final modes = _isFront
        ? [FlashMode.off, FlashMode.always]
        : [FlashMode.off, FlashMode.auto, FlashMode.always, FlashMode.torch];
    final i = modes.indexOf(_flash);
    final next = modes[(i + 1) % modes.length];
    setState(() => _flash = next);
    if (!_isFront) {
      await _safe(() => _c!.setFlashMode(next));
    }
  }

  String get _flashLabel {
    switch (_flash) {
      case FlashMode.off:
        return 'Flash mati';
      case FlashMode.auto:
        return 'Flash auto';
      case FlashMode.always:
        return 'Flash nyala';
      case FlashMode.torch:
        return 'Senter';
    }
  }

  IconData get _flashIcon {
    switch (_flash) {
      case FlashMode.off:
        return Icons.flash_off;
      case FlashMode.auto:
        return Icons.flash_auto;
      case FlashMode.always:
        return Icons.flash_on;
      case FlashMode.torch:
        return Icons.flashlight_on;
    }
  }

  void _cycleTimer() {
    const opts = [0, 3, 5, 10];
    final i = opts.indexOf(_timerSec);
    setState(() => _timerSec = opts[(i + 1) % opts.length]);
  }

  Future<void> _toggleNight() async {
    setState(() => _night = !_night);
    await _applyNight();
    _toast(_night
        ? 'Mode malam: beberapa jepretan ditumpuk (jumlahnya menyesuaikan gelap-terang). Tahan HP stabil.'
        : 'Mode malam mati');
  }

  Future<void> _toggleRes() async {
    if (_initing || _capturing || _counting) return;
    setState(() => _hiRes = !_hiRes);
    _toast(_hiRes
        ? 'Resolusi maksimal (paling detail)'
        : 'Resolusi tinggi (lebih cepat)');
    await _startCamera();
  }

  Future<void> _flip() async {
    if (_cams.length < 2 || _initing || _capturing || _counting) return;
    final wantFront = !_isFront;
    final idx = _cams.indexWhere((c) =>
        c.lensDirection ==
        (wantFront ? CameraLensDirection.front : CameraLensDirection.back));
    if (idx < 0) {
      _toast('Kamera ${wantFront ? "depan" : "belakang"} tidak ada');
      return;
    }
    setState(() {
      _camIndex = idx;
      if (wantFront &&
          (_flash == FlashMode.auto || _flash == FlashMode.torch)) {
        _flash = FlashMode.off;
      }
    });
    await _startCamera();
  }

  void _focusAt(Offset p, Size size) {
    final c = _c;
    if (c == null || size.width <= 0 || size.height <= 0) return;
    final n = Offset(
      (p.dx / size.width).clamp(0.0, 1.0).toDouble(),
      (p.dy / size.height).clamp(0.0, 1.0).toDouble(),
    );
    final sp = _toSensorPoint(n, _previewTurns);
    setState(() => _focusPt = p);
    _focusTimer?.cancel();
    _focusTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _focusPt = null);
    });
    _safe(() => c.setFocusMode(FocusMode.auto));
    _safe(() => c.setFocusPoint(sp));
    _safe(() => c.setExposurePoint(sp));
  }

  void _setZoom(double z) {
    final c = _c;
    if (c == null) return;
    final v = z.clamp(_minZoom, _maxZoom).toDouble();
    if ((v - _zoom).abs() < 0.02) return;
    setState(() => _zoom = v);
    _safe(() => c.setZoomLevel(v));
  }

  // ---------- Jepret ----------
  Future<void> _onShutter() async {
    if (_counting) {
      _cdToken++;
      setState(() {
        _counting = false;
        _count = 0;
      });
      return;
    }
    if (_c == null || _capturing) return;
    if (_timerSec > 0) {
      final token = ++_cdToken;
      setState(() {
        _counting = true;
        _count = _timerSec;
      });
      for (var i = _timerSec; i > 0; i--) {
        if (!mounted || token != _cdToken) return;
        setState(() => _count = i);
        HapticFeedback.selectionClick();
        SystemSound.play(SystemSoundType.click);
        await Future.delayed(const Duration(seconds: 1));
      }
      if (!mounted || token != _cdToken) return;
      setState(() {
        _counting = false;
        _count = 0;
      });
    }
    await _takeNow();
  }

  Future<void> _takeNow() async {
    final c = _c;
    if (c == null || _capturing) return;
    setState(() => _capturing = true);
    try {
      final useScreenFlash = _isFront && _flash == FlashMode.always;
      if (useScreenFlash) {
        setState(() => _screenFlash = true);
        await Future.delayed(const Duration(milliseconds: 400));
      }
      // Jam, lokasi, dan arah HP dibekukan tepat saat jepret.
      final snap = _wmOn ? widget.snapshot() : null;
      final qNow = _q;
      final previewNow = _previewTurns;
      final night = _night;
      final enhance = _enhance;
      final mirror = _isFront && _mirror;
      // Mode malam tanpa flash -> burst beberapa frame untuk ditumpuk.
      final burst = night && _flash == FlashMode.off && !useScreenFlash;
      // dicermin: balik kiri-kanan lalu putar seperti pratinjau; tidak: putar biasa
      final turns = mirror ? previewNow : qNow;

      // Mulai pemrosesan; frame dialirkan lewat [stream] saat dijepret.
      void startProcess(Stream<BurstFrame> stream) {
        if (mounted) setState(() => _pending++);
        widget
            .process(stream, snap,
                night: night, enhance: enhance, mirror: mirror, turns: turns)
            .then(
          (path) {
            if (!mounted) return;
            setState(() {
              _pending--;
              _shots.add(path);
            });
            _toast('Tersimpan ke galeri (${_shots.length})', ms: 1200);
          },
          onError: (Object e) {
            if (!mounted) return;
            setState(() => _pending--);
            _toast('Gagal memproses foto: $e');
          },
        );
      }

      if (burst) {
        if (mounted) {
          setState(() {
            _bursting = true;
            _burstDone = 0;
            _burstTotal = 0;
          });
        }
        StreamController<BurstFrame>? ctrl;
        try {
          // kunci eksposur agar kecerahan semua frame sama
          await _safe(() => c.setExposureMode(ExposureMode.locked));
          // frame pertama: kalau gagal -> galat biasa (belum ada yang diproses)
          final first = File((await c.takePicture()).path);
          HapticFeedback.mediumImpact();
          ctrl = StreamController<BurstFrame>();
          startProcess(ctrl.stream);
          ctrl.add(BurstFrame(first));
          if (mounted) setState(() => _burstDone = 1);
          try {
            // Frame pertama menentukan: berapa frame, perlu HDR atau tidak.
            final st = await probeFrame(first);
            final p30 = st?.p30 ?? 45;
            final total = p30 < 30 ? 6 : (p30 < 60 ? 4 : 3);
            final hdr = st != null && st.clip > 0.012 && _minExp <= -1.0;
            if (mounted) setState(() => _burstTotal = total + (hdr ? 1 : 0));
            for (var i = 1; i < total; i++) {
              if (!mounted) break;
              final xf = await c.takePicture();
              ctrl.add(BurstFrame(File(xf.path)));
              if (mounted) setState(() => _burstDone = i + 1);
            }
            if (hdr && mounted) {
              // Frame gelap (EV negatif) untuk memulihkan lampu/langit terbakar
              await _safe(() => c.setExposureMode(ExposureMode.auto));
              await _safe(() => c.setExposureOffset(math.max(_minExp, -2.0)));
              await Future.delayed(const Duration(milliseconds: 550));
              final xf = await c.takePicture();
              ctrl.add(BurstFrame(File(xf.path), dark: true));
              if (mounted) setState(() => _burstDone = total + 1);
            }
          } catch (_) {
            // pakai frame yang sudah didapat
          }
        } finally {
          await _safe(() => c.setExposureOffset(0.0));
          await _safe(() => c.setExposureMode(ExposureMode.auto));
          await ctrl?.close();
          if (mounted) {
            setState(() {
              _bursting = false;
              _burstTotal = 0;
            });
          }
        }
        if (mounted) setState(() => _screenFlash = false);
        HapticFeedback.mediumImpact();
        SystemSound.play(SystemSoundType.click);
      } else {
        final xf = await c.takePicture();
        if (mounted) setState(() => _screenFlash = false);
        HapticFeedback.mediumImpact();
        SystemSound.play(SystemSoundType.click);
        startProcess(Stream<BurstFrame>.value(BurstFrame(File(xf.path))));
      }
    } on CameraException catch (e) {
      _toast('Gagal mengambil foto: ${e.description ?? e.code}');
    } catch (e) {
      _toast('Gagal mengambil foto: $e');
    } finally {
      if (mounted) {
        setState(() {
          _capturing = false;
          _screenFlash = false;
        });
      }
    }
  }

  void _openEditor() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.65),
          child: AnimatedBuilder(
            animation: widget.changes,
            builder: (_, __) => ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('Edit watermark',
                          style: Theme.of(ctx).textTheme.titleMedium),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text('Selesai'),
                    ),
                  ],
                ),
                ...widget.editorBuilder(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openViewer() {
    if (_shots.isEmpty) return;
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) =>
          ViewerPage(paths: List<String>.of(_shots), index: _shots.length - 1),
    ));
  }

  // ---------- Tampilan ----------
  Widget _tool(IconData icon, String label,
      {bool active = false, VoidCallback? onTap}) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: active ? Colors.amber : Colors.white, size: 24),
            const SizedBox(height: 2),
            Text(label,
                style: TextStyle(
                    color: active ? Colors.amber : Colors.white70,
                    fontSize: 11)),
          ],
        ),
      ),
    );
  }

  Widget _toolsBar() {
    return Center(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Kembali',
              color: Colors.white,
              icon: const Icon(Icons.arrow_back),
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            _tool(_flashIcon, _flashLabel,
                active: _flash != FlashMode.off, onTap: _cycleFlash),
            _tool(
              _timerSec == 0 ? Icons.timer_off_outlined : Icons.timer,
              _timerSec == 0 ? 'Timer mati' : 'Timer $_timerSec dtk',
              active: _timerSec > 0,
              onTap: _cycleTimer,
            ),
            _tool(
              _night ? Icons.nightlight_round : Icons.nightlight_outlined,
              'Mode malam',
              active: _night,
              onTap: _toggleNight,
            ),
            if (_isFront)
              _tool(Icons.flip, _mirror ? 'Cermin' : 'Tanpa cermin',
                  active: _mirror,
                  onTap: () => setState(() => _mirror = !_mirror)),
            _tool(Icons.auto_awesome, 'Perbaiki',
                active: _enhance,
                onTap: () => setState(() => _enhance = !_enhance)),
            _tool(Icons.high_quality, _hiRes ? 'Resol. maks' : 'Resol. tinggi',
                active: _hiRes, onTap: _toggleRes),
          ],
        ),
      ),
    );
  }

  Widget _wmRow() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => _wmOn = !_wmOn),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: Colors.white12,
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _wmOn ? Icons.check_box : Icons.check_box_outline_blank,
                  color: _wmOn ? Colors.amber : Colors.white70,
                  size: 22,
                ),
                const SizedBox(width: 6),
                const Text('Watermark',
                    style: TextStyle(color: Colors.white)),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        OutlinedButton.icon(
          onPressed: _wmOn ? _openEditor : null,
          icon: const Icon(Icons.edit, size: 18),
          label: const Text('Edit'),
          style: OutlinedButton.styleFrom(
            foregroundColor: Colors.white,
            disabledForegroundColor: Colors.white30,
            side: const BorderSide(color: Colors.white54),
          ),
        ),
      ],
    );
  }

  Widget _thumb() {
    final has = _shots.isNotEmpty;
    return GestureDetector(
      onTap: has ? _openViewer : null,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: Colors.white12,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white54, width: 1.5),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: has
                  ? Image.file(File(_shots.last),
                      width: 56, height: 56, fit: BoxFit.cover, cacheWidth: 200)
                  : const Center(
                      child: Icon(Icons.photo_library_outlined,
                          color: Colors.white70)),
            ),
          ),
          if (_pending > 0)
            const Positioned(
              right: -4,
              top: -4,
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                    strokeWidth: 2.5, color: Colors.amber),
              ),
            ),
        ],
      ),
    );
  }

  Widget _shutter() {
    final busy = _capturing && !_counting;
    return GestureDetector(
      onTap: (_initing || _c == null || busy) ? null : _onShutter,
      child: Container(
        width: 78,
        height: 78,
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 4),
        ),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _counting
                ? Colors.redAccent
                : (busy ? Colors.white54 : Colors.white),
          ),
          child: _counting
              ? const Icon(Icons.close, color: Colors.white, size: 34)
              : null,
        ),
      ),
    );
  }

  Widget _flipBtn() {
    return SizedBox(
      width: 56,
      height: 56,
      child: IconButton(
        tooltip: 'Ganti kamera depan/belakang',
        color: Colors.white,
        iconSize: 30,
        icon: const Icon(Icons.flip_camera_android),
        onPressed: (_cams.length < 2) ? null : _flip,
      ),
    );
  }

  Widget _buildPreview() {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.no_photography, color: Colors.white54, size: 48),
            const SizedBox(height: 12),
            Text(_error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _initCameras,
              child: const Text('Coba lagi'),
            ),
          ],
        ),
      );
    }
    final c = _c;
    if (c == null || !c.value.isInitialized) {
      return const CircularProgressIndicator();
    }
    // Kotak pratinjau mengikuti arah FISIK HP (dari sensor): potret atau landscape.
    final k = _previewTurns;
    final a0 = c.value.aspectRatio;
    final la = a0 >= 1 ? a0 : 1 / a0; // rasio sisi panjang / pendek (>= 1)
    final ar = k.isOdd ? la : 1 / la;
    return AspectRatio(
      aspectRatio: ar,
      child: LayoutBuilder(
        builder: (ctx, box) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _focusAt(d.localPosition, box.biggest),
          onScaleStart: (_) => _baseZoom = _zoom,
          onScaleUpdate: (d) {
            if (d.pointerCount < 2) return;
            _setZoom(_baseZoom * d.scale);
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              RotatedBox(quarterTurns: k, child: CameraPreview(c)),
              if (_wmOn)
                IgnorePointer(
                  child: AnimatedBuilder(
                    animation: widget.changes,
                    builder: (_, __) {
                      widget.syncData();
                      return CustomPaint(
                        painter: WatermarkPainter(photo: null, d: widget.wm),
                      );
                    },
                  ),
                ),
              if (_focusPt != null)
                Positioned(
                  left: _focusPt!.dx - 30,
                  top: _focusPt!.dy - 30,
                  child: IgnorePointer(
                    child: Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.amber, width: 2),
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                  ),
                ),
              if (_counting)
                IgnorePointer(
                  child: Center(
                    child: Text(
                      '$_count',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 120,
                        fontWeight: FontWeight.bold,
                        shadows: [Shadow(blurRadius: 14, color: Colors.black87)],
                      ),
                    ),
                  ),
                ),
              if (_pending > 0)
                Positioned(
                  top: 8,
                  left: 8,
                  child: _badge('Memproses $_pending foto...'),
                ),
              if (_bursting)
                Positioned(
                  top: 8,
                  right: 8,
                  child: _badge(_burstTotal > 0
                      ? 'Tahan HP stabil... $_burstDone/$_burstTotal'
                      : 'Tahan HP stabil...'),
                )
              else if (_night)
                Positioned(
                  top: 8,
                  right: 8,
                  child: _badge('Malam'),
                ),
              if ((_zoom - 1).abs() > 0.05)
                Positioned(
                  bottom: 8,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: GestureDetector(
                      onTap: () => _setZoom(1.0),
                      child: _badge('${_zoom.toStringAsFixed(1)}x'),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.black54,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(t, style: const TextStyle(color: Colors.white, fontSize: 12)),
      );

  @override
  Widget build(BuildContext context) {
    final preview = _buildPreview();
    // Layar HP dikunci potret; seluruh isi kamera diputar sendiri mengikuti
    // arah HP (RotatedBox), jadi di mata pengguna tampil tegak: potret atau
    // landscape (tombol rana di sisi kanan), seperti Timemark.
    final content = LayoutBuilder(
      builder: (ctx, box) {
        final portrait = box.maxHeight >= box.maxWidth;
        final Widget body;
        if (portrait) {
          body = Column(
            children: [
              _toolsBar(),
              Expanded(child: Center(child: preview)),
              const SizedBox(height: 10),
              _wmRow(),
              const SizedBox(height: 14),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [_thumb(), _shutter(), _flipBtn()],
              ),
              const SizedBox(height: 16),
            ],
          );
        } else {
          body = Row(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    Center(child: preview),
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child:
                          Container(color: Colors.black38, child: _toolsBar()),
                    ),
                    Positioned(left: 8, bottom: 8, child: _wmRow()),
                  ],
                ),
              ),
              SizedBox(
                width: 110,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [_thumb(), _shutter(), _flipBtn()],
                ),
              ),
            ],
          );
        }
        return Stack(
          children: [
            Positioned.fill(child: body),
            if (_msg != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: portrait ? 110 : 56,
                child: IgnorePointer(child: Center(child: _badge(_msg!))),
              ),
          ],
        );
      },
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          SafeArea(
            child: RotatedBox(quarterTurns: _uiTurns, child: content),
          ),
          if (_screenFlash)
            const Positioned.fill(
              child: IgnorePointer(child: ColoredBox(color: Colors.white)),
            ),
        ],
      ),
    );
  }
}
