# Panduan Instalasi & Konfigurasi Lengkap SentraACS

Panduan ini menjelaskan seluruh urutan pemasangan SentraACS (`v1.3.13`) dari server Linux kosong sampai layanan PPPoE, Hotspot QRIS, TR-069 RustACS, Remote Web UI ONT, billing otomatis, dan notifikasi WhatsApp berjalan penuh.

Untuk ringkasan cepat dan daftar profil Docker Compose, lihat [README.md](../README.md).

---

## 1. Persiapan Server & Firewall Cloud

Pilih spesifikasi perangkat sesuai modul yang akan dijalankan:

| Kebutuhan | Spesifikasi Minimum | Rekomendasi Produksi | Modul Aktif |
| --- | --- | --- | --- |
| STB / Mini PC (Mode Ringan) | RAM 1 GB + Swap 2 GB, Disk 10 GB | RAM 2 GB, SSD 20 GB | Billing, Hotspot Voucher, FreeRADIUS, Laporan Keuangan |
| VPS / Server (Mode Full) | 2 vCPU, RAM 2 GB, Disk 20 GB | 2-4 vCPU, RAM 4 GB, SSD 40 GB | Seluruh Mode Ringan + RustACS TR-069 (SQLite) + WAHA + VPN |

Sistem operasi yang didukung: Ubuntu 22.04/24.04 LTS, Debian 12, atau turunan Debian yang memakai `systemd` dan akses `root`/`sudo`.

Jika memakai VPS Cloud (AWS, GCP, Alibaba, Tencent, DigitalOcean, Vultr, atau ISP lokal dengan firewall eksternal), buka port berikut pada **Security Group / Cloud Firewall**:

| Protokol | Port | Fungsi | Wajib / Opsional |
| --- | --- | --- | --- |
| TCP | `80`, `443` | Web Dashboard, Portal Pelanggan, SSL Caddy | Wajib (mode VPS HTTPS) |
| UDP | `443` | HTTP/3 QUIC Caddy | Disarankan |
| TCP | `8758` | NBI Gateway HTTPS (`nbi.<domain>`) | Opsional (jika NBI dipakai dari luar) |
| UDP | `1812`, `1813`, `3799` | FreeRADIUS Auth, Accounting, dan CoA Disconnect | Wajib (jika NAS lewat IP publik) |
| TCP | `8443` | Accel-PPP SSTP VPN | Jika mengaktifkan SSTP |
| UDP | `1701` | Accel-PPP L2TP VPN | Jika mengaktifkan L2TP |
| TCP | `1194` | OpenVPN | Jika mengaktifkan OpenVPN |
| UDP | `51820` | WireGuard | Jika mengaktifkan WireGuard |
| TCP | `7547`, `18900-18909` | CWMP ONT & Remote Web UI | Khusus mode lokal LAN |

Jangan pernah membuka port internal `5432` (PostgreSQL), `7557` (RustACS NBI internal), `3000` (WAHA), `8080` (API aplikasi), atau `2375` (Docker Proxy) ke internet.

---

## 2. Pengaturan DNS Cloudflare (Panel + 1 Wildcard `*`)

Pada mode **VPS IP Dedicated + Domain HTTPS**, Anda hanya membutuhkan dua DNS record di Cloudflare yang mengarah ke IP publik VPS:

| Tipe | Nama (Name) | Konten (IPv4) | Proxy Status | Fungsi |
| --- | --- | --- | --- | --- |
| `A` | `billing` (sesuai pilihan) | IP Publik VPS | DNS Only (Awan Abu) atau Proxied (Full Strict) | Dashboard Admin, Portal Bayar, Isolir |
| `A` | `*` | IP Publik VPS | **DNS Only (Awan Abu)** | 1 Wildcard untuk `nbi.<domain>` dan `r-<token>.<domain>` |

