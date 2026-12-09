[README.md](https://github.com/user-attachments/files/36094896/README.md)
# Watermark Foto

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
Tap thumbnail untuk melihat pratinjau tiap foto. Tombol "Simpan semua" memproses satu per satu dan menyimpan ke album "Watermark Foto".

## Lihat galeri & bagikan
- **Lihat galeri**: membuka aplikasi galeri HP.
- **Bagikan**: membuat hasil watermark (semua foto yang dipilih) lalu membuka menu bagikan HP (WhatsApp, Telegram, email, dll.). Foto tidak otomatis masuk galeri kecuali Anda menekan Simpan.

## Pembaruan v1.7
- **Judul bisa disimpan**: ubah judul (mis. PATROLI), tekan **Simpan judul**. Saat aplikasi dibuka lagi, judul tetap PATROLI. Pilihan chip, teks pojok, dan logo juga ikut diingat.
- **Banyak foto lebih stabil**: foto diproses satu per satu tanpa lewat layar, hasil dikecilkan otomatis (maks 2560 px) agar memori HP aman. Bila ada satu foto gagal, foto lain tetap tersimpan dan jumlah yang gagal ditampilkan.
- **Watermark konsisten ala Timemark**: ukuran mengikuti sisi terpendek foto dan lebar kotak dibatasi, sehingga potret dan lanskap sama besar. Jarak dari bawah dibuat lebih tinggi untuk potret.
- Hasil disimpan sebagai JPEG (lebih kecil dari PNG).

## Pembaruan v1.8 - Kamera dalam aplikasi
Tombol **Buka kamera** di layar utama. Foto langsung diberi watermark dan disimpan ke album "Watermark Foto".
- **Centang Watermark**: nyalakan/matikan watermark per jepretan. Tombol **Edit** membuka panel yang sama dengan layar utama (judul, jam manual, alamat, logo, chip tampil/sembunyi); pratinjau berubah langsung.
- **Timer**: mati / 3 / 5 / 10 detik, ada angka hitung mundur (tekan tombol merah untuk batal).
- **Flash**: mati / auto / nyala / senter (kamera depan: flash layar).
- **Mode malam**: eksposur kamera dinaikkan + foto dicerahkan & dikurangi noise setelah jepret. Tahan HP stabil.
- **Perbaiki**: auto-levels, kontras, saturasi, penajaman halus (bisa dimatikan).
- **Resolusi**: maksimal / tinggi. Zoom cubit, ketuk layar untuk fokus, ganti kamera depan/belakang.
- Foto diproses di latar belakang, jadi bisa langsung jepret lagi. Hasil bisa dilihat lewat thumbnail.
- **Kamera bawaan HP**: memakai aplikasi kamera bawaan (HDR/malam pabrikan) lalu diberi watermark - pilihan terbaik bila ingin kualitas semaksimal kamera HP.
- **Kamera depan (absen)**: tombol khusus di layar utama membuka kamera depan langsung. Di kamera, tombol **Cermin** menentukan hasil selfie dicerminkan seperti pratinjau atau tidak; teks watermark tidak pernah terbalik. Flash di kamera depan memakai layar putih.
