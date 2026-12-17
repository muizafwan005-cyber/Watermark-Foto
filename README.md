[README.md](https://github.com/user-attachments/files/36094896/README.md)
# WM Mark - Instant Watermark by Muiz

Pilih foto dari galeri, tambahkan watermark jam, tanggal, dan lokasi (gaya Timemark), lalu simpan ke galeri.

- Jam & tanggal: otomatis dari HP, atau matikan saklar untuk mengisi sendiri.
- Lokasi: otomatis dari GPS HP (tombol target), atau ketik/edit sendiri.

## Cara membuat APK lewat GitHub
1. Buat repository baru di GitHub.
2. Upload **isi** folder ini (pubspec.yaml, lib/, .github/, dst.) ke root repository.
3. Buka tab **Actions** -> workflow **Build APK** (jalan otomatis saat push, atau klik *Run workflow*).
4. Setelah hijau, buka run tersebut -> bagian **Artifacts** -> unduh `watermark-foto-apk`.
5. Ekstrak zip, pindahkan `app-release.apk` ke HP, lalu instal (izinkan "instal dari sumber tidak dikenal").

## Fitur tampilan
Setiap elemen bisa dimunculkan/disembunyikan lewat chip: Judul, Jam, Tanggal, Alamat, Koordinat, Logo, Teks pojok.
Logo dipilih dari galeri (PNG transparan paling bagus), diletakkan di sebelah kiri kotak judul + jam, ukuran bisa diatur.

## Banyak foto sekaligus
Tombol pilih foto menerima banyak foto. Semua foto memakai pengaturan watermark yang sama (judul, jam, lokasi, logo, dll.).
Tap thumbnail untuk melihat pratinjau tiap foto. Tombol "Simpan semua" memproses satu per satu dan menyimpan ke album "WM Mark".

## Lihat galeri & bagikan
- **Lihat galeri**: membuka aplikasi galeri HP.
- **Bagikan**: membuat hasil watermark (semua foto yang dipilih) lalu membuka menu bagikan HP (WhatsApp, Telegram, email, dll.). Foto tidak otomatis masuk galeri kecuali Anda menekan Simpan.

## Pembaruan v1.7
- **Judul bisa disimpan**: ubah judul (mis. PATROLI), tekan **Simpan judul**. Saat aplikasi dibuka lagi, judul tetap PATROLI. Pilihan chip, teks pojok, dan logo juga ikut diingat.
- **Banyak foto lebih stabil**: foto diproses satu per satu tanpa lewat layar, hasil dikecilkan otomatis (maks 2560 px) agar memori HP aman. Bila ada satu foto gagal, foto lain tetap tersimpan dan jumlah yang gagal ditampilkan.
- **Watermark konsisten ala Timemark**: ukuran mengikuti sisi terpendek foto dan lebar kotak dibatasi, sehingga potret dan lanskap sama besar. Jarak dari bawah dibuat lebih tinggi untuk potret.
- Hasil disimpan sebagai JPEG (lebih kecil dari PNG).

## Pembaruan v1.8 - Kamera dalam aplikasi
Tombol **Buka kamera** di layar utama. Foto langsung diberi watermark dan disimpan ke album "WM Mark".
- **Centang Watermark**: nyalakan/matikan watermark per jepretan. Tombol **Edit** membuka panel yang sama dengan layar utama (judul, jam manual, alamat, logo, chip tampil/sembunyi); pratinjau berubah langsung.
- **Timer**: mati / 3 / 5 / 10 detik, ada angka hitung mundur (tekan tombol merah untuk batal).
- **Flash**: mati / auto / nyala / senter (kamera depan: flash layar).
- **Mode malam**: eksposur kamera dinaikkan + foto dicerahkan & dikurangi noise setelah jepret. Tahan HP stabil.
- **Perbaiki**: auto-levels, kontras, saturasi, penajaman halus (bisa dimatikan).
- **Resolusi**: maksimal / tinggi. Zoom cubit, ketuk layar untuk fokus, ganti kamera depan/belakang.
- Foto diproses di latar belakang, jadi bisa langsung jepret lagi. Hasil bisa dilihat lewat thumbnail.
- **Kamera bawaan HP**: memakai aplikasi kamera bawaan (HDR/malam pabrikan) lalu diberi watermark - pilihan terbaik bila ingin kualitas semaksimal kamera HP.
- **Kamera depan (absen)**: tombol khusus di layar utama membuka kamera depan langsung. Di kamera, tombol **Cermin** menentukan hasil selfie dicerminkan seperti pratinjau atau tidak; teks watermark tidak pernah terbalik. Flash di kamera depan memakai layar putih.

## Pembaruan v1.9 - Kamera landscape ala Timemark
- **Foto landscape tidak lagi terbalik**: arah putaran dari sensor sebelumnya tertukar (HP miring kiri/kanan menghasilkan foto terbalik 180 derajat). Sekarang foto selalu tegak di potret, landscape kiri, landscape kanan, maupun HP terbalik.
- **Pratinjau ikut berputar**: seluruh layar kamera (pratinjau + watermark + tombol) diputar mengikuti arah HP, jadi saat HP dimiringkan tampil landscape dengan tombol rana di sisi kanan. Pratinjau = hasil foto.
- Pesan singkat (mis. "Tersimpan ke galeri") kini ikut berputar, dan arah HP dikunci tepat saat jepret.
- Tidak bergantung pada pengaturan "Putar otomatis" HP (memakai sensor langsung).

## Pembaruan v1.9 - Nama & logo
- Nama aplikasi sekarang **WM Mark** (nama di HP, judul, dan album galeri).
- Ikon aplikasi memakai logo kamera (folder `android_res/`, dipasang otomatis oleh workflow).
- Layar pembuka (splash) menampilkan logo lengkap `assets/splash.png` selama sekitar 2 detik.

## Pembaruan v2.0 - Mode Malam Pro (ala GCam)
Mode malam dirombak total. Sebelumnya: eksposur kamera dinaikkan lalu satu foto dicerahkan, sehingga noise ikut diperkuat dan lampu terbakar. Sekarang:
- **Burst 8 frame**: tekan tombol rana sekali, HP menjepret 8 frame beruntun (±3-4 detik, tahan HP stabil; muncul penghitung "Tahan HP stabil... 3/8"). Eksposur dikunci selama burst supaya kecerahan seragam.
- **Penyejajaran & penumpukan**: tiap frame disejajarkan terhadap frame pertama (global, lalu per-tile 64 px) dan digabung. Bagian yang bergerak (orang/kendaraan) otomatis ditolak sehingga tidak muncul bayangan ganda. Menumpuk N frame menurunkan noise ±1/sqrt(N).
- **Denoise**: warna (chroma) dihaluskan kuat, kecerahan (luma) dengan filter bilateral yang sadar-tepi + penghalus area datar + peredam bintik.
- **Tone mapping lokal**: bayangan diangkat sesuai gelap-terang lingkungan, highlight (lampu) dikompres lembut. EV kamera kini normal (0), tidak lagi dinaikkan.
- **Penajaman halus** dengan "coring" agar noise sisa tidak ikut tajam (tombol Perbaiki masih berlaku).
- Bila flash menyala (atau flash layar kamera depan), mode malam memakai 1 frame saja, tetap dengan denoise & tone mapping baru.
- Mesin ada di `lib/night_engine.dart` (Dart murni, berjalan di isolate terpisah). Hasil mode malam dibatasi sisi terpanjang 2560 px agar memori HP aman.
- Mode non-malam (siang) tidak berubah.

## Pembaruan v2.1 - Lebih cepat + HDR untuk cahaya terang
**Lebih cepat (kualitas sama):**
- Jumlah frame burst kini menyesuaikan adegan: bayangan sangat gelap = 6 frame, sedang = 4, cukup terang = 3 (sebelumnya selalu 8). Frame pertama dianalisis sekilas (versi mini 160 px) untuk menentukan ini.
- Pemrosesan dimulai sejak frame pertama (frame dikirim ke pengolah sambil kamera masih menjepret frame berikutnya), jadi setelah jepretan terakhir tinggal tahap akhir.
- Parameter denoise & pengangkatan bayangan otomatis menyesuaikan jumlah frame.

**Cahaya lebih natural (HDR):**
- Bila frame pertama punya area terbakar (>1,2% piksel putih mati, mis. lampu, jendela, matahari), kamera menambah 1 frame gelap (EV -2, bila HP mendukung) di akhir burst.
- Frame gelap disejajarkan lalu digabung di ruang cahaya linear **hanya pada area yang terbakar**; highlight lalu dikompres lembut sehingga lampu punya gradasi, bukan bercak putih datar. Bayangan (wajah dst.) tetap diambil dari frame terang yang sudah ditumpuk (bersih).
- Rasio eksposur dihitung dari data, bukan ditebak. Bila frame gelap tidak masuk akal atau tidak bisa disejajarkan, otomatis diabaikan (hasil = seperti tanpa HDR).
- Batas bayangan yang bisa diangkat naik (maks 4,5x untuk ≥5 frame) agar wajah backlight lebih terang.
- File baru: `lib/night_probe.dart`.
