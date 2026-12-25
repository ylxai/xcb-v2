# Runbook: APK Android (tanpa Termux)

`android/` adalah wrapper Gradle yang membungkus biner `xcb` + `libsyscache.so`
menjadi satu APK: install, isi wallet, tap Start, langsung menambang BLOZ.
Tidak butuh Termux — biner diekstrak ke `filesDir/miner/` dan dijalankan dari
foreground service (pola exec yang sama dengan Termux, terbukti di Android 15).

## Build

Butuh Android SDK + NDK + CMake. Di Limrun semuanya ada di Gradle sandbox
(`lim gradle build`), di mesin lokal cukup Android Studio/`sdkmanager`.

```bash
# dari root repo
android/build-native.sh x86_64 28 /tmp/xcb-assets   # opsional: uji native dulu
lim gradle build . --project-path android           # atau ./android/gradlew
```

`build-native.sh <abi> <api> <assets-out>`:

1. Build **OpenSSL statis** dengan toolchain NDK
   (`Configure android-<target> -D__ANDROID_API__=<api> no-shared no-tests
   no-ui-console no-zstd no-jitter`) — OpenSSL
   wajib karena kode pool TLS (`ConnPool`/`BlozPool`/`ZcdPool`) dan
   `openssl/sha.h` (`ConnMiner`) menautkannya; tidak ada build tanpa OpenSSL.
   `no-zstd`/`no-jitter` wajib: OpenSSL 3.5 mengaktifkan keduanya secara
   default dan menambahkan `-lzstd`/`-l:libjitterentropy.a` ke link statis,
   yang tidak ada di sysroot NDK.
2. Build tree xcb-v2 dengan `android.toolchain.cmake`,
   `-DBUILD_TESTING=OFF -DNO_LTO=ON -DOPENSSL_ROOT_DIR=<prefix>`. Flag
   `CMAKE_FIND_ROOT_PATH_MODE_*=BOTH` diperlukan supaya `find_package(OpenSSL)`
   menemukan prefix hasil build silang.
3. Salin `xcb` + `libsyscache.so` ke direktori assets.

Hasil: `android/app/build/outputs/apk/debug/app-debug.apk` (~5,6 MB).

Build lokal default hanya ABI `x86_64` (emulator). Untuk APK universal —
dipakai rilis — beri daftar ABI:

```bash
./android/gradlew -p android :app:assembleRelease -PxcbAbis=arm64-v8a,x86_64
```

Assets disusun per ABI (`<abi>/bin/xcb`, `<abi>/lib/libsyscache.so`); saat
runtime `MinerService` memilih direktori sesuai `Build.SUPPORTED_ABIS`
(arm64-v8a untuk ponsel, x86_64 untuk emulator) dan menolak perangkat lain
dengan pesan `ABI perangkat tidak didukung`.

## Rilis APK (GitHub Actions)

`.github/workflows/android-release.yml` membangun APK universal di runner
Ubuntu (NDK 27.3 + CMake bawaan image) dan menandatanganinya dengan keystore
dari empat secret repo:

| Secret | Isi |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | `base64 -w0` dari file `.jks` |
| `ANDROID_KEYSTORE_PASSWORD` | password store |
| `ANDROID_KEY_ALIAS` | alias kunci (`xcb`) |
| `ANDROID_KEY_PASSWORD` | password kunci (sama dengan store untuk PKCS12) |

Alur rilis:

- **Tag `v*`** → Release stabil berisi `bloz-miner-<versi>.apk` +
  `.sha256`. Job ini berjalan berdampingan dengan job tarball Linux di
  `ci.yml`; keduanya memakai `gh release create` dengan fallback
  `gh release upload --clobber`, jadi urutan balapan tidak masalah.
- **Push ke `main`** → prerelease rolling bertag `latest`; asetnya
  `bloz-miner-latest.apk` + `.sha256`, diganti (`--clobber`) tiap build.
  Update checker di app **melewati prerelease**, jadi build main tidak pernah
  ditawarkan sebagai update stabil.
