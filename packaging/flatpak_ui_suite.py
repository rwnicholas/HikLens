#!/usr/bin/env python3
"""Exhaustive real-UI end-to-end automation suite for the installed HikLens
Flatpak / FlatPark sandbox (org.freedesktop.Platform//26.08).

Drives the REAL release Flatpak window via real X11 mouse/keyboard events
(`xdotool`), using the opt-in localhost UI automation bridge ONLY for live
widget geometry lookup, state assertions, and Flutter error/overflow detection.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path


def pick_free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def http_json(url: str, method: str = "GET", body: dict | None = None, timeout: float = 5.0) -> dict:
    data = json.dumps(body).encode("utf-8") if body is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


class FlatpakUiDriver:
    def __init__(
        self,
        app_id: str,
        auto_port: int,
        dvr_http_port: int,
        dvr_rtsp_port: int,
        screenshot_dir: Path,
        log_path: Path,
    ) -> None:
        self.app_id = app_id
        self.auto_port = auto_port
        self.base_url = f"http://127.0.0.1:{auto_port}"
        self.dvr_http_port = dvr_http_port
        self.dvr_rtsp_port = dvr_rtsp_port
        self.screenshot_dir = screenshot_dir
        self.log_path = log_path
        self.proc: subprocess.Popen | None = None
        self.win_id: str = ""
        self._log_file = None

    def launch(self, extra_env: dict[str, str] | None = None) -> None:
        self.stop()
        self._log_file = open(self.log_path, "ab")
        cmd = [
            "flatpak",
            "run",
            "--nosocket=wayland",
            "--socket=x11",
            "--env=GDK_BACKEND=x11",
            "--env=LIBGL_ALWAYS_SOFTWARE=1",
            f"--env=HIKLENS_AUTOMATION_PORT={self.auto_port}",
        ]
        for k, v in (extra_env or {}).items():
            cmd.append(f"--env={k}={v}")
        cmd.append(self.app_id)

        env = os.environ.copy()
        env.pop("WAYLAND_DISPLAY", None)
        env["XDG_SESSION_TYPE"] = "x11"
        self.proc = subprocess.Popen(cmd, stdout=self._log_file, stderr=subprocess.STDOUT, env=env)

        # Wait for both X11 window and automation bridge health
        deadline = time.monotonic() + 25.0
        bridge_ready = False
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(f"Flatpak exited early with code {self.proc.returncode}")
            if not bridge_ready:
                try:
                    if http_json(f"{self.base_url}/health", timeout=1.0).get("ok"):
                        bridge_ready = True
                except Exception:
                    pass
            if not self.win_id:
                res = subprocess.run(
                    ["xdotool", "search", "--onlyvisible", "--name", "HikLens"],
                    capture_output=True,
                    text=True,
                )
                lines = [ln.strip() for ln in res.stdout.splitlines() if ln.strip()]
                if lines:
                    self.win_id = lines[0]
            if bridge_ready and self.win_id:
                break
            time.sleep(0.25)

        if not bridge_ready or not self.win_id:
            raise RuntimeError(
                f"Flatpak did not become ready (bridge={bridge_ready}, win_id={self.win_id!r})"
            )
        subprocess.run(["xdotool", "windowfocus", "--sync", self.win_id], capture_output=True)
        time.sleep(0.6)

    def stop(self) -> None:
        if self.proc is not None and self.proc.poll() is None:
            subprocess.run(["flatpak", "kill", self.app_id], capture_output=True)
            self.proc.terminate()
            try:
                self.proc.wait(timeout=6)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=3)
        self.proc = None
        self.win_id = ""
        if self._log_file is not None:
            try:
                self._log_file.close()
            except OSError:
                pass
            self._log_file = None

    def state(self) -> dict:
        return http_json(f"{self.base_url}/state")

    def widgets(self, all_routes: bool = False) -> list[dict]:
        suffix = "?all=1" if all_routes else ""
        return http_json(f"{self.base_url}/widgets{suffix}")["widgets"]

    def dvr_stats(self) -> dict:
        return http_json(f"http://127.0.0.1:{self.dvr_http_port}/_control/stats")

    def trigger_motion(self, channel: int = 1) -> dict:
        return http_json(
            f"http://127.0.0.1:{self.dvr_http_port}/_control/trigger_motion?channel={channel}",
            method="POST",
            body={},
        )

    def window_geom(self) -> tuple[int, int, int, int]:
        out = subprocess.check_output(
            ["xdotool", "getwindowgeometry", "--shell", self.win_id], text=True
        )
        kv = {}
        for line in out.splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                kv[k.strip()] = int(v.strip())
        return kv.get("X", 0), kv.get("Y", 0), kv.get("WIDTH", 1280), kv.get("HEIGHT", 780)

    def wait_until(self, predicate, timeout: float = 15.0, interval: float = 0.25, desc: str = "condition"):
        deadline = time.monotonic() + timeout
        last_err = None
        while time.monotonic() < deadline:
            if self.proc is not None and self.proc.poll() is not None:
                raise RuntimeError(f"Flatpak crashed while waiting for {desc} (code {self.proc.returncode})")
            try:
                val = predicate()
                if val:
                    return val
            except Exception as err:
                last_err = err
            time.sleep(interval)
        raise AssertionError(f"Timed out after {timeout}s waiting for {desc} (last_err={last_err})")

    @staticmethod
    def _clean_text(raw: str | None) -> str:
        if not raw:
            return ""
        # Strip Material Icon PUA codepoints and collapse whitespace
        cleaned = "".join(ch for ch in raw if not (0xE000 <= ord(ch) <= 0xF8FF))
        cleaned = " ".join(cleaned.split())
        # Collapse exact "X X" duplication from older RichText traversal if present
        half = len(cleaned) // 2
        if len(cleaned) >= 3 and len(cleaned) % 2 == 1 and cleaned[half] == " ":
            if cleaned[:half] == cleaned[half + 1 :]:
                cleaned = cleaned[:half]
        return cleaned

    def find_widget(
        self,
        *,
        wtype: str | tuple[str, ...] | None = None,
        text: str | None = None,
        text_contains: str | None = None,
        tooltip: str | None = None,
        tooltip_contains: str | None = None,
        label: str | None = None,
        value: str | None = None,
        index: int = 0,
        all_routes: bool = False,
    ) -> dict | None:
        types = (wtype,) if isinstance(wtype, str) else wtype
        matches = []
        for w in self.widgets(all_routes=all_routes):
            if types and w.get("type") not in types:
                continue
            wtext = self._clean_text(w.get("text"))
            if text is not None and wtext != text:
                continue
            if text_contains is not None and text_contains not in wtext:
                continue
            if tooltip is not None and w.get("tooltip") != tooltip:
                continue
            if tooltip_contains is not None and tooltip_contains not in (w.get("tooltip") or ""):
                continue
            if label is not None and w.get("label") != label:
                continue
            if value is not None and str(w.get("value")) != value:
                continue
            matches.append(w)
        if index < 0:
            return matches[index] if abs(index) <= len(matches) else None
        return matches[index] if index < len(matches) else None

    def wait_widget(self, timeout: float = 10.0, **kwargs) -> dict:
        return self.wait_until(
            lambda: self.find_widget(**kwargs),
            timeout=timeout,
            desc=f"widget {kwargs}",
        )

    def scroll_to(self, *, text: str | None = None, label: str | None = None, tooltip: str | None = None) -> None:
        payload = {}
        if text is not None:
            payload["text"] = text
        if label is not None:
            payload["label"] = label
        if tooltip is not None:
            payload["tooltip"] = tooltip
        http_json(f"{self.base_url}/scroll_to", method="POST", body=payload)
        time.sleep(0.2)

    def click_widget(self, **kwargs) -> dict:
        w = self.wait_widget(**kwargs)
        wx, wy, _, _ = self.window_geom()
        cx = wx + w["rect"]["cx"]
        cy = wy + w["rect"]["cy"]
        subprocess.run(["xdotool", "mousemove", "--sync", str(cx), str(cy)], check=True)
        time.sleep(0.05)
        subprocess.run(["xdotool", "click", "1"], check=True)
        time.sleep(0.25)
        return w

    def double_click_widget(self, **kwargs) -> dict:
        w = self.wait_widget(**kwargs)
        wx, wy, _, _ = self.window_geom()
        cx = wx + w["rect"]["cx"]
        cy = wy + w["rect"]["cy"]
        subprocess.run(["xdotool", "mousemove", "--sync", str(cx), str(cy)], check=True)
        time.sleep(0.05)
        subprocess.run(["xdotool", "click", "--repeat", "2", "--delay", "80", "1"], check=True)
        time.sleep(0.35)
        return w

    def fill_text_field(self, label: str, value: str) -> None:
        self.scroll_to(label=label)
        self.click_widget(wtype="TextField", label=label)
        subprocess.run(["xdotool", "key", "--clearmodifiers", "ctrl+a"], check=True)
        time.sleep(0.05)
        subprocess.run(["xdotool", "key", "--clearmodifiers", "BackSpace"], check=True)
        time.sleep(0.05)
        if value:
            subprocess.run(
                ["xdotool", "type", "--delay", "8", "--clearmodifiers", "--", value],
                check=True,
            )
        time.sleep(0.15)

    def press_key(self, key: str, pause: float = 0.25) -> None:
        subprocess.run(["xdotool", "key", "--window", self.win_id, key], check=True)
        time.sleep(pause)

    def resize_window(self, width: int, height: int) -> None:
        subprocess.run(["xdotool", "windowsize", "--sync", self.win_id, str(width), str(height)], check=True)
        time.sleep(0.5)

    def screenshot(self, filename: str) -> None:
        if shutil.which("import"):
            subprocess.run(
                ["import", "-window", self.win_id, str(self.screenshot_dir / filename)],
                check=False,
            )

    def assert_no_errors(self, stage: str) -> None:
        st = self.state()
        errs = st.get("errors") or []
        if errs:
            raise AssertionError(f"Flutter framework error(s) detected at [{stage}]: {errs}")


def list_files(pattern: str) -> set[str]:
    return set(glob.glob(pattern))


def wait_new_file(pattern: str, before: set[str], timeout: float = 10.0, min_bytes: int = 500) -> Path:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        after = list_files(pattern) - before
        for candidate in sorted(after):
            p = Path(candidate)
            if p.exists() and p.stat().st_size >= min_bytes:
                return p
        time.sleep(0.2)
    raise AssertionError(f"No new file >= {min_bytes}B matching {pattern} within {timeout}s")


def verify_mp4_with_ffprobe(path: Path) -> dict:
    out = subprocess.check_output(
        [
            "ffprobe",
            "-v",
            "error",
            "-show_entries",
            "format=duration,size:stream=codec_name,width,height",
            "-of",
            "json",
            str(path),
        ],
        text=True,
    )
    info = json.loads(out)
    streams = info.get("streams") or []
    fmt = info.get("format") or {}
    video_streams = [s for s in streams if s.get("codec_name") == "h264"]
    if not video_streams:
        raise AssertionError(f"MP4 {path} has no H.264 stream: {info}")
    vs = video_streams[0]
    dur = float(fmt.get("duration") or 0)
    size = int(fmt.get("size") or 0)
    if vs.get("width") != 640 or vs.get("height") != 360:
        raise AssertionError(f"Unexpected MP4 resolution: {vs}")
    if dur <= 0.3 or size < 10000:
        raise AssertionError(f"Unexpected MP4 duration/size: dur={dur}, size={size}")
    return {"codec": vs["codec_name"], "width": vs["width"], "height": vs["height"], "duration": dur, "size": size}


def select_dropdown_item(drv: FlatpakUiDriver, dropdown_tooltip: str, item_text: str) -> None:
    drv.click_widget(wtype="Tooltip", tooltip=dropdown_tooltip)
    time.sleep(0.25)
    drv.click_widget(wtype="DropdownMenuItem", text=item_text)
    time.sleep(0.3)


def run_suite(args: argparse.Namespace) -> None:
    pictures_dir = Path.home() / "Pictures" / "HikLens"
    videos_dir = Path.home() / "Videos" / "HikLens"
    pictures_dir.mkdir(parents=True, exist_ok=True)
    videos_dir.mkdir(parents=True, exist_ok=True)

    auto_port = pick_free_port()
    drv = FlatpakUiDriver(
        app_id=args.app_id,
        auto_port=auto_port,
        dvr_http_port=args.dvr_http_port,
        dvr_rtsp_port=args.dvr_rtsp_port,
        screenshot_dir=Path(args.screenshot_dir),
        log_path=Path(args.log_file),
    )

    def step(name: str) -> None:
        print(f"\n--- {name} ---", flush=True)

    try:
        # =====================================================================
        # [01] First-run unconfigured onboarding & unconfigured guard
        # =====================================================================
        step("[01/14] First-run Onboarding & Unconfigured Recording Guard")
        drv.launch()
        drv.wait_widget(wtype="Text", text="Configure your Hikvision DVR")
        drv.wait_widget(wtype="FilledButton", text="Open Settings")
        drv.wait_widget(wtype="Text", text="DVR not configured")
        drv.screenshot("01_onboarding.png")

        drv.press_key("r", pause=0.4)
        drv.wait_until(
            lambda: drv.state()["runtime"]["lastToast"] == "Configure your DVR before recording.",
            timeout=5.0,
            desc="unconfigured record guard toast",
        )
        drv.assert_no_errors("01_onboarding")
        print("OK: Onboarding screen & unconfigured recording guard verified.")

        # =====================================================================
        # [02] Settings Dialog — all validations, visibility toggles, SDK check & save
        # =====================================================================
        step("[02/14] Settings Dialog: Validation Guards, Visibility Toggles, SDK Verify & Save")
        drv.click_widget(wtype="FilledButton", text="Open Settings")
        drv.wait_widget(wtype="Text", text="DVR & Stream Settings")

        # 2a. Empty IP validation
        drv.click_widget(wtype="FilledButton", text="Save")
        drv.wait_widget(wtype="Text", text="DVR IP address is required.")

        # 2b. Invalid HTTP port validation
        drv.fill_text_field("DVR IP / Hostname", "127.0.0.1")
        drv.fill_text_field("HTTP Port", "99999")
        drv.click_widget(wtype="FilledButton", text="Save")
        drv.wait_widget(wtype="Text", text="HTTP port must be between 1 and 65535.")

        # 2c. Invalid RTSP port validation
        drv.fill_text_field("HTTP Port", str(args.dvr_http_port))
        drv.fill_text_field("RTSP Port", "0")
        drv.click_widget(wtype="FilledButton", text="Save")
        drv.wait_widget(wtype="Text", text="RTSP port must be between 1 and 65535.")

        # 2d. Invalid duplicate channels validation
        drv.fill_text_field("RTSP Port", str(args.dvr_rtsp_port))
        drv.fill_text_field("Channels (comma-separated)", "1,1")
        drv.click_widget(wtype="FilledButton", text="Save")
        drv.wait_widget(wtype="Text", text="Channels must be unique positive numbers (e.g. 1,2,3,4).")

        # 2e. Valid channels + credentials + password visibility toggle
        drv.fill_text_field("Channels (comma-separated)", "1,2,3,4")
        drv.fill_text_field("Username", "admin")
        drv.fill_text_field("Password", "secret")

        pwd_before = drv.wait_widget(wtype="TextField", label="Password")
        assert pwd_before["obscureText"] is True, "Password should start obscured"
        drv.click_widget(wtype="IconButton", tooltip="Toggle password visibility")
        pwd_shown = drv.wait_widget(wtype="TextField", label="Password")
        assert pwd_shown["obscureText"] is False, "Password should become visible"
        assert pwd_shown["value"] == "secret", f"Expected 'secret', got {pwd_shown['value']!r}"
        drv.click_widget(wtype="IconButton", tooltip="Toggle password visibility")
        assert drv.wait_widget(wtype="TextField", label="Password")["obscureText"] is True

        # 2f. Linux SDK section: verification visibility toggle + Build & Verify empty/invalid dir
        drv.scroll_to(label="Streaming Verification Code")
        drv.click_widget(wtype="IconButton", tooltip="Toggle verification code visibility")
        assert drv.wait_widget(wtype="TextField", label="Streaming Verification Code")["obscureText"] is False
        drv.click_widget(wtype="IconButton", tooltip="Toggle verification code visibility")

        drv.scroll_to(text="Build / Verify Helper")
        drv.click_widget(wtype="OutlinedButton", text="Build / Verify Helper")
        drv.wait_widget(
            wtype="Text",
            text_contains="Select the extracted Hikvision Linux SDK directory first",
        )
        drv.fill_text_field("Hikvision SDK Directory", "/tmp/nonexistent-hikvision-sdk")
        drv.scroll_to(text="Build / Verify Helper")
        drv.click_widget(wtype="OutlinedButton", text="Build / Verify Helper")
        drv.wait_widget(wtype="Text", text_contains="Error:", timeout=8.0)
        drv.fill_text_field("Hikvision SDK Directory", "")

        # 2g. Choose HTTP engine inside Settings and Save
        drv.scroll_to(text="HTTP")
        drv.click_widget(wtype="ChoiceChip", text="HTTP")
        drv.screenshot("02_settings_dialog.png")
        drv.click_widget(wtype="FilledButton", text="Save")

        drv.wait_until(lambda: drv.state()["config"]["isConfigured"] is True, timeout=8.0, desc="config saved")
        drv.assert_no_errors("02_settings_dialog")
        print("OK: All Settings validations, toggles, SDK error checks, and Save verified.")

        # =====================================================================
        # [03] HTTP Fast Engine — All 4 cameras live, Quality modes, FPS, Pause/Resume
        # =====================================================================
        step("[03/14] HTTP Fast Engine: 4 Live Cameras, Quality Modes, FPS & Pause/Resume")
        drv.wait_until(
            lambda: all(
                drv.state()["tiles"][str(ch)]["isOnline"]
                and drv.state()["tiles"][str(ch)]["width"] == 640
                and drv.state()["tiles"][str(ch)]["height"] == 360
                for ch in (1, 2, 3, 4)
            ),
            timeout=15.0,
            desc="all 4 HTTP cameras online at 640x360",
        )
        time.sleep(0.8)
        drv.screenshot("03_http_grid_4cam.png")

        # Quality mode switching: verify mock DVR receives both sub (02 / 480p) and main (01 / 1080p)
        sub_before = drv.dvr_stats()["sub_stream_snapshots"]
        select_dropdown_item(drv, "Stream Quality", "480p")
        drv.wait_until(
            lambda: drv.state()["settings"]["qualityMode"] == "standard"
            and drv.dvr_stats()["sub_stream_snapshots"] > sub_before,
            timeout=8.0,
            desc="480p (sub-stream) snapshots",
        )

        main_before = drv.dvr_stats()["main_stream_snapshots"]
        select_dropdown_item(drv, "Stream Quality", "1080p")
        drv.wait_until(
            lambda: drv.state()["settings"]["qualityMode"] == "max"
            and drv.dvr_stats()["main_stream_snapshots"] > main_before,
            timeout=8.0,
            desc="1080p (main-stream) snapshots",
        )
        select_dropdown_item(drv, "Stream Quality", "Auto")
        drv.wait_until(lambda: drv.state()["settings"]["qualityMode"] == "auto", timeout=5.0, desc="Auto quality")

        # Target FPS dropdown: 5 -> 15 -> 30 -> 10
        for fps_val in (5, 15, 30, 10):
            select_dropdown_item(drv, "Target FPS", f"{fps_val} FPS")
            drv.wait_until(
                lambda v=fps_val: drv.state()["settings"]["targetFps"] == v,
                timeout=5.0,
                desc=f"FPS={fps_val}",
            )

        # Pause via toolbar button, resume via Space hotkey
        drv.click_widget(wtype="IconButton", tooltip="Pause (Space)")
        drv.wait_until(lambda: drv.state()["runtime"]["paused"] is True, timeout=5.0, desc="paused")
        drv.press_key("space")
        drv.wait_until(lambda: drv.state()["runtime"]["paused"] is False, timeout=5.0, desc="resumed")
        drv.assert_no_errors("03_http_engine")
        print("OK: HTTP 4-cam grid, Sub/Main/Auto quality streams, FPS 5/10/15/30, and Pause/Resume verified.")

        # =====================================================================
        # [04] Keyboard & Mouse Navigation (Grid arrows, Enter, Digits, PageUp/Down, Double-Click, Dropdown)
        # =====================================================================
        step("[04/14] Keyboard & Mouse Navigation (Arrows, Enter, Digits, PageUp/Down, Double-Click, View Dropdown)")
        drv.press_key("Right")
        drv.wait_until(lambda: drv.state()["runtime"]["selectedGridChannel"] == 2, timeout=4.0, desc="select Cam 2")
        drv.press_key("Down")
        drv.wait_until(lambda: drv.state()["runtime"]["selectedGridChannel"] == 4, timeout=4.0, desc="select Cam 4")
        drv.press_key("Left")
        drv.wait_until(lambda: drv.state()["runtime"]["selectedGridChannel"] == 3, timeout=4.0, desc="select Cam 3")
        drv.press_key("Up")
        drv.wait_until(lambda: drv.state()["runtime"]["selectedGridChannel"] == 1, timeout=4.0, desc="select Cam 1")

        # Enter focuses Cam 1
        drv.press_key("Return", pause=0.5)
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 1, timeout=4.0, desc="focus Cam 1")
        time.sleep(0.5)
        drv.screenshot("04_http_focus_cam1.png")

        # Step focused channel via Right, Page_Down, Page_Up, Left
        drv.press_key("Right")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 2, timeout=4.0, desc="step -> Cam 2")
        drv.press_key("Page_Down")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 3, timeout=4.0, desc="Page_Down -> Cam 3")
        drv.press_key("Page_Up")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 2, timeout=4.0, desc="Page_Up -> Cam 2")
        drv.press_key("Left")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 1, timeout=4.0, desc="step -> Cam 1")

        # Digit hotkeys + 0/G return to Grid
        drv.press_key("3")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 3, timeout=4.0, desc="digit 3")
        drv.press_key("0")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] is None, timeout=4.0, desc="0 -> grid")
        drv.press_key("4")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 4, timeout=4.0, desc="digit 4")
        drv.press_key("g")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] is None, timeout=4.0, desc="G -> grid")

        # Double-click Cam 2 grid tile badge (index=-1 avoids toolbar dropdown IndexedStack)
        drv.double_click_widget(wtype="Text", text="Cam 2", index=-1)
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 2, timeout=4.0, desc="double-click Cam 2")
        drv.press_key("Escape")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] is None, timeout=4.0, desc="Esc -> grid")

        # Camera View dropdown
        select_dropdown_item(drv, "Camera View", "Cam 1")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 1, timeout=4.0, desc="dropdown Cam 1")
        select_dropdown_item(drv, "Camera View", "Grid View")
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] is None, timeout=4.0, desc="dropdown Grid View")
        drv.assert_no_errors("04_navigation")
        print("OK: All keyboard/mouse navigation, double-click, and view dropdown actions verified.")

        # =====================================================================
        # [05] Camera Picker Dialog (Disable-all guard, Subset Apply, Cancel, Restore)
        # =====================================================================
        step("[05/14] Camera Picker Dialog: Disable-All Guard, Subset Apply, Cancel & Restore")
        drv.click_widget(wtype="OutlinedButton", text="Cameras (4)")
        drv.wait_widget(wtype="Text", text="Grid Cameras")
        drv.screenshot("05_camera_picker.png")

        # Uncheck all 4 -> Apply button must be disabled
        for ch in (1, 2, 3, 4):
            drv.click_widget(wtype="CheckboxListTile", text=f"Camera {ch}")
        apply_btn = drv.wait_widget(wtype="FilledButton", text="Apply")
        assert apply_btn["enabled"] is False, "Apply must be disabled when 0 cameras are checked"

        # Check Cam 1 & Cam 3 -> Apply
        drv.click_widget(wtype="CheckboxListTile", text="Camera 1")
        drv.click_widget(wtype="CheckboxListTile", text="Camera 3")
        drv.click_widget(wtype="FilledButton", text="Apply")
        drv.wait_until(lambda: drv.state()["settings"]["visibleChannels"] == [1, 3], timeout=5.0, desc="visible [1,3]")
        drv.wait_widget(wtype="OutlinedButton", text="Cameras (2)")

        # Re-open, toggle Cam 3, click Cancel -> unchanged
        drv.click_widget(wtype="OutlinedButton", text="Cameras (2)")
        drv.click_widget(wtype="CheckboxListTile", text="Camera 3")
        drv.click_widget(wtype="TextButton", text="Cancel")
        time.sleep(0.25)
        assert drv.state()["settings"]["visibleChannels"] == [1, 3]

        # Restore all 4 cameras
        drv.click_widget(wtype="OutlinedButton", text="Cameras (2)")
        drv.click_widget(wtype="CheckboxListTile", text="Camera 2")
        drv.click_widget(wtype="CheckboxListTile", text="Camera 4")
        drv.click_widget(wtype="FilledButton", text="Apply")
        drv.wait_until(lambda: drv.state()["settings"]["visibleChannels"] == [1, 2, 3, 4], timeout=5.0, desc="visible [1,2,3,4]")
        drv.assert_no_errors("05_camera_picker")
        print("OK: Camera Picker disable-all guard, subset apply, cancel, and restore verified.")

        # =====================================================================
        # [06] AlertStream Motion Events, Auto-Save on Motion, Clear & Panel Toggle
        # =====================================================================
        step("[06/14] AlertStream Motion, Auto-Save on Motion, Clear Logs & Panel Hide/Show")
        drv.wait_until(
            lambda: drv.state()["runtime"]["alertStatus"] == "AlertStream Active",
            timeout=10.0,
            desc="AlertStream Active",
        )
        # Enable Save on Motion and trigger an on-demand motion alert from mock DVR
        drv.click_widget(wtype="SwitchListTile", text="Save on Motion")
        drv.wait_until(lambda: drv.state()["settings"]["autoSaveOnMotion"] is True, timeout=4.0, desc="autoSave ON")

        before_motion_snaps = list_files(str(pictures_dir / "cam1_*"))
        res = drv.trigger_motion(channel=1)
        assert res.get("clients", 0) >= 1, f"No AlertStream client connected: {res}"
        motion_snap = wait_new_file(str(pictures_dir / "cam1_*"), before_motion_snaps, timeout=8.0)
        print(f"OK: Auto-saved motion snapshot on host: {motion_snap.name} ({motion_snap.stat().st_size}B)")

        # Disable Save on Motion
        drv.click_widget(wtype="SwitchListTile", text="Save on Motion")
        drv.wait_until(lambda: drv.state()["settings"]["autoSaveOnMotion"] is False, timeout=4.0, desc="autoSave OFF")

        # Clear logs
        drv.click_widget(wtype="TextButton", text="Clear")
        drv.wait_until(lambda: drv.state()["runtime"]["logsCount"] == 0, timeout=4.0, desc="logs cleared")
        drv.wait_widget(wtype="Text", text="No events recorded yet.")

        # Hide Events panel -> AlertStream pauses; reopen -> AlertStream Active
        drv.click_widget(wtype="IconButton", tooltip="Hide Events Panel")
        drv.wait_until(
            lambda: drv.state()["settings"]["eventsVisible"] is False
            and drv.state()["runtime"]["alertStatus"] == "AlertStream Paused",
            timeout=5.0,
            desc="events panel hidden & AlertStream paused",
        )
        drv.click_widget(wtype="IconButton", tooltip="Toggle Activity & Motion Events")
        drv.wait_until(
            lambda: drv.state()["settings"]["eventsVisible"] is True
            and drv.state()["runtime"]["alertStatus"] == "AlertStream Active",
            timeout=10.0,
            desc="events panel restored & AlertStream active",
        )
        drv.assert_no_errors("06_events_panel")
        print("OK: AlertStream, Save-on-Motion auto-snapshot, Clear, and Panel toggle verified.")

        # =====================================================================
        # [07] Manual HTTP Snapshot (Hotkey S + Toolbar button)
        # =====================================================================
        step("[07/14] Manual HTTP Snapshot (Hotkey S)")
        before_snaps = list_files(str(pictures_dir / "cam1_*"))
        drv.press_key("s", pause=0.5)
        http_snap = wait_new_file(str(pictures_dir / "cam1_*"), before_snaps, timeout=8.0)
        print(f"OK: HTTP snapshot saved on host: {http_snap.name} ({http_snap.stat().st_size}B)")
        drv.assert_no_errors("07_http_snapshot")

        # =====================================================================
        # [08] REAL Live RTSP Streaming Engine (media_kit / libmpv inside FlatPark 26.08)
        # =====================================================================
        step("[08/14] REAL Live RTSP Engine (media_kit/libmpv H.264 decode, Focus, Pause & Snapshot)")
        select_dropdown_item(drv, "Video Engine", "RTSP (Hardware Decode)")
        drv.wait_until(lambda: drv.state()["settings"]["engine"] == "rtsp", timeout=5.0, desc="engine=rtsp")

        # Target FPS dropdown must be hidden in RTSP mode
        assert drv.find_widget(wtype="Tooltip", tooltip="Target FPS") is None, "Target FPS should hide in RTSP mode"

        # Wait for libmpv inside org.freedesktop.Platform//26.08 to decode real 640x360 H.264 video
        drv.wait_until(
            lambda: drv.dvr_stats()["rtsp_live_plays"] >= 1
            and drv.state()["tiles"]["1"]["isOnline"] is True
            and drv.state()["tiles"]["1"]["width"] == 640
            and drv.state()["tiles"]["1"]["height"] == 360,
            timeout=20.0,
            desc="RTSP Cam 1 live 640x360 decoded by libmpv",
        )
        time.sleep(0.8)
        drv.screenshot("06_rtsp_live_grid.png")

        # Focus Cam 1 in RTSP mode
        drv.press_key("1", pause=0.6)
        drv.wait_until(
            lambda: drv.state()["runtime"]["focusedChannel"] == 1
            and drv.state()["tiles"]["1"]["isOnline"] is True,
            timeout=15.0,
            desc="RTSP focused Cam 1 online",
        )
        time.sleep(0.8)
        drv.screenshot("07_rtsp_focus_cam1.png")

        # RTSP Pause & Resume
        drv.press_key("space")
        drv.wait_until(lambda: drv.state()["runtime"]["paused"] is True, timeout=4.0, desc="RTSP paused")
        drv.press_key("space")
        drv.wait_until(lambda: drv.state()["runtime"]["paused"] is False, timeout=4.0, desc="RTSP resumed")

        # RTSP live snapshot via libmpv player.screenshot()
        before_rtsp_snaps = list_files(str(pictures_dir / "cam1_*"))
        drv.press_key("s", pause=0.8)
        rtsp_snap = wait_new_file(str(pictures_dir / "cam1_*"), before_rtsp_snaps, timeout=10.0)
        print(f"OK: RTSP live libmpv snapshot saved on host: {rtsp_snap.name} ({rtsp_snap.stat().st_size}B)")

        drv.press_key("0", pause=0.5)
        drv.assert_no_errors("08_rtsp_engine")

        # =====================================================================
        # [09] REAL Live MP4 Recording (Grid Chooser + Focus Direct + ffprobe!)
        # =====================================================================
        step("[09/14] REAL Live MP4 Recording (Grid Camera Chooser, Focus Direct & ffprobe Verification)")
        # Switch back to HTTP for lower CPU overhead while testing MP4 recording
        select_dropdown_item(drv, "Video Engine", "HTTP Snapshot (Fast)")
        drv.wait_until(lambda: drv.state()["settings"]["engine"] == "httpFast", timeout=5.0, desc="engine=httpFast")

        # 9a. Grid view -> press R -> Choose Camera to Record dialog -> Camera 1
        before_mp4_1 = list_files(str(videos_dir / "cam1_*.mp4"))
        drv.press_key("r", pause=0.4)
        drv.wait_widget(wtype="Text", text="Choose Camera to Record")
        drv.click_widget(wtype="SimpleDialogOption", text="Camera 1")
        drv.wait_until(
            lambda: drv.state()["runtime"]["isRecording"] is True
            and drv.state()["runtime"]["recordingChannel"] == 1,
            timeout=10.0,
            desc="recording Cam 1 started",
        )
        drv.wait_widget(wtype="Text", text="REC")
        drv.screenshot("08_recording_active.png")

        # Record real H.264 frames for 4.5s, then stop with R
        time.sleep(4.5)
        drv.press_key("r", pause=0.6)
        drv.wait_until(lambda: drv.state()["runtime"]["isRecording"] is False, timeout=10.0, desc="recording stopped")
        mp4_1 = wait_new_file(str(videos_dir / "cam1_*.mp4"), before_mp4_1, timeout=8.0, min_bytes=10000)
        probe_1 = verify_mp4_with_ffprobe(mp4_1)
        print(f"OK: Grid MP4 recording verified via ffprobe: {mp4_1.name} -> {probe_1}")

        # 9b. Focus view -> press R -> starts immediately without chooser dialog
        before_mp4_2 = list_files(str(videos_dir / "cam2_*.mp4"))
        drv.press_key("2", pause=0.4)
        drv.wait_until(lambda: drv.state()["runtime"]["focusedChannel"] == 2, timeout=4.0, desc="focus Cam 2")
        drv.press_key("r", pause=0.5)
        drv.wait_until(
            lambda: drv.state()["runtime"]["isRecording"] is True
            and drv.state()["runtime"]["recordingChannel"] == 2,
            timeout=10.0,
            desc="direct focus recording Cam 2 started",
        )
        time.sleep(3.5)
        drv.press_key("r", pause=0.6)
        drv.wait_until(lambda: drv.state()["runtime"]["isRecording"] is False, timeout=10.0, desc="Cam 2 rec stopped")
        mp4_2 = wait_new_file(str(videos_dir / "cam2_*.mp4"), before_mp4_2, timeout=8.0, min_bytes=10000)
        probe_2 = verify_mp4_with_ffprobe(mp4_2)
        print(f"OK: Focus direct MP4 recording verified via ffprobe: {mp4_2.name} -> {probe_2}")

        drv.press_key("0", pause=0.4)
        drv.assert_no_errors("09_mp4_recording")

        # =====================================================================
        # [10] DVR Recordings Playback Dialog — ISAPI Search + REAL RTSP Clip Playback + Controls + SDK Mode
        # =====================================================================
        step("[10/14] DVR Recordings Playback: ISAPI Search, REAL RTSP Clip Playback, Speed, Pause, Snapshot, Stop & SDK Fallback")
        drv.press_key("p", pause=0.5)
        drv.wait_widget(wtype="Text", text="DVR Recordings Playback")

        # Run ISAPI Search -> expect 2 clips (Motion 2.0 MB + Continuous 4.0 MB)
        drv.click_widget(wtype="FilledButton", text="Search")
        drv.wait_widget(wtype="Text", text="2026-12-18 10:00:00", timeout=10.0)
        drv.wait_widget(wtype="Text", text="Motion • 2.0 MB")
        drv.wait_widget(wtype="Text", text="2026-12-18 10:20:00")
        drv.wait_widget(wtype="Text", text="Scheduled • 4.0 MB")
        assert drv.dvr_stats()["isapi_searches"] >= 1

        # Play the selected clip -> real RTSP playback via libmpv
        pb_before = drv.dvr_stats()["rtsp_playback_plays"]
        drv.click_widget(wtype="FilledButton", text="Play")
        drv.wait_until(
            lambda: drv.dvr_stats()["rtsp_playback_plays"] > pb_before
            and drv.find_widget(wtype="OutlinedButton", text="Pause") is not None
            and drv.find_widget(wtype="OutlinedButton", text="Pause")["enabled"] is True,
            timeout=15.0,
            desc="RTSP clip playback started",
        )
        time.sleep(1.5)
        drv.screenshot("09_recordings_playing.png")

        # Change speed: 1.0x -> 2.0x -> 1.0x
        select_dropdown_item(drv, "Playback speed", "2.0x")
        drv.wait_widget(wtype="DropdownButton", value="2.0")
        select_dropdown_item(drv, "Playback speed", "1.0x")
        drv.wait_widget(wtype="DropdownButton", value="1.0")

        # Pause -> Resume playback
        drv.click_widget(wtype="OutlinedButton", text="Pause")
        drv.wait_widget(wtype="OutlinedButton", text="Resume")
        drv.click_widget(wtype="OutlinedButton", text="Resume")
        drv.wait_widget(wtype="OutlinedButton", text="Pause")

        # Save Playback Snapshot -> verify real file written to host Pictures/HikLens
        before_pb_snaps = list_files(str(pictures_dir / "cam*_*.jpg"))
        drv.click_widget(wtype="OutlinedButton", text="Snapshot")
        pb_snap = wait_new_file(str(pictures_dir / "cam*_*.jpg"), before_pb_snaps, timeout=10.0)
        print(f"OK: Playback snapshot saved on host: {pb_snap.name} ({pb_snap.stat().st_size}B)")

        # Stop playback
        drv.click_widget(wtype="OutlinedButton", text="Stop")
        drv.wait_until(
            lambda: drv.find_widget(wtype="OutlinedButton", text="Stop")["enabled"] is False,
            timeout=5.0,
            desc="playback stopped",
        )

        # Switch recordings source dropdown to Hikvision SDK -> Search -> graceful error (no crash)
        select_dropdown_item(drv, "Recording source", "Hikvision SDK")
        drv.click_widget(wtype="FilledButton", text="Search")
        drv.wait_widget(wtype="Text", text_contains="SDK", timeout=8.0)

        # Close Recordings dialog
        drv.click_widget(wtype="IconButton", tooltip="Close recordings")
        time.sleep(0.3)
        drv.assert_no_errors("10_recordings_dialog")
        print("OK: ISAPI Search, RTSP Clip Playback, Speed, Pause/Resume, Playback Snapshot, Stop & SDK fallback verified.")

        # =====================================================================
        # [11] Hikvision Linux SDK Engine (Graceful Missing-SDK Handling)
        # =====================================================================
        step("[11/14] Hikvision Linux SDK Engine (Graceful Missing-SDK Status)")
        select_dropdown_item(drv, "Video Engine", "Hikvision SDK (Encrypted)")
        drv.wait_until(lambda: drv.state()["settings"]["engine"] == "hikvisionSdk", timeout=5.0, desc="engine=sdk")
        drv.wait_until(
            lambda: "SDK" in drv.state()["tiles"]["1"]["status"] or "helper" in drv.state()["tiles"]["1"]["status"].lower(),
            timeout=8.0,
            desc="graceful missing-SDK tile status",
        )
        select_dropdown_item(drv, "Video Engine", "HTTP Snapshot (Fast)")
        drv.wait_until(lambda: drv.state()["settings"]["engine"] == "httpFast", timeout=5.0, desc="back to httpFast")
        drv.assert_no_errors("11_sdk_engine")
        print("OK: Hikvision SDK missing-runtime graceful fallback verified.")

        # =====================================================================
        # [12] Desktop Fullscreen Toggle (F & Escape)
        # =====================================================================
        step("[12/14] Desktop Fullscreen Toggle (F & Escape)")
        drv.press_key("f", pause=0.5)
        drv.wait_until(lambda: drv.state()["runtime"]["isFullscreen"] is True, timeout=5.0, desc="fullscreen ON")
        drv.press_key("Escape", pause=0.5)
        drv.wait_until(lambda: drv.state()["runtime"]["isFullscreen"] is False, timeout=5.0, desc="fullscreen OFF")
        drv.assert_no_errors("12_fullscreen")
        print("OK: Fullscreen toggle (F -> Escape) verified.")

        # =====================================================================
        # [13] Narrow / Mobile-Width Responsive Layout (700x640)
        # =====================================================================
        step("[13/14] Narrow/Mobile Responsive Layout (700x640, QuickBar, BottomSheet, Overflow Menu & Immersive FAB)")
        drv.resize_window(700, 640)
        drv.wait_until(lambda: drv.state()["window"]["logicalWidth"] < 820, timeout=6.0, desc="narrow width < 820")
        drv.wait_widget(wtype="FilterChip", text="Engine: HTTP")
        drv.wait_widget(wtype="FilterChip", text="Quality: Auto")
        drv.wait_widget(wtype="FilterChip", text="10 FPS")
        drv.screenshot("10_narrow_mobile_layout.png")

        # Cycle quality chip in mobile quick bar: Auto -> 1080p -> 480p -> Auto
        drv.click_widget(wtype="FilterChip", text="Quality: Auto")
        drv.wait_widget(wtype="FilterChip", text="Quality: 1080p")
        drv.click_widget(wtype="FilterChip", text="Quality: 1080p")
        drv.wait_widget(wtype="FilterChip", text="Quality: 480p")
        drv.click_widget(wtype="FilterChip", text="Quality: 480p")
        drv.wait_widget(wtype="FilterChip", text="Quality: Auto")

        # Open Mobile Events BottomSheet via Events chip & close
        drv.click_widget(wtype="ActionChip", text_contains="Events (")
        drv.wait_widget(wtype="SwitchListTile", text="Motion AlertStream")
        drv.press_key("Escape", pause=0.4)

        # Overflow menu -> Fullscreen -> Immersive FAB -> Exit Fullscreen
        drv.click_widget(wtype="PopupMenuButton", tooltip="More actions")
        drv.click_widget(wtype="PopupMenuItem", text="Fullscreen")
        drv.wait_until(lambda: drv.state()["runtime"]["isFullscreen"] is True, timeout=5.0, desc="mobile fullscreen ON")
        time.sleep(0.5)
        drv.click_widget(wtype="FloatingActionButton", tooltip="Exit Fullscreen")
        drv.wait_until(lambda: drv.state()["runtime"]["isFullscreen"] is False, timeout=5.0, desc="mobile fullscreen OFF")

        drv.resize_window(1280, 780)
        drv.wait_until(lambda: drv.state()["window"]["logicalWidth"] >= 820, timeout=6.0, desc="restore desktop width")
        drv.assert_no_errors("13_narrow_mobile_layout")
        print("OK: Narrow/mobile responsive UI, QuickBar chips, Events BottomSheet, and Immersive Fullscreen FAB verified.")

        # =====================================================================
        # [14] Settings Persistence Across Full Flatpak Restart (No DVR_* env vars)
        # =====================================================================
        step("[14/14] Settings Persistence Across Full Flatpak Restart")
        drv.stop()
        time.sleep(0.8)
        drv.auto_port = pick_free_port()
        drv.base_url = f"http://127.0.0.1:{drv.auto_port}"
        drv.launch(extra_env={})  # Zero DVR_* env vars — must load strictly from SharedPreferences!
        drv.wait_until(
            lambda: drv.state()["config"]["isConfigured"] is True
            and drv.state()["config"]["ip"] == "127.0.0.1"
            and drv.state()["config"]["httpPort"] == args.dvr_http_port
            and drv.state()["config"]["rtspPort"] == args.dvr_rtsp_port
            and drv.state()["settings"]["engine"] == "httpFast"
            and drv.state()["tiles"]["1"]["isOnline"] is True,
            timeout=15.0,
            desc="persisted config restored & streaming after restart",
        )
        drv.assert_no_errors("14_persistence")
        print("OK: Full Flatpak restart persisted config & immediately reconnected live!")

    finally:
        drv.stop()


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--app-id", default="io.github.rwnicholas.HikLens")
    parser.add_argument("--dvr-http-port", type=int, required=True)
    parser.add_argument("--dvr-rtsp-port", type=int, required=True)
    parser.add_argument("--screenshot-dir", required=True)
    parser.add_argument("--log-file", required=True)
    args = parser.parse_args()
    run_suite(args)


if __name__ == "__main__":
    main()
