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
   (`Configure android-<target> -D__ANDROID_API__=<api> no-shared`) — OpenSSL
   wajib karena kode pool TLS (`ConnPool`/`BlozPool`/`ZcdPool`) dan
   `openssl/sha.h` (`ConnMiner`) menautkannya; tidak ada build tanpa OpenSSL.
2. Build tree xcb-v2 dengan `android.toolchain.cmake`,
   `-DBUILD_TESTING=OFF -DNO_LTO=ON -DOPENSSL_ROOT_DIR=<prefix>`. Flag
   `CMAKE_FIND_ROOT_PATH_MODE_*=BOTH` diperlukan supaya `find_package(OpenSSL)`
   menemukan prefix hasil build silang.
3. Salin `xcb` + `libsyscache.so` ke direktori assets.

Hasil: `android/app/build/outputs/apk/debug/app-debug.apk` (~5,6 MB).

## Jalankan

1. Install APK (`lim gradle attach-emulator <id>` atau `adb install`).
2. Isi **Pool** (default `eu.rplant.xyz:7170`) dan **Wallet**, tap
   **START MINING BLOZ**.
3. Log tampil di layar yang sama; tap **STOP** untuk berhenti.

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

## Batasan

- Hasil tambang per ponsel kecil (~$0.04–0.08/hari) dan perangkat akan panas;
  throttling termal menurunkan HR setelah ~10 menit.
- Belum ada auto-start saat boot dan belum ada penanganan Doze; untuk pemakaian
  lama, matikan optimasi baterai untuk aplikasi ini.
- Build arm64-v8a untuk ponsel sungguhan: `android/build-native.sh arm64-v8a 28 …`
  (ABI emulator saat ini x86_64).