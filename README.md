<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/ikon-gelap.png">
  <img src="docs/ikon.png" width="96" alt="Ikon NetMeter">
</picture>

# NetMeter

App menu bar macOS untuk memantau kecepatan internet dan pemakaian data per WiFi. Ditulis dengan Swift (AppKit dan SwiftUI), tanpa dependensi luar.

<p>
  <img src="docs/hari-ini.png" width="24%" alt="Pemakaian hari ini per jaringan">
  <img src="docs/bulan-ini.png" width="24%" alt="Pemakaian bulan ini">
  <img src="docs/tes-speed.png" width="24%" alt="Tes speed dengan speedometer">
  <img src="docs/hasil-tes.png" width="24%" alt="Hasil tes speed">
</p>

<sub>Angka dan nama WiFi di gambar hanya contoh.</sub>

## Fitur

- Kecepatan live di menu bar: satu angka dengan panah ↓ atau ↑, mengikuti arah yang sedang dominan.
- Pemakaian per hari, per bulan, dan total, dirinci per jaringan WiFi.
- Tes speed dengan speedometer, hasil dalam Mbps atau MB/s.
- Tampilan Liquid Glass.

## Pasang

Butuh macOS 26 atau lebih baru.

1. Unduh `NetMeter-*.zip` dari [halaman rilis](https://github.com/ryan-prayoga/NetMeter/releases/latest), buka, lalu pindahkan **NetMeter** ke folder Applications.
2. App ini belum dinotarisasi Apple, jadi macOS memblokirnya saat pertama dibuka. Buka sekali, lalu masuk ke **System Settings > Privacy & Security** dan klik **Open Anyway**.
3. Izinkan akses Lokasi supaya nama WiFi terbaca.

Setelah memasang versi baru, macOS bisa meminta izin Lokasi lagi.

## Build sendiri

Butuh Xcode dengan SDK macOS 26 atau lebih baru.

```bash
sh build.sh
mkdir -p ~/Applications
cp -R build/NetMeter.app ~/Applications/
open ~/Applications/NetMeter.app
```

`build.sh` memakai sertifikat "Apple Development" kalau ada di Keychain. Kalau tidak ada, app ditandatangani ad-hoc dan izin Lokasi perlu diberikan lagi setiap habis build ulang.

Untuk membuat zip yang bisa dibagikan: `sh build.sh release`.

## Izin Lokasi

macOS hanya memberikan nama WiFi ke app yang punya izin Lokasi. Tanpa izin itu, pemakaian tetap dihitung tapi masuk ke "WiFi (tanpa nama)".

## Data

- Riwayat pemakaian disimpan lokal di `~/Library/Application Support/NetMeter/usage.json`.
- App hanya memakai internet saat tes speed dijalankan, lewat `networkQuality` bawaan macOS.
- Yang dihitung adalah semua trafik di interface jaringan `en*`, termasuk trafik lokal di WiFi yang sama. Trafik selain WiFi masuk ke "Ethernet/USB".

## Tes

```bash
./build/NetMeter.app/Contents/MacOS/NetMeter --selftest
```

## Lisensi

[MIT](LICENSE)
