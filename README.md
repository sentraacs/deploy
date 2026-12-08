# Panduan Instalasi & Deploy SentraACS (`sentraacs/deploy`)

Repo ini berisi script installer, konfigurasi Docker Compose, dan panduan untuk memasang Billing SentraACS di server Linux. Semua layanan berjalan memakai pre-built image dari `ghcr.io/sentraacs/*`, jadi tidak perlu mengompilasi source code di server.

---

## Persiapan Sebelum Mulai

Sebelum menjalankan installer, pastikan server atau perangkat lokal Anda sudah siap:

- Sistem operasi Linux berbasis Debian/Ubuntu yang masih aktif (disarankan Ubuntu 22.04/24.04 LTS atau Debian 12) dengan akses `root` atau `sudo`.
- Koneksi internet yang stabil untuk menarik image Docker dari GitHub Container Registry.
- Spesifikasi hardware sesuai kebutuhan :
  - **STB Armbian / Mini PC RAM 1 GB**: cukup untuk **Mode Ringan** (Billing, Voucher Hotspot, Pelanggan, FreeRADIUS lokal, dan Laporan Keuangan). Saat instalasi, system akan otomatis melakukan pembuatan Swap Memory 2 GB supaya sistem tidak hang kehabisan memory.
  - **VPS / Server RAM minimal 2 GB (disarankan 4 GB)**: cocok untuk **Mode Full** termasuk GenieACS TR-069 (MongoDB), WhatsApp Gateway (WAHA), serta multi server VPN (WireGuard, OpenVPN, atau Accel-PPP SSTP/L2TP).
- Jika memakai mode VPS dengan HTTPS, arahkan DNS A record domain Anda (misalnya `billing.isp-anda.id`) ke IP publik server lebih dulu agar sertifikat SSL Let's Encrypt bisa terbit otomatis saat container pertama kali aktif.
- Jika dipasang di jaringan LAN lokal, berikan IP statis (atau DHCP Static Lease di MikroTik) pada perangkat server supaya alamat RADIUS tidak berubah-ubah.

### Gambaran Arsitektur & Port

Secara bawaan, database dan API inti SentraACS hanya berkomunikasi di dalam jaringan internal Docker dan tidak pernah dibuka langsung ke internet. Hanya port layanan yang memang perlu diakses dari luar saja yang di-bind ke host.

![Arsitektur Jaringan dan Isolasi Port SentraACS](docs/images/01-arsitektur-port.png)

---

## Instalasi Langkah demi Langkah

Masuk ke terminal server lewat SSH, lalu jalankan satu baris perintah ini:

```bash
curl -fsSL https://raw.githubusercontent.com/sentraacs/deploy/main/install.sh | sudo bash
```

Installer akan otomatis menyalin berkas konfigurasi ke `/opt/sentraacs` dan memandu Anda melewati lima tahap.

### Langkah 1/5 — Pemeriksaan Sistem & Hardware

Script akan mengecek versi OS, jumlah core CPU, kapasitas RAM, ruang disk kosong, keberadaan Docker + Compose v2, serta apakah port `80/tcp`, `1812/udp`, `1813/udp`, dan `8080/tcp` sedang dipakai proses lain.

Jika Docker belum terpasang, installer akan merekomendasikan pemasangan otomatis. Bila RAM terdeteksi di bawah 2 GB, installer akan otomatis menyarankan Mode Ringan/lite dan menanyakan apakah ingin dibuatkan `/swapfile` 2 GB.

![Installer Langkah 1 Pemeriksaan Hardware](docs/images/02-wizard-step1-hardware.png)

### Langkah 2/5 — Pilih Mode Deployment & Paket Layanan

Di tahap ini Anda memilih cara server akan diakses:

1. **STB / Mini PC / Server Lokal LAN**: untuk server di jaringan lokal yang hanya diakses lewat IP LAN.
2. **VPS Public + SSL HTTPS**: untuk server ber-IP publik dengan domain. Caddy akan handle urusan SSL secara otomatis.
3. **Server Lokal + Cloudflare Tunnel**: untuk server di rumah/kantor tanpa IP publik yang tetap ingin diakses dari luar lewat domain Cloudflare.
4. **Server Lokal + WireGuard Relay**: untuk meneruskan trafik dari server lokal melalui VPS relay.

Setelah memilih mode jaringan, pilih paket layanan (**Mode Ringan/Lite 1 GB** atau **Mode Full**). Installer juga memeriksa modul kernel untuk WireGuard, OpenVPN, dan Accel-PPP agar layanan VPN yang dipilih benar-benar didukung oleh kernel VPS Anda.

![Installer Langkah 2 Pilih Mode Deployment](docs/images/03-wizard-step2-mode.png)

### Langkah 3/5 & 4/5 — Akun Superadmin & Konfigurasi Jaringan

- Pada **Langkah 3/5**, masukkan nama ISP/usaha (`APP_NAME`), username Superadmin (default `admin`), nama tampilan, dan password login minimal 8 karakter.
- Pada **Langkah 4/5**, tentukan domain (bila mode VPS HTTPS) atau IP LAN, alamat bind FreeRADIUS (`RADIUS_BIND_IP`), RADIUS Secret, serta apakah ingin mengaktifkan layanan tambahan seperti TR-069, WAHA, atau VPN.

### Langkah 5/5 — Eksekusi & Ringkasan Selesai

Installer akan menulis file `/opt/sentraacs/.env`, menarik image terbaru, menjalankan migrasi database PostgreSQL, lalu memasang perintah global `sentra`.

Begitu semua container berstatus sehat (`healthy`), layar akhir menampilkan alamat login dashboard dan dua baris perintah MikroTik yang tinggal Anda salin.

