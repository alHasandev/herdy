# Herdy

Native macOS desktop app (SwiftUI + Menu Bar) and CLI (`herdy`) for **zero-config local web development** (`https://<site>.test`) across **PHP** and **polyglot stacks** (JavaScript/TypeScript, Node.js, Bun, Python, Rust, and Static HTML).

## Quick Install (Idempotent — Skips Already Installed Tools)

Jalankan installer dari checkout repo. Skrip memeriksa `caddy` dan `php-fpm` serta memakai Homebrew untuk memasang dependency yang belum tersedia.

```bash
# Preview tindakan tanpa mengubah sistem
./scripts/install.sh --dry-run

# Install missing requirements (Caddy / PHP) + Herdy.app + CLI herdy
./scripts/install.sh
```

Installer menggunakan `dist/Herdy.app` jika bundle sudah tersedia. Jika bundle belum ada atau Anda memakai `--rebuild`, installer membangunnya dari checkout saat ini dan memerlukan toolchain Swift yang dijelaskan di bagian **Build & Run**.

Lokasi instalasi default adalah `/Applications/Herdy.app`. Gunakan `--user` untuk memasang ke `~/Applications`. Jika direktori CLI tidak bisa ditulis, installer mencetak perintah `sudo ln -sf` untuk menautkan `herdy` secara manual. Gunakan `--setup-dns` untuk mengonfigurasi resolver `*.test` lewat installer.

Jika Anda langsung menjalankan `Herdy.app` tanpa lewat skrip, **Herdy Setup Assistant** juga akan otomatis mendeteksi dependency yang belum ada pada peluncuran pertama dan menyediakan tombol **"Install Missing Requirements"** (serta tombol untuk `/etc/resolver/test` dan `caddy trust`).

## Prerequisites (macOS)

Herdy requires macOS 14 or later.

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

Building from source requires Swift 6.2 or newer with the current dependency lockfile.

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

## Key Features

- **Zero-config PHP & Laravel**: Auto-detects Laravel, Symfony, WordPress, and plain PHP projects inside parked directories; manages isolated on-demand `php-fpm` Unix sockets per PHP version (`8.1`, `8.2`, `8.4`, etc.) with per-site PHP version switching.
- **Auto-HTTPS (`https://<site>.test`)**: Generates a Caddyfile using Caddy's built-in `tls internal` local CA and live-reloads via Caddy's Admin API without restarting processes.
- **Polyglot Dev Server Supervisor**: Auto-detects and supervises Vite, Next.js, Nuxt, Astro, Bun, Node.js, Django, FastAPI/Uvicorn, Flask, Rust (`cargo run`), Trunk, Leptos, and Static HTML, assigning deterministic upstream ports and proxying them behind `https://<site>.test`.
- **External Dev Servers**. In **Sites**, use **Take Over** when Herdy recognizes a dev server already running for the project. **Detach** leaves the server running and ends tracking. **Stop** ends the server process. **Restart** starts it again under Herdy using the configured dev command.
- **Managed Services (1-Click)**: Isolated multi-instance lifecycle & `.env` snippets for **MySQL**, **PostgreSQL**, **Redis**, **Laravel Reverb** (project-linked & standalone), **Centrifugo**, **Meilisearch**, **Typesense**, **MinIO**, and **RustFS**.
- **Herdy DB**. Open **Herdy DB** from the app toolbar or menu bar to connect to MySQL, PostgreSQL, or Redis. Browse tables, run SQL queries, and inspect relationships in MySQL and PostgreSQL, or explore keys in the Redis workspace.
- **Online Storage (S3)**. In **Add Service**, select **Online Storage (S3)** to configure a remote storage profile, test its connection, and get a project `.env` snippet. Supported providers include Amazon S3, Cloudflare R2, and custom S3-compatible endpoints.
- **Managed Service Uninstall**: Open **Add Service** (or edit a stopped service), select the installed service/version, and click **Uninstall**. Herdy stops instances of that service type and disables their auto-start while retaining service data and instance settings. Supports Homebrew formulas, binaries in Herdy's bin directory, and the standalone Reverb runtime; uninstalling standalone Reverb keeps PHP and project-linked Reverb. Homebrew removal also affects other apps using the same installation. Use the original installer for other installation sources.
- **Logs Hub**: Unified viewer for live process output and auto-discovered application log files (`storage/logs/*.log`, `php-fpm-*.log`, custom `log_files` in `herdy.toml`) with Laravel/Monolog parsing, severity filters, and stack traces.
- **Expose (Site Sharing)**: Share any local site via **Cloudflare Tunnel** (`cloudflared` Quick/Named Tunnel) or **Tailscale** (`serve` private / `funnel` public) with QR code support for mobile testing.
- **Embedded Wildcard DNS (`*.test`)**: Built-in RFC 1035 UDP DNS responder (`127.0.0.1:10053`) implemented directly with Apple `Network.framework`.
- **Coexistence Mode**: Detects port conflicts on `80/443` (e.g., if Laravel Herd is currently running) and lets you switch to `8080/8443` in one click.
- **Per-Project `herdy.toml` Overrides**: Optional config file inside any project folder.
- **Technology Stack**. Select a site and open **Site Actions → Project Explorer… → Technology Stack**. Under **Info**, inspect detected languages, frameworks, styling/UI, data clients/services, and tooling across the project and its subprojects. Expand a technology to see source files and dependency version declarations. Open **Relations** for a diagram of connections between detected technologies. Use **Rescan** after editing files. The scanner reads project declarations and configuration for common JavaScript/TypeScript, PHP, Python, Rust, Go, Ruby, and Docker Compose stacks. It runs in the background, skips hidden, dependency, and build directories and nested symlinks, and reports partial results when files are unreadable or limits are reached (20,000 entries, eight directory levels, 512 KiB per manifest).
- **Code Graph**. Open **Site Actions → Project Explorer… → Code Graph** and select **Build Index…** to index the Git worktree locally. Install GitNexus and its required Node.js runtime separately. The index supports symbol search and call graphs, and provides source context for **Feature Graph**.

