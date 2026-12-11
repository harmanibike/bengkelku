# Bike POS Server–Client: Rencana STB

Dokumen ini mencatat urutan implementasi Server–Client dengan STB Android sebagai Server utama. Dokumen ini bukan bukti bahwa fitur jaringan sudah siap digunakan.

## Target perangkat

- Server utama: STB MXQ Pro / ATB-01, Android 10, RAM 2 GB, penyimpanan bersama 32 GB.
- Layar kasir: monitor HDMI, mouse, dan keyboard.
- Perangkat tambahan: HP Android sebagai Client dan calon pemindai barcode.
- Jaringan: Wi-Fi/LAN lokal; operasi POS lokal tidak boleh bergantung pada internet.

## Kondisi kode yang telah diperiksa

Pada branch `main`, commit `04e245ffe4d5b2569c062ba4e30c14d316c89c9a`:

- `LocalApiServer` menyediakan health-check, server-info read-only, pairing, dan pemeriksaan identitas perangkat.
- API menyediakan `startSecure()` untuk TLS, tetapi juga masih memiliki `start()` tanpa TLS. Pairing dan endpoint identitas menolak koneksi yang tidak TLS.
- `ClientConnectionService` menggunakan TLS dengan verifikasi nama DNS internal dan pin sertifikat; pemeriksaan HTTP lama dinonaktifkan.
- Repository pairing menyimpan hash kode dan token, menerapkan kode sekali pakai, serta menyediakan pencabutan perangkat.
- Rate limiter pairing persisten tersedia.
- Mode aplikasi selain Local masih ditolak oleh `DeviceModeRepository`.
- Jalur transaksi/sinkronisasi antarperangkat belum boleh dianggap tersedia.
- Workflow APK pada commit tersebut selesai sukses (run `46262105511`); artifact `Bike-POS` dibuat. Ini hanya bukti build/tes otomatis pada commit itu, bukan bukti uji STB fisik.


## Hasil audit lifecycle Server (kode `main` pada commit di atas)

File yang diperiksa: `bengkelku_server_service.dart`, `local_api_server.dart`, `server_tls_identity_repository.dart`, `device_mode_repository.dart`, `device_mode_page.dart`, dan `client_connection_service.dart`.

### Yang sudah tersedia

- Listener HTTPS dijalankan dari Android foreground service, bukan dari lifecycle halaman pengaturan.
- Konfigurasi foreground task menggunakan `stopWithTask: false`, `allowWakeLock: true`, dan `allowWifiLock: true`; auto-start saat boot sengaja dimatikan.
- Start/stop di service diserialisasi agar ketukan cepat tidak menjalankan dua lifecycle bersamaan.
- Identitas TLS dimuat/dibuat pada main isolate dan disimpan melalui secure storage; private key hanya dikirim melalui kanal in-memory antarisolate untuk konfigurasi listener.
- Listener dihentikan pada `onDestroy`, antrean bridge yang menunggu diselesaikan dengan error, dan kegagalan startup tidak melakukan fallback ke HTTP.
- Bridge membatasi operasi yang diizinkan, jumlah permintaan bersamaan, serta waktu tunggu respons.
- Halaman pengaturan tidak menghentikan server ketika halaman ditutup.

### Temuan yang perlu ditindaklanjuti

