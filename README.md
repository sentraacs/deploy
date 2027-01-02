# Panduan Instalasi & Deploy SentraACS (`sentraacs/deploy`)

Repo ini berisi script installer, konfigurasi Docker Compose, manifest rilis (`v1.3.13`), dan dokumentasi pemasangan SentraACS di server Linux. Seluruh layanan memakai pre-built image dari `ghcr.io/sentraacs/*`, jadi Anda tidak perlu mengompilasi source code di server.

Untuk panduan lengkap dari server kosong hingga siap operasional (Cloudflare DNS, VPN MikroTik, RustACS, Remote Web UI ONT, Payment Gateway, Captive Portal, dan WhatsApp), buka [Panduan Instalasi & Konfigurasi Lengkap](docs/PANDUAN_INSTALASI.md).

---

## Persiapan Sebelum Mulai

Siapkan beberapa hal ini sebelum menjalankan installer:

- **Sistem operasi Linux** dengan akses `root` atau `sudo` (disarankan Ubuntu 22.04/24.04 LTS atau Debian 12).
- **Koneksi internet keluar** yang stabil untuk mengunduh image Docker dan pembaruan rilis.
- **Spesifikasi hardware sesuai modul yang diaktifkan**:
  - **STB Armbian / Mini PC RAM 1 GB (Mode Ringan)**: menjalankan Billing, Voucher Hotspot, Pelanggan, FreeRADIUS lokal, dan Laporan Keuangan. Installer menawarkan pembuatan `/swapfile` 2 GB otomatis agar sistem tidak kehabisan memori.
  - **VPS / Server RAM minimal 2 GB, disarankan 4 GB (Mode Full)**: menjalankan seluruh modul Mode Ringan ditambah **RustACS TR-069** (berbasis SQLite, ringan tanpa basis data tambahan yang berat), WhatsApp Gateway (WAHA), serta server VPN pilihan (WireGuard, OpenVPN, atau Accel-PPP SSTP/L2TP).
- **DNS Cloudflare (untuk mode VPS HTTPS)**:
  - Buat **A record** untuk alamat panel (contoh: `billing.isp-anda.id`) yang mengarah ke IP publik VPS.
  - Buat **1 Wildcard A record `*`** berstatus **DNS Only (Awan Abu)** ke IP publik VPS yang sama. Satu record ini menangani subdomain NBI (`nbi.isp-anda.id`) dan Remote Web UI ONT (`r-<token>.isp-anda.id`) sekaligus.
- **IP statis lokal (untuk mode LAN)**: atur IP statis atau DHCP Static Lease di MikroTik agar alamat server RADIUS tidak berubah.

### Arsitektur Jaringan & Isolasi Port

Database PostgreSQL, API inti, engine RustACS NBI, dan WAHA berjalan di jaringan internal Docker dan tidak pernah dibuka ke internet publik. Hanya port akses web, RADIUS, dan VPN yang dipilih saja yang di-bind ke host.

![Arsitektur Jaringan dan Isolasi Port SentraACS](docs/images/01-arsitektur-port.png)

| Layanan / Protokol | Port | Akses | Keterangan |
| --- | --- | --- | --- |
| Caddy Web & SSL | `80/tcp`, `443/tcp`, `443/udp` | Publik (VPS) / LAN | Dashboard, portal pelanggan, captive portal QRIS |
| NBI Gateway HTTPS | `8758/tcp` | Publik (opsional) | Akses API NBI RustACS via HTTPS (`nbi.<domain>`) |
| FreeRADIUS | `1812/udp`, `1813/udp`, `3799/udp` | Router NAS / VPN | Auth PPPoE/Hotspot, Accounting, dan CoA Disconnect |
| Accel-PPP (VPN) | `8443/tcp`, `1701/udp` | Opsional (Profile) | SSTP dan L2TP untuk RouterOS v6/v7 |
| OpenVPN (VPN) | `1194/tcp` | Opsional (Profile) | OpenVPN auto-init untuk RouterOS v6/v7 |
| WireGuard (VPN) | `51820/udp` | Opsional (Profile) | WireGuard untuk RouterOS v7 |
| CWMP & Remote LAN | `7547/tcp`, `18900-18909/tcp` | Khusus mode lokal LAN | Inform ONT dan proxy Remote Web UI di jaringan lokal |
| PostgreSQL 16 | `5432` | Internal Docker | Schema `public` dan `radius` (tertutup dari luar) |
| RustACS NBI / App / WAHA | `7557`, `8080`, `3000` | Internal Docker | Komunikasi antar container (tertutup dari luar) |

---

## Instalasi 1 Baris (5 Langkah)

Masuk ke server melalui SSH, lalu jalankan perintah ini:

```bash
curl -fsSL https://raw.githubusercontent.com/sentraacs/deploy/main/install.sh | sudo bash
```

Installer menyalin seluruh konfigurasi ke `/opt/sentraacs`, menjalankan penyesuaian memori otomatis (`auto-tune.sh`), memasang `snmpd`, memuat modul kernel `ppp_generic` dan `ppp_async` untuk VPN, serta memandu Anda melewati lima tahap.