## Service Diagnostics & Cleanup

Buka **Services → Diagnostics** lalu cari port, PID, proyek, atau direktori. Herdy memindai saat aplikasi dibuka dan saat panel ditampilkan. Gunakan **Refresh** untuk melihat perubahan berikutnya. **Needs review** menandai temuan yang perlu diperiksa, termasuk LaunchAgent lama yang sudah nonaktif. Periksa pemilik proses dan gunakan **Reveal** untuk memastikan lokasi sebelum membersihkan.

- **Stop** meminta layanan berhenti. PostgreSQL sementara menunggu koneksi klien ditutup. Periksa ulang dengan **Refresh**.
- **Disable Auto-start** mencegah layanan dimulai otomatis. Untuk MinIO lama, nonaktifkan auto-start dan hentikan layanan sebelum memilih **Remove LaunchAgent**.
- **Delete Data** memindahkan direktori ke Trash setelah konfirmasi. Panel membatasi tindakan ini ke data MinIO lama dan database sementara LMS yang dikenali dan sudah berhenti. Database bersama Herdy dan layanan eksternal seperti Homebrew hanya ditampilkan untuk pemeriksaan.

Herdy menyimpan PID, waktu mulai, ID layanan, ID situs jika tersedia, dan direktori data untuk proses baru dari Managed Services. Setelah aplikasi dibuka kembali, Herdy mencocokkan waktu mulai untuk membedakan proses lama dari proses baru yang menggunakan PID yang sama. Pemindaian tidak menghentikan proses atau menghapus data secara otomatis.

## AI Assistant (BYOK)

In **Settings → AI Assistant**, save an **OpenAI Compatible** or **Anthropic Compatible** profile with your model ID and API key, then select it as the active profile. Use the default Base URL or point to a compatible gateway. Herdy stores the key in macOS Keychain and sends requests directly to the selected endpoint. HTTP and keyless access are available on loopback endpoints. If your gateway does not support streaming or tool calling, turn off **Stream responses** or **Allow site tools and action proposals** for that profile.

In **Settings → Decision Model**, use **Use Active Chat Gateway** to reuse a saved chat endpoint and credential. For 9Router, **9Router Models** offers Jev 1.14 (`openrouter/typesafe/jev-1.14`) and Clef Flash (`cf/@cf/cloudflare/clef-flash`). You can also configure TypeSafe, Cloudflare Workers AI, or a custom System One endpoint with its own credential. **Test Decision Connection** sends a synthetic choice question using the current fields. **Save Decision Model** stores the selection separately from chat.