- **Pull request** yang menyentuh `android/`, `src/`, `external/`, atau
  workflow ini → build validasi saja (tanpa rilis). PR tidak pernah menerima
  keystore: langkah signing hanya jalan pada push/tag, dan build yang akan
  menerbitkan APK **gagal** kalau secret keystore kosong. Tanda tangan
  diverifikasi terhadap fingerprint sertifikat rilis yang dipin di workflow.

`versionCode` = `GITHUB_RUN_NUMBER` dengan lantai 2 (default build lokal),
`versionName` = tag tanpa `v`, atau `0.0.<run>` untuk build main supaya
rilis stabil `v1.x` selalu terlihat lebih baru oleh update checker. Build
native di-cache lewat `actions/cache` (`build-android/`), jadi build
berikutnya hanya mengulang CMake incremental.

Keystore rilis disimpan **di luar repo** (mis.
`~/.android-keys/xcb-release.jks`, 0600) bersama `xcb-release.properties`;
password tidak boleh dicetak ke chat/log. Untuk memutar keystore, buat yang
baru lalu set ulang keempat secret — APK lama tidak bisa di-update oleh APK
ber-keystore baru (Android menolak tanda tangan berbeda; uninstall dulu).
APK **debug** juga memakai kunci debug, jadi memasang APK release di atas
instalasi debug perlu uninstall lebih dulu.


## Jalankan

1. Install APK (`lim gradle attach-emulator <id>` atau `adb install`).
2. Wizard 3 langkah: **Wallet** (tombol tempel dari clipboard) → **Pool & worker**
   (preset rplant EU/Asia/NA atau pool.bloz.org; worker default dari nama
   perangkat) → **Threads** (otomatis). Ringkasan menampilkan wallet, pool,
   worker, dan threads sebelum mulai.
3. Tap **Mulai mining**. Dashboard menampilkan HR besar, share/ditolak, uptime,
   pool + worker, dan tombol Stop.
4. Tab **Ringkasan** berisi event penting (login, dataset siap, share, error);
   tab **Log mentah** menampilkan ekor 64 KB terakhir log (file `miner.log`
   sendiri menyimpan sampai 1 MB sebelum rotasi ke `miner.log.1`). Ikon gerigi
   membuka Pengaturan.
5. Notifikasi persisten menampilkan `HR · share · uptime` dengan aksi **Stop**.
6. Di Pengaturan: ganti pool/worker/threads, toggle **Mulai otomatis saat boot**
   (default mati), dan **Cek update** (GitHub Releases; hanya rilis yang punya
   aset `.apk` yang dianggap update).

Konfigurasi disimpan di `SharedPreferences`, jadi buka app berikutnya langsung
ke dashboard; tombol "Ganti wallet / jalankan ulang wizard" menghentikan mining
lalu mengulang wizard. Wallet juga bisa diedit langsung di Pengaturan; menyimpan
pengaturan saat mining aktif otomatis me-restart sesi dengan konfigurasi baru.

## Mode tersembunyi & latar belakang

- Pengaturan → **Sembunyikan ikon aplikasi (mode tersembunyi)** mematikan
  activity-alias `.Launcher` (`setComponentEnabledSetting`, `DONT_KILL_APP`)
  sehingga ikon hilang dari launcher tanpa menghentikan mining. `MainActivity`
  tetap aktif: buka lewat notifikasi atau
  `adb shell am start -n com.xcb.miner/.MainActivity`.
- Pengaturan menampilkan status **Optimasi baterai** dan tombol untuk membuka
  dialog pengecualian Doze (`ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`).
- Notifikasi persisten menampilkan `HR · share · uptime · worker`; aksi Stop
  tetap tersedia.

## Keandalan (tidak berhenti diam-diam)

- Flag `mining_desired` disimpan saat user memulai mining dan baru dibersihkan
  oleh Stop eksplisit. Kalau proses `xcb` keluar sendiri (network/pool/fatal),
  service tetap foreground dan me-restart proses dengan backoff 5 s → 10 s →
  20 s → 40 s → 60 s (reset setelah sesi pernah mencapai HR). Status dan alasan
  exit tampil di dashboard (`MENYAMBUNG`, `Restart dalam N dtk · error`) dan di
  notifikasi.