### Langkah 1/5: Pemeriksaan Sistem & Deteksi Hardware

Script memeriksa OS, arsitektur prosesor (`x86_64` atau `ARM`), CPU, RAM, Swap, ruang disk, keberadaan Docker Engine + Compose v2, status port `80/tcp`, `1812/udp`, `1813/udp`, `8080/tcp`, dan kondisi jaringan host (VPS IP Dedicated, Cloud VPC/1:1 NAT, VPS NAT terbatas, atau Perangkat Lokal LAN). Jika RAM di bawah 2 GB, installer menyarankan Mode Ringan beserta pembuatan swap 2 GB.

![Installer Langkah 1 Pemeriksaan Hardware](docs/images/02-wizard-step1-hardware.png)

### Langkah 2/5: Pilih Mode Deployment & Paket Layanan

Pilih mode sesuai hasil deteksi jaringan:

1. **Perangkat Lokal LAN**: untuk STB, Mini PC, atau VM lokal (bukan VPS cloud).
2. **VPS IP Dedicated + Domain HTTPS**: untuk VPS ber-IP publik dedicated termasuk cloud 1:1 NAT (AWS, GCP, Alibaba, Tencent) dengan SSL otomatis dari Caddy.
3. **Cloudflare Tunnel**: untuk server lokal atau VPS NAT dengan jatah port terbatas.
4. **Perangkat Lokal + WireGuard Relay**: untuk meneruskan trafik dari server lokal melalui VPS relay.

Setelah itu pilih paket **Mode Full** (Billing + FreeRADIUS + TR-069 RustACS + WAHA) atau **Mode Ringan** (Billing + Voucher Hotspot + FreeRADIUS).

![Installer Langkah 2 Pilih Mode Deployment](docs/images/03-wizard-step2-mode.png)

### Langkah 3/5 & 4/5: Kredensial Otomatis, Jaringan & Firewall

- **Langkah 3/5**: installer membuat akun Superadmin awal (`admin`) dengan password acak 14 karakter serta seluruh secret `.env` unik (`chmod 600`). Saat instalasi ulang dengan volume database lama, password role PostgreSQL otomatis disinkronkan dengan `.env`.
- **Langkah 4/5**: masukkan domain aplikasi (untuk mode VPS HTTPS) atau konfirmasi IP LAN. Pada mode VPS HTTPS, installer menyiapkan `NBI_DOMAIN=nbi.<root>` dan `REMOTE_PROXY_DOMAIN=<root>` untuk skema 1 Wildcard DNS `*`. Bila UFW diaktifkan, installer otomatis mendeteksi port SSH custom yang sedang aktif agar akses SSH Anda tidak terkunci.

### Langkah 5/5: Eksekusi & Ringkasan Selesai

Installer menarik pre-built image, menyiapkan database PostgreSQL, menjalankan container, menunggu API sehat (`/api/v1/health`), dan memasang perintah global `sentra`. Setelah selesai, layar akhir menampilkan URL login beserta username dan password acak.

![Installer Langkah 5 Selesai](docs/images/04-wizard-step5-selesai.png)

---

## Langkah Awal Sampai Siap Operasional