Open **Assistant** from the sidebar or use **Site Actions → Ask Assistant…** for a specific site. Chat requests include the selected site's ID and domain. The assistant can request fresh diagnosis data on demand. Select **Diagnose** to run the same check locally without an AI provider, then use **Open Site Details** on the A2UI card. You can review and edit a process log excerpt before attaching it. Conversations last until Herdy quits, and turns with attached logs stay out of future requests. Start, Stop, Restart, and Refresh Health Check proposals each require your confirmation.

Open **Site Actions → Project Explorer… → Feature Graph** to map a site’s features with the active AI profile. Build the GitNexus index in the **Code Graph** tab first. Generate the Level 0 site map, then explore nodes through Level 3 for implementation details. Herdy shows the destination, selected source snippets, and any detected Technology Stack summary for review before each request. You can exclude the summary. One request per level generates both English and Indonesian. The language selector switches the diagram locally and applies to Markdown (Mermaid), PNG, and PDF exports. Older diagrams remain available in their original language and can be regenerated. Diagrams and source references stay available in Herdy’s local storage.

## MCP for Codex

Register the installed Herdy CLI as a local stdio MCP server.

```sh
codex mcp add herdy -- "$(command -v herdy)" mcp
```

- `list_sites` returns the ID, name, domain, and runtime of each site registered with Herdy.
- `diagnose_site` takes a `site_id` from that list. It reports the shared process state and checks the site's configured HTTP health route at the time of the call. It works when Herdy.app is closed. The site's proxy or HTTP server still needs to be reachable for a successful probe.

Both tools are read-only and return structured data. Process logs stay in the Assistant's manual attachment flow. If you use a custom Herdy home, pass the same directory to Codex with `--env HERDY_HOME=/absolute/path/to/herdy-home` before the `--` in the registration command.

## Satu proyek dan monorepo

Di **Sites → Add Project Folder…**, pilih root proyek untuk menautkan satu situs. **Park…** memindai semua folder anak. Jika root tidak memiliki runtime utama, Herdy mencari satu aplikasi yang bisa dijalankan di `apps/web`, `apps/client`, `apps/server`, atau `apps/api`. Untuk beberapa aplikasi, tentukan proses utama dan layanan pendamping di `herdy.toml`.

```toml
command = "cd apps/web && exec npm run dev -- --port $PORT"

[services]
api = "cd apps/api && PORT=5100 exec npm run dev"
worker = "cd apps/worker && exec node worker.js"
```

Setiap perintah berjalan dari root proyek di shell zsh terpisah. Gunakan proses foreground dan pilih port berbeda untuk setiap layanan. Herdy memulai proses bersama tanpa menunggu API siap. Stop, Restart, dan keluarnya salah satu proses menghentikan grup. Log memakai nama situs yang sama.

### Quick Config dan profil native NSH + Rust

Pilih **Quick Config…** di detail situs. Pilih kandidat, periksa perintah dan port, lalu pilih **Apply**. Secara default Herdy menyimpan pengaturan lokal. Pilihan **Web + API** dan **Save as script in herdy.toml** menulis perintah ke berkas proyek saat Anda menekan Apply. Tekan **Start Server** secara terpisah. Perintah kustom yang sudah tersimpan tetap diprioritaskan.

**Web + API** mengenali skrip terpisah seperti `web` dan `dev` atau `dev:web` dan `dev:api`, serta paket di direktori seperti `frontend` dan `backend`. Jika kedua port dapat ditentukan dan berbeda, Herdy menawarkan satu perintah untuk menjalankan keduanya. Contoh hasil Quick Config untuk Vite dan Bun

```toml
command = "herdy:run web-api"
port = 5173

[scripts.web-api]
web = "bun run web"
api = "bun run dev"
api_port = 3000
```

Masukkan `herdy:run web-api` di kolom **Command** untuk memilih skrip ini. Kedua proses dimulai bersama dan menerima `PORT` masing-masing. Herdy mengarahkan domain ke port web. Konfigurasikan proxy API, origin autentikasi, dan database sesuai kebutuhan proyek. Stop menghentikan kedua proses. Untuk skrip tunggal, centang **Save as script in herdy.toml** dan beri nama, misalnya `dev`. Anda juga dapat menulis `dev = "bun run dev"` di bagian `[scripts]` dan memasukkan `herdy:run dev`. Nama yang sudah ada tidak ditimpa. Simpan rahasia di luar perintah karena berkas TOML dapat masuk ke Git.