- `WatchdogReceiver` (AlarmManager `setAndAllowWhileIdle`, tiap 10 menit)
  menghidupkan lagi service bila dibunuh sistem/OEM selama `mining_desired`
  masih true. Service juga `START_STICKY`, menangani `onTaskRemoved`, dan
  `BootReceiver` memulai ulang setelah reboot (bila autostart) atau setelah APK
  di-update (`MY_PACKAGE_REPLACED`, bila `mining_desired`; upgrade dari versi
  lama yang belum punya flag itu dianggap lanjut menambang selama setup selesai).
- Proses yang hidup tapi tidak mengeluarkan output atau tidak mencapai baris
  HR sama sekali selama 5 menit (hang/macet) dimatikan lalu di-restart lewat
  jalur backoff yang sama; watchdog internal mengecek tiap 60 detik.
- Biner `xcb` + `libsyscache.so` hanya diekstrak ulang saat pertama kali atau
  setelah APK di-update (penanda `.assets`), jadi auto-restart tidak menyalin
  ulang biner tiap percobaan.

## Kontrol jarak jauh (arm)

`ControlReceiver` exported menerima broadcast eksplisit:

```sh
am broadcast -n com.xcb.miner/.ControlReceiver -a com.xcb.miner.CONTROL --es cmd start \
    --es wallet bz1... --es pool eu.rplant.xyz:7170 \
    --es worker bloz-n1 --es threads 6 --ez autostart true --ez hidden true
am broadcast -n com.xcb.miner/.ControlReceiver -a com.xcb.miner.CONTROL --es cmd status
am broadcast -n com.xcb.miner/.ControlReceiver -a com.xcb.miner.CONTROL --es cmd stop
am broadcast -n com.xcb.miner/.ControlReceiver -a com.xcb.miner.CONTROL --es cmd config --es pool pool.bloz.org:3334
am broadcast -n com.xcb.miner/.ControlReceiver -a com.xcb.miner.CONTROL --es cmd hidden --ez hidden false
```

- `cmd`: `start` | `restart` | `stop` | `config` | `status` | `hidden`.
  `start`/`restart` menyimpan argumen yang diberikan (sisanya memakai config
  lama), memvalidasi wallet/pool/worker/threads, lalu menjalankan service.
  `config` menyimpan saja (me-restart bila mining sedang jalan). `stop`
  membersihkan `mining_desired` dan membatalkan watchdog.
- Hasil broadcast dikembalikan sebagai JSON status di result data (`am
  broadcast` mencetak `data="..."`); argumen tidak valid → `result=1` +
  `ERROR: ...`.
- Status yang sama ditulis atomik ke
  `/sdcard/Android/data/com.xcb.miner/files/status.json`
  (`getExternalFilesDir`), diperbarui tiap baris HR (10 dtk) dan tiap perubahan
  state. Field utama: `state` (`STOPPED`/`STARTING`/`MINING`/`RESTARTING`/
  `ERROR`), `running`, `hr`, `found`, `rejected`, `pid`, `started_at`,
  `uptime_ms`, `restarts`, `last_exit`, `last_error`, `next_retry_at`,
  `last_hr_at`, `pool`, `worker`, `threads`, `desired`, `hidden`,
  `autostart`, `battery_whitelisted`, `version`, `updated_at`. Field `wallet`
  tidak ditulis ke file eksternal (hanya ada di hasil broadcast).
- Receiver ini exported supaya bisa dipanggil `adb shell`, tetapi diproteksi
  `android:permission="android.permission.DUMP"`: hanya pemegang permission itu
  (adb shell, root, sistem) yang bisa mengirim; broadcast dari aplikasi biasa
  ditolak AMS. Jangan memakai `getSentFromUid()` untuk ini — `am broadcast`
  dari shell tidak membagikan identitas pengirim (INVALID_UID di Android 15).

## Performa & log

- `miner.log` append-only antar sesi dengan rotasi ke `miner.log.1` saat
  melewati 1 MB; alasan crash sesi sebelumnya tidak hilang saat auto-restart.
- Dashboard membaca log secara inkremental (hanya byte baru, tampilan dibatasi
  ekor 64 KB terakhir; rotasi dideteksi dari inode file) dan mem-parse baris
  baru dengan `LogParser.Accumulator`, bukan membaca + mem-parse seluruh file
  tiap detik.