1. **Login Dashboard & Aktivasi Lisensi di Portal XBill**: buka URL dashboard yang tampil di akhir instalasi, masuk dengan kredensial `admin` dari installer, lalu buka **Pengaturan Sistem > Lisensi & Update**. Lakukan pendaftaran dan aktivasi lisensi melalui portal [https://xbill.my.id](https://xbill.my.id).
2. **Identitas ISP, Cabang/POP & Kebijakan Billing**: unggah logo dan nama usaha di **Pengaturan Sistem > Umum & Akses** (otomatis dipakai di dashboard, invoice, halaman isolir, dan captive portal). Tambahkan POP di **Cabang / POP**, lalu pilih siklus tagihan di **Pengaturan Sistem > Billing & Pembayaran** (Prabayar Renewable 30 hari atau Pascabayar Fixed, termasuk batas auto-nonaktif akun menunggak).
3. **VPN Server & Router NAS MikroTik**: aktifkan WireGuard, OpenVPN, atau Accel-PPP (SSTP/L2TP) lewat **Pengaturan Sistem > Server & Backup** atau `sudo sentra` menu `(8)`. Tambahkan router di **Router & NAS**, lalu salin **Script MikroTik** ke Terminal Winbox.
4. **ACS Engine RustACS & Remote Web UI Wildcard**: buka **Pengaturan Sistem > Server & Backup > ACS Engine**, masukkan Cloudflare API Token (izin `Zone:DNS:Edit` dan `Zone:Zone:Read`), lalu klik tombol buat record otomatis bila `*` Awan Abu belum tersedia. Aktifkan Gateway NBI dan Remote Web UI ONT.
5. **Paket, Pelanggan, Payment Gateway, Captive Portal & Notifikasi**: buat paket PPPoE/Hotspot, hubungkan Payment Gateway di **Pengaturan Sistem > Billing & Pembayaran > Payment Gateway** (mendukung indikator QR e-Voucher per vendor), pilih 1 dari 4 desain di **Hotspot & Voucher > Captive Portal** beserta 4 gaya cetak voucher, dan tautkan WhatsApp WAHA di **Pengaturan Sistem > Integrasi & Layanan**.

![Tampilan Dashboard Web SentraACS](docs/images/06-dashboard-web.png)

Rincian setiap langkah beserta panduan Cloudflare API Token, tabel port Cloud Firewall, dan contoh pengaturan ada di [docs/PANDUAN_INSTALASI.md](docs/PANDUAN_INSTALASI.md).

---

## Mengelola Server (`sudo sentra`)

Untuk perawatan harian tanpa menghafal perintah panjang Docker Compose, jalankan:

```bash
sudo sentra
```

![Menu Panel Kontrol CLI sentra](docs/images/05-sentra-cli-menu.png)

Daftar menu yang tersedia di `sentra-cli.sh`:

- **`(1)` Restart semua layanan**: menyalakan ulang seluruh container SentraACS.
- **`(2)` Stop semua layanan**: menghentikan sementara stack container.
- **`(3)` Start semua layanan**: menjalankan kembali layanan yang berhenti.
- **`(4)` Update ke versi terbaru**: menarik konfigurasi deploy dan image terbaru (`sentraacs-app`, `rustacs`, `freeradius`) tanpa menghapus data pelanggan.
- **`(5)` Reset password Superadmin**: mengganti password Superadmin dan membuka kunci batas percobaan login.
- **`(6)` Ganti username Superadmin**: memperbarui username akun Superadmin di database dan `.env`.
- **`(7)` Domain, Mode & Port Web**: mengubah domain, IP bind RADIUS, mode deployment, atau port HTTP Web.
- **`(8)` Layanan Opsional (TR069/WA/VPN)**: mengaktifkan atau mematikan RustACS TR-069, WAHA, WireGuard, OpenVPN, dan Accel-PPP (SSTP/L2TP), sekaligus memperbarui aturan port UFW bila aktif.
- **`(9)` Info Akses & Log Layanan**: menampilkan ringkasan akses/MikroTik dan 50 baris log terakhir per container.
- **`(10)` Backup DB & Cache Docker**: membuat cadangan database PostgreSQL dan membersihkan cache image Docker lama.
- **`(99)` Uninstall SentraACS (Hapus)**: menghapus instalasi dengan opsi backup akhir dan konfirmasi ketik `HAPUS-SENTRAACS`.
- **`(0)` Keluar**: menutup menu CLI.

---

## Menjalankan Profil Docker Compose Secara Manual

Jika ingin mengelola container langsung dari `/opt/sentraacs`, gunakan kombinasi profil sesuai kebutuhan:

- **Lokal LAN (Mode Ringan 1 GB: Billing + Hotspot + FreeRADIUS)**:
  ```bash
  cd /opt/sentraacs
  docker compose --env-file .env --profile local-lan --profile radius up -d
  ```
- **VPS Publik (Mode Full: Billing + FreeRADIUS + RustACS + WAHA)**:
  ```bash
  cd /opt/sentraacs
  docker compose --env-file .env --profile public-vps --profile radius --profile tr069 --profile waha up -d
  ```
- **Tambahkan Engine VPN opsional**: tambahkan salah satu atau lebih dari `--profile vpn-wireguard`, `--profile vpn-openvpn`, `--profile vpn-accel`.
- **Server lokal di balik NAT**: ganti `--profile local-lan` menjadi `--profile local-cloudflare` atau `--profile local-relay`.

---

## Keamanan & Troubleshooting Singkat

- **Database dan API internal tertutup**: PostgreSQL (`5432`), RustACS NBI (`7557`), WAHA (`3000`), API inti (`8080`), dan Docker Socket Proxy (`2375`) tidak pernah diekspos ke host.
- **Port 80/443 bentrok**: hentikan web server lama seperti `nginx` atau `apache2` (`sudo systemctl disable --now nginx`), atau ubah port HTTP lewat `sudo sentra` menu `(7)` opsi `3`.
- **Redirect loop Cloudflare**: untuk domain panel yang memakai proxy awan oranye Cloudflare, wajib set **SSL/TLS** ke **Full (Strict)**. Untuk record wildcard `*`, wajib set ke **DNS Only (Awan Abu)**.
- **VPN SSTP/L2TP atau RADIUS tidak tersambung di VPS Cloud**: pastikan port `1812/udp`, `1813/udp`, `3799/udp`, `8443/tcp`, `1701/udp`, `1194/tcp`, `51820/udp`, dan `8758/tcp` (opsional NBI) juga dibuka di Security Group/Firewall panel penyedia VPS.
- **Lupa password Superadmin**: jalankan `sudo sentra` lalu pilih menu `(5)`.
- **Bentrok subnet VPN NAS dan Docker**: seluruh jaringan internal Docker memakai blok `172.29.20.0/22` (dan pool isolir memakai `172.31.0.0/16`). Hindari memasukkan subnet yang beririsan dengan kedua blok tersebut pada routed subnet NAS.

---

NB. Kalau bingung / butuh bantuan instalasi bisa gunakan fitur LiveChat pada https://xbill.my.id.