1. Belum ditemukan tes otomatis khusus untuk `BengkelKuServerService` / siklus Android foreground service. Tes `LocalApiServer` menguji listener, tetapi bukan perilaku service Android, notifikasi, Doze, atau proses yang dibunuh sistem.
2. Status UI saat ini membaca apakah foreground service berjalan. Untuk kesiapan operasional, perlu health-check lokal dari service/endpoint dan status terpisah: service aktif, listener HTTPS siap, serta alamat jaringan tersedia.
3. Pesan pada UI pairing masih menyebut pertukaran kode jaringan belum aktif, padahal endpoint HTTPS pairing dan bridge `pair_device` sudah ada. UI Client end-to-end untuk discovery, pairing, penyimpanan identitas sertifikat, dan autentikasi belum tampak lengkap.
4. Workflow Android saat ini menyetel `android:usesCleartextTraffic="true"` secara global. Jalur Client yang diperiksa memakai TLS dan menolak fallback HTTP; izin cleartext global perlu dihapus atau dibatasi setelah semua pemakaian HTTP lain diaudit.
5. Opsi `allowWifiLock` dan `allowWakeLock` membantu menjaga service, tetapi tidak menjamin router Wi-Fi tetap aktif, perangkat tidak di-reboot, atau firmware STB tidak membunuh service. Perlu uji nyata pada ATB-01.
6. `onDestroy` menghentikan listener. Ini aman untuk cleanup, tetapi berarti bila Android/firmware menghentikan service, server offline sampai Admin menyalakannya kembali; UI perlu mendeteksi dan memberi pesan yang jelas.

### Perubahan keamanan yang masih menunggu pemeriksaan

- PR #29 (`security: require HTTPS for Server metadata`) menambahkan penolakan HTTP plaintext pada `GET /api/v1/server-info` dengan status 426 dan regression test yang memastikan bridge tidak dipanggil.
- PR tersebut masih draft dan belum digabung ke `main`; perilaku ini belum tersedia pada APK produksi.
- Pemeriksaan GitHub Actions untuk commit awal PR #29 dibatalkan saat penyiapan Flutter. Langkah format, analyze, dan test belum berjalan sampai selesai. Commit perapian test berikutnya belum memiliki hasil check yang terkonfirmasi.
- Karena itu, perubahan HTTPS tersebut belum boleh dianggap lulus CI atau siap dipasang pada STB. Jalankan ulang format, analyze, dan test sebelum merge.

### Langkah kode berikutnya

- Tambahkan status health-check HTTPS yang membedakan service hidup dari listener siap.
- Tambahkan tes terisolasi untuk serialisasi lifecycle, timeout startup, kegagalan startup, dan cleanup bridge.
- Lengkapi alur Client pairing TLS end-to-end sebelum mengubah mode aplikasi.
- Audit dan persempit cleartext global; jangan mengaktifkan transaksi jaringan pada tahap ini.
- Jalankan uji perangkat fisik: layar mati, aplikasi di-background, Wi-Fi putus/sambung, STB idle, dan reboot.


## Tahap implementasi

### Tahap 1 — Stabilitas Server di Android STB

1. Telusuri seluruh pemanggil `LocalApiServer.start/startSecure/stop`, pengelola sertifikat, dan bridge foreground service.
2. Pastikan hanya satu lifecycle server yang aktif; start/stop, layar mati, aplikasi berpindah latar, Wi-Fi terputus, dan STB restart harus ditangani.
3. Pastikan private key TLS dibuat/disimpan dengan aman pada perangkat Server dan tidak pernah dikirim ke Client.
4. Jangan auto-start atau membuka jaringan sebelum Admin mengaktifkan Server secara eksplisit.
5. Tambahkan tes lifecycle, kegagalan bind, sertifikat hilang/kedaluwarsa, dan pemulihan setelah service dihentikan.

Kriteria lulus: Server dapat dinyalakan/dimatikan dari UI Admin, tetap hidup saat layar kasir digunakan, dan pulih dengan aman setelah gangguan jaringan. Harus diuji di STB fisik.

### Tahap 2 — Pairing dan identitas Client

1. Admin membuat kode pairing sekali pakai dan masa berlaku terbatas.
2. Client memasukkan kode atau memindai QR yang memuat data pairing non-rahasia.
3. Pertukaran pairing hanya melalui TLS dengan verifikasi identitas sertifikat Server.
4. Token Client disimpan pada penyimpanan aman perangkat; token mentah hanya ditampilkan/diberikan sekali.
5. Admin dapat melihat perangkat yang terhubung dan mencabut aksesnya.
6. Uji kode kedaluwarsa, kode dipakai dua kali, rate limit, token salah, token dicabut, serta pergantian alamat IP.