Herdy menilai kandidat lokal terlebih dahulu. Jika kandidat tidak ada, skor terbaik di bawah 85, atau selisih dua teratas paling banyak 10, Herdy meminta saran ke penyedia AI Assistant yang dikonfigurasi. **Ask AI** tersedia untuk permintaan manual. Penyedia menerima ringkasan terbatas seperti nama target, fitur, skrip, dan port. Berkas mentah dan isi `.env` tidak dikirim. Saran yang belum terverifikasi perlu diperbaiki. Jika penyedia gagal, pilihan lokal dan editor manual tetap tersedia.

**Native NSH + Rust** memasangkan `nsh.json` dan `Cargo.toml`, membangun NSH di `dist/web`, lalu menjalankan binary Rust. Caddy dapat menyajikan aset dan meneruskan API atau meneruskan semua permintaan ke Rust. Jika lebih dari satu pasangan ditemukan, tentukan direktori relatif di `herdy.toml`. Contoh untuk aplikasi dengan web statis dan API terpisah:

```toml
profile = "nsh-rust"
client_dir = "frontend"
server_dir = "backend"
web_mode = "static-proxy"
api_prefix = "/api/"
database = "shared-postgres"
```

- Untuk LMS yang melayani web sendiri, gunakan deteksi otomatis atau `web_mode = "embedded"`. Mode lokal membatasi akses ke Mac ini dan menggunakan origin yang diterima aplikasi. Jika port 8731 sudah terpakai, gunakan HTTPS di `lms.test` pada port 443 dan pilih `LOCAL_PILOT_PORT` yang bebas di bagian `[env]`.
- Untuk portal, pilih profil native dan siapkan kunci pengembangan `APP_KEY`, `PII_ENCRYPTION_KEY` serta konfigurasi S3 eksternal yang diperlukan aplikasi di lingkungan backend. Jangan commit rahasia. Cek `/api/v1/health`. Worker, scheduler, dan Mailpit mengikuti petunjuk Compose tanpa menjalankan Docker. Herdy mencari port bebas mulai dari 1025 dan 8025. Gunakan `MAIL_PORT` dan `HERDY_MAIL_UI_PORT` untuk menetapkan port tertentu. Layanan pendukung dicoba ulang setelah 1, 3, dan 10 detik sebelum status **Degraded**.
- Periksa daftar alat yang kurang sebelum menyetujui **Install Missing Dependencies**. NSH dipasang manual. Gunakan versi Rust yang memenuhi `rust-version` di Cargo.
- PostgreSQL bersama memakai satu instance lokal dengan database dan role per lokasi checkout di `native-postgres` dalam folder data Herdy. Stop situs mempertahankan data dan instance bersama. Jika database privat lama ditemukan, hentikan server lama lalu gunakan **Import private database**. Herdy menyalin data, membuat dump, memeriksa jumlah baris dan sequence, serta mempertahankan sumber. Pastikan ruang tersedia untuk salinan dan cadangan.
- Migrasi skema otomatis hanya dijalankan untuk database baru yang disiapkan Herdy. Jika berkas skema berubah, Start membuat cadangan lalu berhenti. Buka kembali Quick Config, periksa berkas dan cadangan, lalu setujui sebelum Start berikutnya. `DATABASE_URL` eksplisit memakai koneksi pengembangan Anda sendiri. Herdy tidak menjalankan perintah migrasi otomatis terhadap koneksi itu. Kode startup aplikasi sendiri tetap dapat mengubah skema.

### Pengujian profil native

Jalankan `swift test --skip-update` untuk pengujian rutin. Di Mac dengan dependensi lokal lengkap dan cache Cargo tersedia, jalankan `./scripts/test-native-stack.sh ../lms ../portal-tamu-digital`. Skrip memakai salinan sementara, PostgreSQL uji, Mailpit lokal, dan port 18871–18875. Pastikan port tersebut kosong dan tersedia ruang untuk kompilasi kedua backend. Uji ini tidak memerlukan API key AI atau kredensial S3 dan tidak mengunggah objek.