- Pengaturan → **Salin log miner ke clipboard** menyalin 200 KB terakhir.
- Worker default = model perangkat + 8 hex (32 bit) dari `ANDROID_ID`; worker
  default lama yang hanya berisi model dimigrasikan otomatis ke format baru.

Field **Threads** (kosong = auto) memaksa jumlah thread lewat `-t N`. Ini yang
menyelamatkan perangkat yang kuota cgroup-nya tidak terbaca dari dalam app:
kuota bisa berada di atas cgroup namespace root, sehingga `cpu.max` tidak
terlihat dan default jadi sejumlah CPU yang terlihat (mis. 16 thread di kuota
6 core → oversubscribe, HR jatuh ke sepertiganya). Saat auto dan kuota tidak
terbaca, miner mengukur paralelisme aktual prosesnya sendiri (probe 200 ms)
dan membatasi thread ke angka itu; log menulis
`[Config] threads=N (paralelisme terukur ...)`.

Konfigurasi diteruskan ke biner sebagai flag:
`xcb -a bloz -o <pool> -u <wallet> --worker <worker> --ui=log`.

## Keputusan desain yang tidak boleh dilupakan

- **`targetSdkVersion 28` disengaja.** APK yang menarget API 29+ dilarang
  `mmap PROT_WRITE|PROT_EXEC`, sedangkan JIT RandomX membutuhkannya. Karena APK
  ini di-sideload (Play Store melarang penambang crypto di perangkat), target 28
  masih bisa dipasang dan JIT tetap hidup — sama seperti Termux.
- **`LD_LIBRARY_PATH` wajib** diarahkan ke direktori hasil ekstrak: linker
  bionic tidak selalu menghormati RPATH `$ORIGIN`.
- **`HOME` diset ke `filesDir`** supaya pencarian `pool.cfg` tidak salah jalur.
- **Default thread dibatasi kuota cgroup** (`src/CpuQuota.hpp`): di emulator
  terbukti `threads=6 (kuota cgroup 6 core lebih kecil dari 20 CPU yang terlihat)`.
- **Hugepages tetap mustahil** tanpa root; `--thp=auto` (default di Android)
  meminta kernel meng-collapse dataset ke THP.

## Bukti terakhir (2026-12-06, emulator Limrun Android 15 x86_64)

- Build APK di sandbox Limrun, install, jalankan dari UI — tanpa Termux.
- `login pool OK (eu.rplant.xyz:7170)`, `Dataset siap (FAST, regular pages)`
  (2080 MB, ~5 detik).
- HR stabil **~2,95–3,5 kH/s** pada 6 thread selama ~3,5 menit (baseline Termux
  di perangkat yang sama: 2,6–3,0 kH/s).
- **4 share ditemukan, 0 ditolak**; pool terus mengirim job (diff berganti
  200145 → 100072 saat tinggi naik).

**2026-12-08 — UI baru (wizard + dashboard) di emulator as-south1:** wizard
3 langkah terisi dari konfigurasi lama, `Mulai mining` → dashboard
`MINING`, HR **3.078–3.188 H/s** (6 thread, `Dataset siap` 5,7 dtk), counter
`3 share · 0 ditolak · 1 mnt`, tab Ringkasan/Log mentah berfungsi, Pengaturan
menampilkan wallet/pool/worker/threads/auto-start, dan "Cek update" menjawab
`Sudah versi terbaru.` (belum ada rilis ber-APK). Pool mencatat worker
`apk-south2` dengan `last_share` baru.

## Batasan

- Hasil tambang per ponsel kecil (~$0.04–0.08/hari) dan perangkat akan panas;
  throttling termal menurunkan HR setelah ~10 menit.
- Auto-start saat boot tersedia sebagai toggle (default mati). Doze tetap
  berlaku; kecualikan aplikasi dari optimasi baterai (tombol di Pengaturan)
  untuk pemakaian lama. Mode tersembunyi hanya menyembunyikan ikon launcher —
  notifikasi foreground tetap tampil karena diwajibkan Android.
- Build arm64-v8a untuk ponsel sungguhan: pakai APK universal dari release
  (berisi arm64-v8a + x86_64), atau `android/build-native.sh arm64-v8a 28 …`
  untuk build manual.