Kriteria lulus: Client yang belum dipasangkan atau sudah dicabut tidak dapat mengakses endpoint terlindungi.

### Tahap 3 — Client read-only

1. Client dapat menguji koneksi, membaca versi API, nama Server, dan status perangkat.
2. Tampilkan status tersambung/terputus dan waktu terakhir tersambung.
3. Belum ada operasi tulis data produk, stok, pelanggan, atau transaksi pada tahap ini.

Kriteria lulus: koneksi dapat pulih setelah Wi-Fi putus tanpa membuat data lokal berubah atau hilang.

### Tahap 4 — Sinkronisasi master data

Setelah kontrak API, autentikasi, otorisasi, validasi input, idempotensi, audit log, dan strategi konflik disetujui:
1. Mulai dari data master produk/kategori.
2. Lanjutkan pelanggan dan stok dengan aturan sumber data yang jelas.
3. Terapkan antrean sinkronisasi, retry terbatas, dan penanganan duplikasi.
4. Uji dua perangkat bersamaan, jaringan putus di tengah sinkronisasi, dan pemulihan setelah aplikasi ditutup.

### Tahap 5 — Transaksi dan pembayaran

Jangan dibuka sebelum tahap keamanan dan sinkronisasi master data lulus. Setiap operasi transaksi harus memiliki ID idempotensi, validasi otorisasi di sisi Server, pencatatan audit, serta aturan rollback/konflik. POS Local harus tetap dapat beroperasi tanpa Server atau internet.

### Tahap 6 — HP sebagai scanner barcode

Setelah Client stabil, tambahkan pemindai kamera pada HP. Hasil barcode dikirim sebagai input pencarian/scan yang tervalidasi; jangan membuat transaksi otomatis tanpa konfirmasi kasir. Sediakan fallback input barcode manual.

## Batasan keamanan yang wajib dipertahankan

- Jangan mengirim kode pairing, token, atau data transaksi melalui HTTP biasa.
- Jangan menganggap Wi-Fi lokal sebagai batas keamanan.
- Jangan mengirim private key atau token mentah ke log, QR yang dapat dibagikan, atau laporan.
- Jangan mengaktifkan endpoint transaksi hanya karena health-check dan pairing berhasil.
- Pertimbangkan izin cleartext global pada workflow Android: hapus/persempit setelah seluruh jalur HTTP lama dan kebutuhan kompatibilitas diperiksa, bukan dengan perubahan manifest yang memutus koneksi tanpa pengujian.
- Hak akses Admin/Kasir/Mekanik wajib diperiksa di lapisan data/API, bukan hanya UI.

## Rencana uji perangkat STB

- Instal APK dan verifikasi versi/arsitektur Android.
- Jalankan Server selama sesi kasir panjang dengan layar monitor aktif.
- Uji RAM rendah, aplikasi masuk latar, layar mati, Wi-Fi mati/menyala, dan STB restart.
- Uji Client HP pada jaringan Wi-Fi yang sama dan jaringan berbeda.
- Uji pairing, revoke, pemulihan koneksi, dan pembacaan data read-only.
- Catat crash log dan konsumsi RAM sebelum mengaktifkan sinkronisasi tulis.

## Status

- [x] Audit awal file server, client connection, pairing, rate limiter, dan workflow APK.
- [x] Verifikasi satu run CI sukses pada commit yang dicatat di atas.
- [x] Audit lifecycle Server dan integrasi foreground service (temuan di atas; uji perangkat masih terbuka).
- [x] Audit awal pembuatan/penyimpanan sertifikat TLS pada Android (uji pada STB masih terbuka).
- [ ] Tes Server dan pairing pada STB fisik.
- [ ] Tambahkan tes khusus lifecycle foreground service dan status health-check.
- [ ] Implementasi Client read-only dan tes lintas perangkat.
- [ ] Implementasi sinkronisasi master data.
- [ ] Implementasi transaksi setelah gerbang keamanan lulus.
- [ ] Integrasi HP sebagai scanner Client.