### Pilihan lain di Quick Config

- Rust dan NSH Web dapat dipilih terpisah di root, `frontend/`, `backend/`, `web/`, `api/`, `client/`, `server/`, atau folder bernama sama di bawah `apps/`. Server Rust harus membaca `PORT` atau `SERVER_PORT`. Trunk dan Leptos memakai perintah khusus.
- Docker Compose dijalankan di foreground dengan `docker compose up --build`. Herdy memprioritaskan pemetaan ke port kontainer 80, misalnya `8080:80`. Untuk port dinamis atau sintaks panjang, periksa dan isi port host sendiri. Menghentikan Compose dapat menghentikan layanan lain dalam stack yang sama.
- Indikator Compose menghitung layanan dari `docker compose config --services` sesuai profil aktif. Layanan yang belum berjalan tetap masuk total. Beberapa replika dihitung sebagai satu layanan dan container sekali jalan diabaikan. Jika konfigurasi gagal dibaca, Herdy menampilkan jumlah container. Tab **Containers** selalu menampilkan inventaris container lengkap.
- Jika ingin memakai Docker untuk `portal-tamu-digital`, pilih **Docker Compose · 8080 → 80**. Jika Compose memasang volume `./frontend/.nsh/out/…`, Herdy menjalankan `nsh package --target web` di `frontend/` sebelum Compose. Siapkan Docker, NSH, dan konfigurasi proyek (termasuk kredensial S3) terlebih dahulu. Sesuaikan trusted hosts, origin, dan URL aplikasi dengan domain Herdy jika diperlukan.

## Quick Config untuk Vite

Setelah memarkir proyek, buka detail site lalu pilih **Quick Config…** untuk meninjau perubahan. Jika dikonfirmasi, Herdy menambahkan `.herdy-vite.config.mjs` dan mengarahkan skrip `dev` di `package.json` ke file tersebut. Konfigurasi Vite yang sudah ada tetap dipakai. Saat server dijalankan melalui Herdy, Vite memakai port upstream Herdy, hanya mendengarkan di loopback, dan berhenti jika port itu sudah dipakai.

Quick Config mengenali skrip Vite langsung (`vite`, `vite dev`, atau `vite serve`) serta satu paket Vite yang diteruskan melalui `bun --cwd <path> dev` dari skrip `bun run --parallel`. Untuk toolchain lain, Herdy menggunakan opsi port yang sudah didukung detektor atau **Command** dan **Upstream Port** di detail site.

Untuk monorepo Bun yang menjalankan SvelteKit dan Elysia dengan `bun run --parallel`, Herdy menampilkan **Web Port** dan **API Port** ketika `APP_PORT` dan `API_BASE_URL` menunjuk ke port lokal yang sama. Port web menjadi tujuan domain `.test`. Saat port API diubah di Herdy, kedua variabel diteruskan ke proses saat site direstart. Kosongkan field **API Port** untuk kembali ke nilai yang terdeteksi. Untuk skrip kustom, gunakan **Command** dan pengaturan `[env]` di `herdy.toml`.

### JavaScript package managers

Choose **Config Site → Process → Package Manager** to set `package_manager = "bun"` (or `npm`, `pnpm`, `yarn`) in `herdy.toml` for scripts and generated server commands. Save and restart any running server. **Automatic** removes this setting. In automatic mode, Herdy uses the runner in a custom site command (UI or `herdy.toml`) for Project Scripts when recognized. Otherwise, server detection and Project Scripts prefer `packageManager` in `package.json` (npm, pnpm, Yarn or Bun), then check Bun files (`bun.lock`, `bun.lockb`, `bunfig.toml`), `pnpm-lock.yaml` and `yarn.lock` in order. The default is npm. A custom server command always runs as written.

## Laravel Rust Local Development

