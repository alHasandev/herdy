# Herdy

Native macOS desktop app (SwiftUI + Menu Bar) and CLI (`herdy`) for **zero-config local web development** (`https://<site>.test`) across **PHP** and **polyglot stacks** (JavaScript/TypeScript, Node.js, Bun, Python, Rust, and Static HTML).

## Key Features

- **Zero-config PHP & Laravel**: Auto-detects Laravel, Symfony, WordPress, and plain PHP projects inside parked directories; manages isolated on-demand `php-fpm` Unix sockets per PHP version (`8.1`, `8.2`, `8.4`, etc.) with per-site PHP version switching.
- **Auto-HTTPS (`https://<site>.test`)**: Generates a Caddyfile using Caddy's built-in `tls internal` local CA and live-reloads via Caddy's Admin API without restarting processes.
- **Polyglot Dev Server Supervisor**: Auto-detects and supervises Vite, Next.js, Nuxt, Astro, Bun, Node.js, Django, FastAPI/Uvicorn, Flask, Rust (`cargo run`), Trunk, Leptos, and Static HTML, assigning deterministic upstream ports and proxying them behind `https://<site>.test`.
- **Managed Services (1-Click)**: Isolated multi-instance lifecycle & `.env` snippets for **MySQL**, **PostgreSQL**, **Redis**, **Laravel Reverb** (project-linked & standalone), **Centrifugo**, **Meilisearch**, **Typesense**, **MinIO**, and **RustFS**.
- **Logs Hub**: Unified viewer for live process output and auto-discovered application log files (`storage/logs/*.log`, `php-fpm-*.log`, custom `log_files` in `herdy.toml`) with Laravel/Monolog parsing, severity filters, and stack traces.
- **Expose (Site Sharing)**: Share any local site via **Cloudflare Tunnel** (`cloudflared` Quick/Named Tunnel) or **Tailscale** (`serve` private / `funnel` public) with QR code support for mobile testing.
- **Embedded Wildcard DNS (`*.test`)**: Built-in RFC 1035 UDP DNS responder (`127.0.0.1:10053`) implemented directly with Apple `Network.framework`.
- **Coexistence Mode**: Detects port conflicts on `80/443` (e.g., if Laravel Herd is currently running) and lets you switch to `8080/8443` in one click.
- **Per-Project `herdy.toml` Overrides**: Optional config file inside any project folder.

## Quick Config untuk Vite

Setelah memarkir proyek, buka detail site lalu pilih **Quick Config…** untuk meninjau perubahan. Jika dikonfirmasi, Herdy menambahkan `.herdy-vite.config.mjs` dan mengarahkan skrip `dev` di `package.json` ke file tersebut. Konfigurasi Vite yang sudah ada tetap dipakai. Saat server dijalankan melalui Herdy, Vite memakai port upstream Herdy, hanya mendengarkan di loopback, dan berhenti jika port itu sudah dipakai.

Quick Config mengenali skrip Vite langsung (`vite`, `vite dev`, atau `vite serve`) serta satu paket Vite yang diteruskan melalui `bun --cwd <path> dev` dari skrip `bun run --parallel`. Untuk toolchain lain, Herdy menggunakan opsi port yang sudah didukung detektor atau **Command** dan **Upstream Port** di detail site.

## Quick Install (Idempotent — Skips Already Installed Tools)

Jalankan installer berikut untuk memeriksa `caddy` dan `php-fpm` (hanya menginstall yang belum terpasang via Homebrew, lalu memasang `Herdy.app` dan CLI `herdy`):

```bash
# Preview tindakan tanpa mengubah sistem
./scripts/install.sh --dry-run

# Install missing requirements (Caddy / PHP) + Herdy.app + CLI herdy
./scripts/install.sh
```

Jika Anda langsung menjalankan `Herdy.app` tanpa lewat skrip, **Herdy Setup Assistant** juga akan otomatis mendeteksi dependency yang belum ada pada peluncuran pertama dan menyediakan tombol **"Install Missing Requirements"** (serta tombol untuk `/etc/resolver/test` dan `caddy trust`).

## Prerequisites (macOS)

1. Install Caddy (otomatis jika lewat `./scripts/install.sh` / Setup Assistant, atau manual):
   ```bash
   brew install caddy
   ```
2. Install PHP (jika menggunakan situs PHP — sudah terlewati jika PHP Homebrew sudah ada):
   ```bash
   brew install php
   ```
3. Configure macOS wildcard DNS resolver for `*.test` (one-time):
   ```bash
   sudo mkdir -p /etc/resolver
   printf "nameserver 127.0.0.1\nport 10053\n" | sudo tee /etc/resolver/test
   ```
