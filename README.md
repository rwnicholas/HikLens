# HikLens

**HikLens** is a unified, single-codebase **Flutter** application for **Windows, Linux, and Android** (plus iOS-ready) to monitor and play back Hikvision DVR and NVR cameras.

---

## Unified Features (Windows, Linux, Android, & iOS)

1. **Multi-Platform Video Engines**:
   - **RTSP (Hardware Decode)** *(default)*: Powered by `media_kit` (`libmpv`) with low-latency RTSP-over-TCP and native hardware decoding (`d3d11va` on Windows, `vaapi` on Linux, `MediaCodec` on Android, `VideoToolbox` on iOS).
   - **HTTP Snapshot (Fast)**: Pure-Dart persistent RFC 2617 HTTP Digest (MD5/SHA-256 with preemptive nonce caching) polling `/ISAPI/Streaming/channels/{ch}01/picture` at selectable FPS (`5`, `10`, `15`, `30`).
   - **Hikvision SDK (Encrypted Stream — optional Linux backend)**: Uses the separately installed official Linux `HCNetSDK` & `PlayCtrl` via the local C++ helper (`hikvision-sdk/sdk_stream_test.cpp`) for DVRs with stream encryption enabled.

2. **DVR Recordings Search & Playback Everywhere**:
   - Search DVR recordings by camera and date/time range via Hikvision **ISAPI (`/ISAPI/ContentMgmt/search`)** over HTTP Digest and play back directly in-app via `media_kit` RTSP with timeline seeking, speed controls (`0.25x`–`4x`), pause/resume, and snapshots — no vendor SDK required.
   - On Linux, users with encrypted DVRs can also switch the Recordings dialog to the optional **Hikvision SDK** backend.

3. **Live MP4 Video Recording & Instant Snapshots Everywhere**:
   - **MP4 Recording**: Records live RTSP streams directly to `.mp4` via `media_kit` (`libmpv` `stream-record`) — no external `ffmpeg` binary required — saved to `Movies/HikLens/` on Android (`MediaStore`) and `Videos/HikLens/` on Windows/Linux.
   - **Snapshots**: Saved to `Pictures/HikLens/` via Android `MediaStore` on Android and `~/Pictures/HikLens/` on Windows/Linux.

4. **Real-Time Motion Detection (`AlertStream`)**:
   - Streams `/ISAPI/Event/notification/alertStream` XML motion events (`VMD` / `motion` / `Motion alarm`), flashes a red border and `MOTION` badge on the active camera tile, logs timestamped events, and supports **Save Snapshot on Motion**.

5. **Unified Responsive UI & Fullscreen**:
   - Same core actions across Mobile and Desktop: Pause/Resume, Snapshot, Record MP4, DVR Recordings Playback, Camera Grid Picker, Motion Events, Fullscreen (`window_manager` on Desktop, immersive sticky fullscreen on Android/iOS), and Settings.
   - Desktop hotkeys: `0`/`G` Grid, `1`–`9` Focus camera, Arrows navigate, `Enter` Zoom, `Space` Pause, `S` Snapshot, `R` Record MP4, `P` Recordings, `F`/`F11` Fullscreen, `Esc` Back/Exit.

---

## Development & Building

```bash
flutter pub get
flutter analyze
flutter test

# Run locally
flutter run -d windows
flutter run -d linux

# Build release packages
flutter build windows --release
flutter build linux --release
flutter build apk --release --build-name=2.0.0 --build-number=20000
```

---

## Packaging & Distribution

On version tags (`v*`), [`.github/workflows/build-packages.yml`](./.github/workflows/build-packages.yml) builds and publishes:
- **Android APK (`HikLens-v*.apk`)**: Configured for [**rwStore**](https://github.com/rwnicholas/rwStore/blob/main/PUBLISHING_GUIDE.md) (`applicationId = "io.github.rwnicholas.hiklens"`, SemVer `versionCode = major * 10000 + minor * 100 + patch`, persistent `KEYSTORE_BASE64` signing with debug fallback).
- **Windows (`HikLens-v*-windows-x64.zip`)**: Portable x64 release bundle.
- **Linux AppImage (`HikLens-v*-x86_64.AppImage`)** & **FlatPark** (`org.freedesktop.Platform//26.08` extra-data Flatpak, UI-verified in CI before release).

---

## License

This project is licensed under the [MIT License](./LICENSE).