Prepare the project with the [Laravel Rust installer](https://laravel.com/rust/docs/installation), configure its database in `.env`, and run `laravel migrate`. In Herdy, park or link the project directory, start core services, and click **Start Server** in the site detail.

Herdy recognizes the `laravel-rust` dependency in `Cargo.toml` and runs the project’s `dev` script for the starter's Rust server, queue worker, and Vite Plus frontend. Projects without a `dev` script use `cargo run`. Herdy passes the upstream port as `SERVER_PORT` and sets `APP_URL` to the site's local URL. The domain uses HTTP by default to match the starter's Vite dev server. To use HTTPS with hot reload, configure TLS for Vite as well.

Existing `herdy.toml` settings still take precedence. If you set `SERVER_PORT` in `[env]`, keep it equal to the site's upstream port.

## Quick Update dari GitHub Releases

Dari **Setup Assistant** atau **Settings**, buka bagian **Herdy Updates** lalu pilih **Check for Updates**. Fitur ini berlaku baik saat menjalankan `/Applications/Herdy.app`, `~/Applications/Herdy.app`, maupun `dist/Herdy.app`. Jika ada rilis baru di **GitHub Releases**, pilih **Install Update**.

Herdy akan mengunduh `.dmg` resmi, memverifikasi checksum SHA-256 serta `codesign` + metadata `Info.plist` sebelum menutup aplikasi, lalu mengganti bundle `Herdy.app` secara atomik dengan rollback otomatis bila gagal dan membuka ulang aplikasi. Aktifkan **Auto-start with Herdy** di detail situs untuk menjalankan layanan inti dan situs tersebut setiap kali aplikasi dibuka, termasuk setelah pembaruan. Peluncuran otomatis ini tidak menyalakan Colima. Pengaturan dari `herdy.toml` saja tidak memicu peluncuran otomatis saat aplikasi dibuka. Jika tidak ada situs yang dipilih, klik **Start Services**.

Untuk memperbarui `dist/Herdy.app` dari source lewat terminal, jalankan `./scripts/quick-update.sh`. Skrip memerlukan bundle `dist/Herdy.app` yang sudah ada, Git, akses ke `origin`, dan toolchain Swift lokal. Skrip mengkloning branch default dari `origin`, membangun bundle baru, lalu mengganti bundle di `dist/`.

Untuk membangun dari checkout lokal saat ini, jalankan `./scripts/bundle-app.sh`.

## Versi Rilis dan Nomor Build

- Ubah `VERSION` hanya ketika merilis versi baru, misalnya dari `0.1.0` ke `0.2.0`. Versi ini masuk ke `CFBundleShortVersionString` dan tampil di panel update bersama nomor build.
- Nomor build (`CFBundleVersion`) dihitung otomatis dari jumlah commit yang dapat dijangkau dari commit yang dibangun. Setiap push yang menambahkan commit ke `main` menaikkan nomor build. Gunakan riwayat Git penuh dan pertahankan riwayat `main` agar nomor selalu bertambah. Commit yang sama menghasilkan nomor build yang sama.
- Untuk rilis lokal, pastikan commit sudah ada di `main` GitHub dan direktori kerja bersih. Jalankan `./scripts/release-local.sh` di macOS untuk menguji, membangun DMG, memverifikasi metadata dan SHA-256, lalu menerbitkan GitHub Release (`v<version>-build.<build>`). Workflow GitHub Actions hanya berjalan jika dipicu secara manual.

## Build `.dmg` for Distribution (Other Macs)

Untuk membuat file `.dmg` yang bisa dipindahkan dan di-install di Mac lain:

```bash
./scripts/build-dmg.sh
```

Skrip menghasilkan `dist/Herdy-<version>.dmg`, `dist/Herdy-<version>.dmg.sha256`, dan `dist/herdy-release.json`. Nama DMG mengikuti versi di bundle yang dikemas.

- Untuk distribusi dengan Developer ID certificate Anda:
  ```bash
  HERDY_SIGN_IDENTITY="Developer ID Application: Nama Anda (TEAMID)" ./scripts/build-dmg.sh
  ```
- Sertakan `HERDY_PROVISIONING_PROFILE=/path/Herdy.provisionprofile` untuk memakai Data Protection Keychain. Gunakan profil Developer ID untuk App ID `dev.herdy.app` dari tim penandatangan yang sama dan sertakan profil saat membuat build pembaruan. Herdy mengonfirmasi penyimpanan API key dengan Touch ID atau password Mac. Saat pertama kali dipakai, Herdy memindahkan API key lama ke Data Protection Keychain setelah macOS mengizinkan akses. macOS bisa menampilkan beberapa dialog selama migrasi. Setelah itu Herdy membaca kunci dari Data Protection Keychain selama Mac terbuka. Pembaruan DMG dari aplikasi harus mempertahankan identitas penandatanganan dan dukungan Data Protection Keychain. Build ad-hoc memakai login Keychain. Untuk mempertahankan identitas pengakses kredensial AI, ikuti langkah helper XPC di bawah.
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
herdy start my-api
herdy status my-api
herdy stop my-api
herdy serve
```

The desktop app and CLI share site process status when they use the same Herdy home.
Either can start or stop a site. If you start a site from the CLI, it streams logs in the
foreground until you press Ctrl+C or stop the site from the desktop app or another terminal.
The app continues to recognize these CLI sessions after an update. If a session started
before shared process status was introduced still holds the site's port, stop it with
Ctrl+C in its original terminal, then start the site from either interface.

## Varlock dan Herdy Assistant

Pada situs yang mengaktifkan Varlock, **Assistant → Diagnose** menjalankan validasi lokal tanpa memerlukan model atau API key. Setelah mengubah konfigurasi, klik **Diagnose** lagi. Gunakan hanya pada proyek tepercaya karena validasi dapat menjalankan resolver proyek.

Jika fitur site tools aktif, pertanyaan tentang environment dapat memanggil `diagnose_site`. Untuk situs terpilih, model menerima status dan sumber pemeriksaan, maksimal 32 nama variabel bermasalah yang berformat identifier standar, dan kategori masalah. Model tidak menjalankan Varlock melalui alat ini. Hasil berasal dari pemeriksaan lokal terakhir dalam percakapan atau kegagalan startup yang tersimpan. Nilai variabel, isi berkas, pesan mentah resolver dan log tidak disertakan dalam diagnosis Varlock. Tinjau sendiri log yang dilampirkan secara manual.

## Varlock (opsional per situs)

Di **Sites → pilih situs → Environment**, Herdy mencari `.env.schema` di root proyek dan CLI `varlock` di `node_modules/.bin` lalu PATH server. Gunakan proyek tepercaya karena CLI dan resolver dapat menjalankan kode. Versi yang diuji adalah Varlock 1.26.0.

1. Pasang [Varlock](https://varlock.dev/) bila diperlukan, misalnya `npm install -D varlock` pada proyek npm. Siapkan `.env.schema`, lalu pilih **Refresh**.
2. Klik **Validate** untuk memeriksa konfigurasi sekali. Tab hanya menampilkan nama variabel dan status hasil pemeriksaan terakhir. Jalankan lagi setelah mengubah berkas.
3. Aktifkan **Use Varlock on server start** lalu start atau restart server. Pilihan disimpan di Mac ini untuk situs tersebut dan secara default nonaktif. Gunakan perintah server biasa tanpa awalan `varlock run`.

Saat aktif, Herdy menjalankan `varlock run --inject vars --redact-stdout` dari root proyek sebelum shell server dan layanan pendamping. Jika validasi gagal, Varlock tidak menjalankan perintah proyek. Periksa log proses dan klik **Validate** untuk melihat variabel bermasalah. Redaksi output tidak mencakup berkas log aplikasi. Jangan menaruh rahasia di perintah server.

Fitur ini mendukung server pengembangan reverse proxy standar. PHP-FPM, situs statis, profil Native/Local Pilot, Docker Compose dan skrip terpisah di Terminal tidak dibungkus Varlock.

### Penyimpanan secret per proyek

Di **Sites → Environment**, aktifkan **Use Varlock on server start** dan **Manage secrets for this project**. Keduanya nonaktif secara default. Klik **Validate**, pilih nama yang ditandai sensitif oleh Varlock (misalnya deklarasi `# @sensitive @required` di atas `API_KEY=` di `.env.schema`), lalu pilih penyimpanan.

- **macOS Keychain** memakai `varlock keychain set` dengan akun unik di layanan `varlock`. Herdy menambahkan referensi `keychain(...)` ke `.env.local`.
- **Local encryption** memakai `varlock encrypt` dan menambahkan `varlock("local:...")` ke `.env.local`. Backend dipilih Varlock sesuai kemampuan perangkat. Simpan salinan pemulihan di tempat terpisah. Lihat [dokumentasi enkripsi lokal](https://varlock.dev/guides/local-encryption/).

Masukkan nilai satu baris (maksimal 4096 byte), klik **Add Secret…**, dan periksa lokasi CLI sebelum **Save**. Gunakan hanya CLI dan proyek tepercaya. Program tersebut menerima nilai melalui stdin. Aplikasi proyek dan proses pendamping menerima hasil resolusi saat dijalankan. Jangan commit `.env.local`. Klik **Validate** lagi dan restart server.

Editor hanya menambah entri baru. Tidak ada migrasi atau penghapusan otomatis untuk nilai lama di `.env`, `.env.local`, atau sumber lain. Periksa apakah sumber lain menimpa variabel yang sama. Menonaktifkan editor mempertahankan referensi dan item Keychain. Selama Varlock masih aktif, referensi tetap dapat diresolusi. Menonaktifkan Varlock juga mematikan editor.

## `herdy.toml` Example

Place an optional `herdy.toml` in any project root to customize domain, command, port, log files, or environment variables:

```toml
domain = "api.myapp.test"
https = true
command = "bun run --hot src/server.ts"
port = 4321
auto_start = true
log_files = ["logs/app.log", "storage/logs/worker.log"]
health_route = "/up" # Optional; empty string disables health checks

[env]
NODE_ENV = "development"
```

Open **Sites → Site Actions → Config Site…** to edit or create the project's `herdy.toml`. The editor shows effective values wherever the site has a local override. For a detected API port, it updates `APP_PORT` and `API_BASE_URL` together in `[env]`. Restart the site after changing its command, ports, or environment.

Herdy checks site health when it opens, when a site runtime starts, restarts, or stops, and one second after a **Start Services** or **Stop Services** operation finishes. If an automatic check returns **Unhealthy**, Herdy retries up to three times, waiting 3, 6, then 9 seconds after the preceding attempt. **Refresh Health Check** in the site detail runs a single attempt. Each HTTP request has a 5-second timeout. There is no periodic polling.

Changing the health route resets the indicator to pending until the next check. Set **Health Check → Route** in **Config Site…** or `health_route` in `herdy.toml`. By default, Herdy checks `/up` first and checks `/` if `/up` returns HTTP 404 or 410. The indicator is orange while pending, disabled, or when both default routes return HTTP 404 or 410. It is green for HTTP 2xx and red for other errors, including a missing explicitly configured route. Redirects are treated as unhealthy. HTTPS checks use the system certificate trust, so Caddy’s local CA must be trusted.


### Helper Keychain untuk build ad-hoc

Di Mac penerbit, jalankan `HERDY_INIT_CREDENTIAL_HELPER=1 ./scripts/bundle-app.sh` sekali. Kunci privat persetujuan build disimpan dalam login Keychain penerbit. Simpan penanda publik di `~/Library/Application Support/HerdyBuild/helper.json`. Build berikutnya di Mac ini otomatis menggunakan kunci yang sama. Saat menerbitkan build, pastikan sumber tepercaya dan pilih **Allow** bila macOS meminta izin membaca **Herdy local build signing key**. Jangan beri izin permanen untuk kunci penerbit.

Herdy memanggil layanan XPC khusus kredensial AI. Setiap sisi memeriksa identitas kode pihak lain. Persetujuan bertanda tangan di `Contents/CodeResources` mengikat kedua hash kode, khusus untuk bundle ad-hoc tanpa notarization. Updater menolak build dengan penerbit atau helper berbeda. Jika toolchain mengubah hash helper, build dihentikan. Jangan menghapus penanda atau kunci untuk melewati pemeriksaan ini.

Untuk kredensial AI lama, macOS dapat meminta izin saat **Herdy Credentials** pertama kali mengakses tiap item. Pilih **Always Allow** hanya untuk item AI yang sesuai. Mengunci Keychain, mengubah izin, atau mengganti helper dapat memunculkan dialog lagi. Aplikasi pengguna tidak memerlukan kunci privat penerbit.

Uji dua build sementara dengan `./scripts/credential-helper.sh --test`. Pengujian membuat lalu menghapus satu kredensial tiruan dan memastikan pemanggil yang diubah ditolak. Kunci uji hanya berada di memori.