4. Trust Caddy's local Root CA after starting Herdy once:
   ```bash
   XDG_DATA_HOME="$HOME/Library/Application Support/Herdy/caddy/data" \
   XDG_CONFIG_HOME="$HOME/Library/Application Support/Herdy/caddy/config" \
   caddy trust
   ```

## Build & Run

```bash
# Run tests
swift test

# Build debug app + CLI
swift build

# Launch desktop app from CLI
swift run HerdyApp

# Or package a standalone dist/Herdy.app bundle
./scripts/bundle-app.sh
open dist/Herdy.app
```

## Quick Update dari GitHub

Jika Herdy dijalankan dari `dist/Herdy.app` di checkout ini, buka **Setup Assistant** atau **Settings**, lalu pilih **Check for Updates**. Jika ada commit baru, pilih **Install Update**. Alternatif dari terminal:

```bash
./scripts/quick-update.sh
```

Skrip mengambil commit terbaru dari branch default remote Git `origin` dan membangun bundle di direktori sementara dengan toolchain Swift lokal. Perubahan yang belum di-push tetap ada di checkout dan baru masuk ke bundle setelah tersedia di branch tersebut.

Setelah build lolos verifikasi tanda tangan, skrip memastikan commit itu masih yang terbaru di branch default. Untuk update dari antarmuka, Herdy menerima sinyal siap, menutup dialog yang terbuka, lalu keluar melalui proses shutdown normal. Updater menunggu proses lama berhenti, menyimpan bundle lama di `dist/herdy-backup.*/`, membuka bundle baru, lalu mencatat commit dan PID setelah proses baru selesai diluncurkan. Jika peluncuran gagal, skrip mencoba memulihkan bundle sebelumnya. Klik **Start Services** setelah Herdy terbuka untuk menyalakan kembali layanan lokal.

## Versi Rilis dan Nomor Build

- Ubah `VERSION` hanya ketika merilis versi baru, misalnya dari `0.1.0` ke `0.2.0`. Versi ini masuk ke `CFBundleShortVersionString` dan tampil di panel update bersama nomor build.
- Nomor build (`CFBundleVersion`) dihitung otomatis dari jumlah commit yang dapat dijangkau dari commit yang dibangun. Setiap push yang menambahkan commit ke `main` menaikkan nomor build. Gunakan riwayat Git penuh dan pertahankan riwayat `main` agar nomor selalu bertambah. Commit yang sama menghasilkan nomor build yang sama.
- GitHub Actions menjalankan tes dan membangun DMG pada setiap push ke `main`. Workflow memverifikasi versi, nomor build, dan commit di bundle, lalu menyimpan DMG dan checksum sebagai artefak dengan nama seperti `Herdy-0.1.0-build-7`.

## Build `.dmg` for Distribution (Other Macs)

Untuk membuat file `.dmg` yang bisa dipindahkan dan di-install di Mac lain:

```bash
./scripts/build-dmg.sh
```

Hasilnya berada di `dist/Herdy-0.1.0.dmg` beserta checksum `.sha256`.

- Untuk distribusi dengan Developer ID certificate Anda:
  ```bash
  HERDY_SIGN_IDENTITY="Developer ID Application: Nama Anda (TEAMID)" ./scripts/build-dmg.sh
  ```
- **Catatan saat membuka di Mac lain (build ad-hoc tanpa Developer ID)**: klik kanan `Herdy.app` → **Open**, atau jalankan `xattr -dr com.apple.quarantine /Applications/Herdy.app`.

## CLI Quick Reference

```bash
herdy park ~/Sites
herdy link my-api ~/Projects/my-api
herdy sites
herdy php list
herdy php use 8.4
herdy php isolate 8.2 my-legacy-laravel
herdy secure my-site
herdy ports coexist   # switch to 8080/8443 if port 80/443 is busy
herdy doctor
herdy service list
herdy service add mysql
herdy service add postgresql --version 16
herdy service add redis
herdy service add rustfs
herdy service env redis-6379
herdy logs my-laravel
herdy expose my-laravel --provider cloudflare
herdy expose my-laravel --provider tailscale-serve
herdy serve
```

## `herdy.toml` Example

Place an optional `herdy.toml` in any project root to customize domain, command, port, log files, or environment variables:

```toml
domain = "api.myapp.test"
https = true
command = "bun run --hot src/server.ts"
port = 4321
auto_start = true
log_files = ["logs/app.log", "storage/logs/worker.log"]

[env]
NODE_ENV = "development"
```