![Installer Langkah 5 Selesai dan Snippet MikroTik](docs/images/04-wizard-step5-selesai.png)

---

## Langkah Pertama Setelah Terpasang

### 1. Hubungkan MikroTik ke FreeRADIUS

Buka Winbox lalu masuk ke menu **New Terminal**, tempel perintah yang muncul di layar akhir instalasi (sesuaikan IP dan secret milik server Anda):

```routeros
/radius add service=hotspot,ppp address=IP_SERVER_SENTRA secret=RADIUS_SECRET_ANDA timeout=3s
/radius incoming set accept=yes port=3799
```

Setelah itu aktifkan autentikasi RADIUS di sisi layanan MikroTik:
- **Hotspot**: buka `IP -> Hotspot -> Server Profiles`, pilih profil aktif, lalu centang `Use RADIUS` di tab **RADIUS**.
- **PPPoE**: buka `PPP -> Secrets -> PPP Authentication & Accounting`, lalu centang `Use RADIUS` dan `Accounting`.

Jika nanti Anda lupa RADIUS Secret atau ingin melihat ulang perintah di atas, jalankan `sudo sentra` lalu pilih menu `(14)`.

### 2. Buka Dashboard Web

Akses alamat yang ditampilkan installer melalui browser (misalnya `https://billing.isp-anda.id` atau `http://10.10.10.2`), lalu login menggunakan username dan password Superadmin yang dibuat pada Langkah 3/5.

![Tampilan Dashboard Web SentraACS](docs/images/06-dashboard-web.png)

Dari dashboard, Anda bisa mulai menambahkan Router/NAS, paket PPPoE atau Voucher Hotspot, pengaturan notifikasi (WhatsApp WAHA, Email SMTP, Telegram Bot, Push FCM), serta mengaktifkan fitur Live Chat CS.

---
## FYI Hal tersebut diatas bisa di skip dan melakukan config manual melalui copy script nas di dalam web billing ##


## Mengelola Server Sehari-hari (`sentra` CLI)

Kalian tidak perlu menghafal perintah `docker compose` yang panjang. Kapan saja ingin cek up atau maintenance server, ketik:

```bash
sudo sentra
```

![Menu Panel Kontrol CLI sentra](docs/images/05-sentra-cli-menu.png)

Menu yang paling sering dipakai dalam operasional harian:

- **`(1)`–`(3)` Restart / Stop / Start**: menyalakan ulang atau menghentikan seluruh container SentraACS dengan aman.
- **`(4)` Update ke versi terbaru**: menarik image terbaru dari registry dan menjalankan ulang aplikasi tanpa menghapus data pelanggan.
- **`(5)`–`(7)` Akun & Akses**: ganti password atau username Superadmin bila lupa, atau buka blokir jika login sempat terkena batas percobaan.
- **`(8)` Lihat log layanan**: memeriksa log error aplikasi, FreeRADIUS, Caddy, atau WAHA secara langsung.
- **`(9)`–`(13)` Jaringan & Layanan**: ubah domain/IP LAN, ubah port web HTTP, ganti RADIUS Secret, pindah mode deployment, atau menyalakan/mematikan modul TR-069, WAHA, dan VPN.
- **`(14)`–`(16)` Info & Perawatan**: lihat ringkasan kredensial & snippet MikroTik, jalankan backup database manual, atau bersihkan cache image Docker lama agar disk tidak penuh.
- **`(99)` Uninstall**: menghapus instalasi SentraACS secara menyeluruh (dilengkapi tawaran backup terakhir dan konfirmasi ketik `HAPUS-SENTRAACS`).

---

## Menjalankan Profil Docker Compose Secara Manual

Jika Anda lebih nyaman mengatur container langsung dari `/opt/sentraacs`, berikut kombinasi profil utamanya:

- **Lokal LAN — Mode Ringan/Lite 1 GB (Billing + Hotspot + FreeRADIUS)**:
  ```bash
  cd /opt/sentraacs
  docker compose --env-file .env --profile local-lan --profile radius up -d
  ```
- **VPS Publik — Mode Full (Billing + FreeRADIUS + TR-069 + WAHA)**:
  ```bash
  cd /opt/sentraacs
  docker compose --env-file .env --profile public-vps --profile radius --profile tr069 --profile waha up -d
  ```
- **Server Lokal di Belakang NAT**: ganti `--profile local-lan` menjadi `--profile local-cloudflare` (Cloudflare Tunnel) atau `--profile local-relay` (WireGuard Relay).

---

## Catatan Keamanan & Troubleshooting Singkat

- **Port database tertutup**: PostgreSQL (`5432`), MongoDB (`27017`), GenieACS NBI (`7557`), WAHA (`3000`), dan API aplikasi (`8080`) tidak pernah diekspos ke host.
- **Port 80/443 bentrok saat instalasi**: hentikan web server lama seperti `nginx` atau `apache2` (`sudo systemctl disable --now nginx`), atau ubah port web lewat menu `(10)` pada `sudo sentra`.
- **Firewall (UFW / Cloud Firewall)**: jika UFW aktif, buka port `80/tcp`, `443/tcp` (bila HTTPS), serta `1812/udp` dan `1813/udp` (sebaiknya dibatasi hanya dari IP MikroTik/subnet VPN Anda). Untuk TR-069, buka `7547/tcp` hanya untuk subnet ONT/management.
- **SSL belum terbit pada mode VPS**: pastikan DNS A record domain sudah mengarah ke IP VPS dan proxy orange-cloud Cloudflare dimatikan sementara saat penerbitan pertama, lalu cek log Caddy lewat menu `(8)` di `sudo sentra`.


## NB. Kalau bingung / butuh bantuan instalasi bisa gunakan fitur LiveChat pada https://xbill.my.id terhubung langsung dengan saya