# HikLens

**HikLens** is a unified, single-codebase **Flutter** application for **Windows, Linux, Steam Deck, Android** (and iOS-ready) to monitor and play back Hikvision DVR and NVR cameras.

---

## Key Features

1. **Unified Multi-Platform Video Engines**:
   - **RTSP (Hardware Decode)** *(default)*: Powered by `media_kit` (`libmpv`) with low-latency RTSP-over-TCP and native hardware decoding (`d3d11va` on Windows, `vaapi` on Linux/Steam Deck, `MediaCodec` on Android, `VideoToolbox` on iOS).
   - **HTTP Snapshot (Fast)**: Pure-Dart persistent RFC 2617 HTTP Digest (MD5/SHA-256 with preemptive nonce caching) polling `/ISAPI/Streaming/channels/{ch}01/picture` at selectable FPS (`5`, `10`, `15`, `30`).
   - **Hikvision SDK (Encrypted Stream — Linux optional)**: Uses the separately installed official Linux `HCNetSDK` & `PlayCtrl` via the local C++ stream helper (`hikvision-sdk/sdk_stream_test.cpp`).

2. **Adaptive Responsive UI (Desktop & Mobile)**:
   - **Desktop / Steam Deck**: Full toolbar (camera selector, grid picker, video engine, quality, FPS, snapshot, MP4 recording, DVR recordings playback, external `ffplay`, events drawer, settings, fullscreen) + docked Activity & Motion sidebar + keyboard hotkeys (`0`/`G`, `1`–`9`, Arrows, `Enter`, `Space`, `S`, `R`, `P`, `F`/`F11`, `Esc`).
   - **Android / Mobile**: Compact Material 3 app bar + quick-control filter chips, portrait/landscape adaptive camera grid, tap to focus with pinch-to-zoom, and modal Activity & Motion bottom sheet.

3. **Real-Time Motion Detection (`AlertStream`)**:
   - Streams `/ISAPI/Event/notification/alertStream` XML motion events (`VMD` / `motion` / `Motion alarm`), flashes a red border and `MOTION` badge on the active camera tile, logs timestamped events, and supports **Save Snapshot on Motion**.

4. **Snapshots, MP4 Recording, & DVR Recordings Playback**:
   - **Snapshots**: Saved via Android `MediaStore` (`Pictures/HikLens`) on Android and to `Pictures/HikLens` (or a custom folder in Settings) on Windows/Linux.
   - **MP4 Recording & External HQ RTSP** *(Desktop)*: Uses host `ffmpeg` / `ffplay` (VA-API on Linux, D3D11VA on Windows).
   - **DVR Recordings Playback** *(Linux optional SDK)*: Search DVR segments by camera and date/time range and watch directly inside HikLens with speed control (`0.25x`–`4x`), timeline seeking, OSD timestamp, and snapshot capture.

5. **Steam Deck & SteamOS Integration**:
   - Auto-detects Steam Deck (`Jupiter` / `Galileo`) and Gamescope Gaming Mode, reads Linux `/dev/input/js*` controllers, triggers the Steam On-Screen Keyboard (`steam://open/keyboard`), and registers HikLens directly into Steam's binary `shortcuts.vdf` (`--add-to-steam` or Settings → **Add to Steam Library**).

---

## Development & Building

### Prerequisites
- [Flutter SDK](https://docs.flutter.dev/get-started/install) (stable channel, Dart 3.10+)
- **Linux desktop**: `clang`, `cmake`, `ninja-build`, `pkg-config`, `libgtk-3-dev`, `liblzma-dev`, `libmpv-dev`, `mpv`
- **Windows desktop**: Visual Studio 2022 / Build Tools with **Desktop development with C++**
- **Android**: Android SDK (API 26+) & JDK 17/21

### Run & Test
```bash
flutter pub get
flutter analyze
flutter test

# Run on current desktop OS (Windows or Linux)
flutter run -d windows
flutter run -d linux

# Build release packages
flutter build windows --release
flutter build linux --release
flutter build apk --release --build-name=1.0.0 --build-number=10000
```

---

## Packaging & Distribution

On version tags (`v*`), [`.github/workflows/build-packages.yml`](./.github/workflows/build-packages.yml) builds and attaches all release assets to a GitHub Release:
- **Android APK (`HikLens-v*.apk`)**: Configured for [**rwStore**](https://github.com/rwnicholas/rwStore/blob/main/PUBLISHING_GUIDE.md) with `applicationId = "io.github.rwnicholas.hiklens"`, SemVer `versionCode = major * 10000 + minor * 100 + patch`, and persistent keystore signing via `KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, and `KEY_PASSWORD`.
- **Windows (`HikLens-v*-windows-x64.zip`)**: Portable x64 release bundle.
- **Linux AppImage (`HikLens-v*-x86_64.AppImage`)** & **FlatPark** automatic update notification.
- **Linux Flatpak (`HikLens-v*.flatpak`)**.

---

## License

This project is licensed under the [MIT License](./LICENSE).