Catatan penting:
- Jika record panel (`billing`) memakai proxy **Awan Oranye**, wajib buka menu **SSL/TLS > Overview** di Cloudflare lalu ubah ke **Full (Strict)** agar tidak terjadi redirect loop.
- Record Wildcard `*` **wajib Awan Abu (DNS Only)**. Caddy menerbitkan satu sertifikat wildcard `*.<domain>` via DNS-01 Cloudflare sehingga pembukaan Remote Web UI ONT berjalan instan tanpa menabrak batas 50 sertifikat/minggu Let's Encrypt.

### Cara Membuat Cloudflare API Token (5 Langkah)

Token ini dipakai oleh Caddy untuk sertifikat SSL wildcard DNS-01 dan tombol **Buat Record Wildcard Otomatis** di Dashboard:

1. Login ke [https://dash.cloudflare.com](https://dash.cloudflare.com), klik ikon profil kanan atas, lalu pilih **My Profile > API Tokens**.
2. Klik **Create Token**, gulir ke bawah pada **Create Custom Token**, lalu klik **Get started**.
3. Isi nama token (contoh: `SentraACS Wildcard DNS`).
4. Pada bagian **Permissions**, tambahkan dua baris izin:
   - `Zone` > `DNS` > `Edit`
   - `Zone` > `Zone` > `Read`
5. Pada bagian **Zone Resources**, pilih `Include` > `Specific zone` > pilih domain utama Anda (contoh: `isp-anda.id`). Klik **Continue to summary > Create Token**, lalu salin token yang tampil (token hanya tampil sekali).

---

## 3. Menjalankan Installer Otomatis (`install.sh`)

Masuk ke server Linux melalui SSH sebagai `root` atau pengguna dengan hak `sudo`, lalu jalankan:

```bash
curl -fsSL https://raw.githubusercontent.com/sentraacs/deploy/main/install.sh | sudo bash
```

Installer menempatkan berkas deploy di `/opt/sentraacs`, menyusun `.env` dengan secret unik acak (`chmod 600`), memasang `snmpd`, memuat modul kernel `ppp_generic`/`ppp_async`, menjalankan `auto-tune.sh`, dan menyinkronkan password database PostgreSQL jika server sebelumnya pernah memiliki volume `pg_data`.

### Langkah 1/5: Pemeriksaan Sistem & Hardware

Script mendeteksi OS, arsitektur (`x86_64`/`ARM`), jumlah core, RAM, Swap, ruang disk, Docker Engine, dan port yang terpakai. Jika RAM kurang dari 2 GB, installer menyarankan **Mode Ringan** serta menawarkan pembuatan `/swapfile` 2 GB otomatis.

![Installer Langkah 1 Pemeriksaan Hardware](images/02-wizard-step1-hardware.png)

### Langkah 2/5: Pilih Mode Deployment & Paket Layanan

Pilih mode sesuai topologi jaringan Anda:

- **Mode 1 (`local-lan`)**: untuk perangkat lokal (STB, Mini PC, VM lokal). Dashboard diakses melalui `http://<IP-LAN>`, RADIUS dan CWMP aktif di jaringan lokal.
- **Mode 2 (`public-vps`)**: untuk VPS ber-IP publik dedicated termasuk cloud 1:1 NAT. Caddy menerbitkan SSL otomatis untuk domain panel dan menyiapkan skema 1 Wildcard `*`.
- **Mode 3 (`local-lan,local-cloudflare`)**: untuk perangkat lokal atau VPS NAT terbatas yang diakses dari luar memakai Cloudflare Tunnel (`CLOUDFLARE_TUNNEL_TOKEN`).
- **Mode 4 (`local-relay`)**: untuk perangkat lokal yang meneruskan trafik lewat konfigurasi WireGuard di `/opt/sentraacs/relay/wg0.conf`.

![Installer Langkah 2 Pilih Mode Deployment](images/03-wizard-step2-mode.png)

### Langkah 3/5 sampai 5/5: Kredensial, Jaringan, UFW & Selesai

- Akun Superadmin awal (`admin`) dan password acak 14 karakter dibuat otomatis pada Langkah 3/5.
- Pada Langkah 4/5, masukkan domain aplikasi (misal `billing.isp-anda.id`). Installer otomatis menurunkan root domain (mendukung prefix umum seperti `billing`, `panel`, `app`, `acs`, `erp`, `admin`, `dashboard`, `portal`, `noc`, `bss`, `isp`, `manage`, `crm`, `my`, `srv`) lalu mengisi `NBI_DOMAIN=nbi.<root>` dan `REMOTE_PROXY_DOMAIN=<root>`.
- Saat mengaktifkan firewall UFW, installer mendeteksi port SSH custom yang sedang dipakai (`sshd -T` dan koneksi SSH aktif) agar Anda tidak terkunci dari server.
- Pada Langkah 5/5, konfirmasi instalasi (`Y`). Setelah API `/api/v1/health` sehat, layar akhir menampilkan URL login dan password acak.

![Installer Langkah 5 Selesai](images/04-wizard-step5-selesai.png)

---

## 4. Login Pertama & Aktivasi Lisensi di Portal XBill

1. Buka alamat dashboard dari layar akhir instalasi (contoh: `https://billing.isp-anda.id` atau `http://192.168.1.10`).
2. Masuk memakai username `admin` dan password acak yang ditampilkan installer.
3. Simpan password di tempat aman. Jika perlu mengganti username atau mereset password nanti, jalankan `sudo sentra` lalu pilih menu `(5)` atau `(6)`.
4. Buka menu **Pengaturan Sistem > Lisensi & Update** untuk melihat status lisensi dan Device ID server.
5. Lakukan aktivasi atau pengelolaan paket lisensi melalui portal resmi XBill di [https://xbill.my.id](https://xbill.my.id). Jika memerlukan bantuan selama aktivasi atau instalasi, gunakan fitur LiveChat pada situs tersebut.

![Tampilan Dashboard Web SentraACS](images/06-dashboard-web.png)

---

## 5. Identitas ISP, Cabang/POP & Kebijakan Billing

1. **Branding & Logo**: buka **Pengaturan Sistem > Umum & Akses**. Unggah logo dan isi nama ISP, alamat, serta nomor CS. Branding ini otomatis diterapkan pada dashboard, halaman login, cetak invoice, halaman isolir, dan captive portal hotspot.
2. **Cabang / POP**: buka menu **Cabang / POP**, lalu tambahkan wilayah layanan berdasarkan provinsi, kabupaten/kota, kecamatan, dan kelurahan.
3. **Kebijakan Billing & Isolir**: buka **Pengaturan Sistem > Billing & Pembayaran > Billing & Isolir**. Atur:
   - Mode tagihan bawaan: **Prabayar Renewable** (masa aktif 30 hari dari pembayaran; perpanjangan sebelum habis tidak menghanguskan sisa hari) atau **Pascabayar Fixed** (siklus tanggal jatuh tempo bulanan).
   - Batas nonaktif otomatis untuk pelanggan menunggak (Pascabayar: 2 invoice unpaid saat memasuki siklus ke-3; Prabayar Renewable: lewat 60 hari tanpa pembayaran).

---

## 6. VPN Server & Koneksi Router NAS MikroTik

Agar VPS dapat berkomunikasi dengan MikroTik yang berada di balik IP dinamis atau NAT tanpa perlu IP publik di sisi router ISP, aktifkan server VPN bawaan:

1. Buka **Pengaturan Sistem > Server & Backup** di Dashboard (atau jalankan `sudo sentra` lalu pilih menu `(8)`).
2. Pilih engine VPN sesuai versi RouterOS MikroTik:
   - **Accel-PPP (SSTP `8443/tcp` & L2TP `1701/udp`)**: cocok untuk RouterOS v6 dan v7, ringan dan stabil (subnet `10.240.21.0/24`).
   - **OpenVPN (`1194/tcp`)**: cocok untuk RouterOS v6 dan v7 (subnet `10.240.20.0/24`).
   - **WireGuard (`51820/udp`)**: cocok untuk RouterOS v7 (subnet `10.13.13.0/24`).
3. Buka menu **Router & NAS**, tambahkan router NAS MikroTik baru (nama NAS, IP tunnel/LAN, RADIUS secret, port API, dan POP).
4. Klik tombol **Script MikroTik**, salin perintah yang dihasilkan, lalu tempelkan ke **Terminal Winbox**. Script tersebut mengatur koneksi VPN, `/radius`, CoA (`3799/udp`), SNMP, user API, dan rule redirect isolir.
5. Pastikan status router NAS berubah menjadi online dan pengujian koneksi API berhasil.

Catatan subnet routing NAS: hindari menambahkan *routed subnet* yang beririsan dengan blok internal Docker (`172.29.20.0/22`) atau pool isolir (`172.31.0.0/16`). Sistem menolak subnet bentrok secara otomatis saat input maupun saat sinkronisasi rute container.

---

## 7. RustACS (TR-069), NBI Gateway & Remote Web UI ONT

1. Pastikan profil `tr069` aktif (otomatis pada Mode Full, atau nyalakan lewat `sudo sentra` menu `(8)`).
2. Buka **Pengaturan Sistem > Server & Backup > ACS Engine**.
3. Masukkan **Cloudflare API Token** yang dibuat pada Bagian 2.
4. Jika record wildcard `*` belum ada di Cloudflare, klik tombol **Buat Record Wildcard Otomatis** (memerlukan izin `Zone:DNS:Edit` dan `Zone:Zone:Read`).
5. Pastikan domain NBI (`nbi.<root>`) dan domain wildcard Remote Web UI (`<root>`) sudah sesuai, lalu simpan dan aktifkan layanan. Caddy otomatis menerbitkan sertifikat wildcard `*.<root>`.
6. Di sisi MikroTik/ONT, arahkan URL ACS ONT ke alamat CWMP yang tampil di Dashboard (`http://<ip-tunnel-vpn-atau-lan>:7547`). Interval inform default RustACS adalah `300` detik (5 menit), dan koneksi task instan otomatis menggunakan sinkronisasi Connection Request.
7. Uji tombol **Remote Web UI** pada salah satu ONT online di daftar perangkat FTTH; halaman admin ONT akan terbuka lewat subdomain aman `https://r-<token>.<root>`.

---

## 8. Paket PPPoE, Pelanggan & Payment Gateway

1. Buka menu **Pelanggan & Paket** untuk membuat profil/paket PPPoE (kecepatan upload/download, harga, pool IP/profile isolir, dan pajak bila berlaku).
2. Tambahkan pelanggan atau secret PPPoE dan kaitkan dengan POP, NAS, ODP (opsional), serta skema pembayaran tagihan.
3. Untuk menerima pembayaran otomatis invoice maupun voucher, buka **Pengaturan Sistem > Billing & Pembayaran > Payment Gateway**:
   - Pilih vendor yang ingin dipakai, masukkan kredensial Production/Sandbox, lalu salin URL Webhook Callback ke panel vendor Payment Gateway.
   - Setiap kartu vendor menampilkan keterangan dukungan **QR e-Voucher** (tanda centang hijau untuk vendor yang mendukung QRIS string langsung pada captive portal, dan tanda silang merah untuk vendor yang hanya dipakai pada pembayaran invoice/checkout redirect).
   - Gunakan tab **Log Webhook Callback** untuk memantau hasil pengujian pembayaran.

---

## 9. Hotspot Voucher, Captive Portal & Cetak Voucher

1. Buka **Hotspot & Voucher > Profile Hotspot** untuk membuat paket durasi/kuota dan harga jual voucher.
2. Buat stok voucher massal lewat menu generate batch, atau gunakan tombol **Tambah User Satuan** untuk akun staf/member (akun satuan dikecualikan dari stok penjualan QRIS publik).
3. Buka **Hotspot & Voucher > Captive Portal**:
   - Pada tab **Captive Portal MikroTik**, pilih 1 dari 4 desain portal: **Glass Horizon**, **Digital Warkop**, **Voucher Express**, atau **Modern Cafe**. Isi pengumuman singkat bila diperlukan, lalu unduh paket template HTML untuk diunggah ke folder hotspot MikroTik.
   - Pada tab **Desain Cetak Voucher**, pilih salah satu dari 4 gaya cetak lembar A4/F4 (**Ticket Stub**, **Ink Saver**, **Solid Band**, **Compact Grid**) atau format printer thermal **58mm / 80mm**.

---

## 10. Notifikasi WhatsApp (WAHA), Telegram & Email SMTP

1. Buka **Pengaturan Sistem > Integrasi & Layanan**.
2. Pada bagian WhatsApp (WAHA), pastikan container `waha` aktif (otomatis pada Mode Full). Buat sesi baru, lalu pindai QR code memakai aplikasi WhatsApp di ponsel operasional.
3. Aktifkan notifikasi otomatis (invoice terbit, pengingat jatuh tempo, konfirmasi lunas, isolir, dan aktivasi ulang) atau hubungkan saluran pendamping Telegram Bot dan Email SMTP.
4. Untuk pengiriman pengumuman gangguan/pemeliharaan massal per Router NAS atau POP, gunakan menu broadcast di dashboard. Sistem menjaga jeda pengiriman agar sesi WhatsApp tetap stabil.

---

## 11. Operasional Harian, Backup, Update & Troubleshooting

Gunakan perintah `sudo sentra` dari terminal server untuk perawatan cepat:

![Menu Panel Kontrol CLI sentra](images/05-sentra-cli-menu.png)

- **Backup otomatis**: container `sentraacs-app` menjalankan backup PostgreSQL harian sesuai jadwal `BACKUP_CRON` (default `0 3 * * *`) dengan retensi `7` arsip terakhir. Backup manual juga bisa dijalankan lewat menu `(10)` atau halaman **Pengaturan Sistem > Server & Backup**.
- **Pembaruan versi**: periksa rilis baru di **Pengaturan Sistem > Lisensi & Update** atau jalankan `sudo sentra` lalu pilih menu `(4)`. Pembaruan mempertahankan seluruh volume database, sesi WAHA, dan konfigurasi VPN.

### Pemecahan Masalah Umum

| Kendala | Penyebab Umum | Solusi |
| --- | --- | --- |
| Dashboard tidak terbuka setelah install | Port `80/443` bentrok atau firewall cloud tertutup | Cek `sudo systemctl disable --now nginx`, buka port `80,443/tcp` di Security Group VPS, atau ganti port HTTP lewat `sudo sentra` menu `(7)` opsi `3`. |
| Redirect loop saat buka domain panel | Mode SSL Cloudflare masih `Flexible` | Ubah **SSL/TLS** di Cloudflare menjadi **Full (Strict)**. |
| Remote Web UI ONT gagal SSL | Record `*` masih awan oranye atau token CF kurang izin | Set record A `*` menjadi **DNS Only (Awan Abu)** dan pastikan token memiliki `Zone:DNS:Edit` serta `Zone:Zone:Read`. |
| Router MikroTik tidak konek VPN/RADIUS | Port VPN/RADIUS belum terbuka di Cloud Firewall | Buka `1812/1813/3799/udp`, `8443/tcp` (SSTP), `1701/udp` (L2TP), `1194/tcp` (OpenVPN), atau `51820/udp` (WireGuard) di Security Group VPS. |
| Lupa password Superadmin | Kredensial awal hilang atau akun terkunci batas login | Jalankan `sudo sentra`, pilih menu `(5)`, lalu buat password baru (minimal 8 karakter). |
| Reinstall gagal login PostgreSQL | Password `.env` baru berbeda dengan volume `pg_data` lama | Jalankan ulang `install.sh` terbaru atau cek log `postgres` lewat `sudo sentra` menu `(9)` opsi `2`; installer menyinkronkan password role otomatis. |
| Cek log error container | Container crash atau lambat start | Jalankan `sudo sentra`, pilih menu `(9)` lalu opsi `2` untuk melihat 50 baris log terakhir. |

---

Kembali ke ringkasan utama: [README.md](../README.md)

NB. Kalau bingung / butuh bantuan instalasi bisa gunakan fitur LiveChat pada https://xbill.my.id.
