#!/usr/bin/env python3
"""Full-featured mock Hikvision DVR for automated Flatpak & FlatPark UI testing.

Provides:
  1. HTTP ISAPI server (RFC 2617 Digest auth):
     - GET  /ISAPI/Streaming/channels/<ch>01|02/picture (640x360 SMPTE PNG)
     - GET  /ISAPI/Event/notification/alertStream      (multipart VMD XML)
     - POST /ISAPI/ContentMgmt/search                  (ISAPI recordings XML)
     - POST /_control/trigger_motion?channel=<ch>      (on-demand motion event)
  2. Real RFC 2326 / RFC 6184 H.264 RTSP server (TCP interleaved):
     - Serves live streams     /Streaming/Channels/<ch>01|02
     - Serves playback tracks  /Streaming/tracks/<ch>01/...
     - Compatible with libmpv / media_kit live viewing, MP4 stream-record, and
       DVR Recordings Playback with pause/seek/speed/snapshot.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import queue
import re
import select
import socket
import struct
import subprocess
import threading
import time
import urllib.parse
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

REALM = "MockHikvisionFlatpak"
NONCE = "flatpaktestnonce001"
USERNAME = "admin"
PASSWORD = "secret"


def build_test_png(width: int = 640, height: int = 360) -> bytes:
    """Generate a valid 640x360 SMPTE-style color-bar test-card PNG using stdlib only."""
    palette = [
        b"\x1e\x3a\x5f",  # deep blue
        b"\x0f\x4c\x5c",  # teal
        b"\x1b\x43\x32",  # forest green
        b"\x3c\x09\x6c",  # indigo
        b"\x5f\x0f\x40",  # plum
        b"\x2b\x2d\x42",  # slate
    ]
    stripe_w = width // len(palette)
    bar_row = (
        b"\x00"
        + b"".join(c * stripe_w for c in palette)
        + (palette[-1] * (width - stripe_w * len(palette)))
    )
    accent_row = b"\x00" + (b"\x38\xbd\xf8" * width)
    dark_row = b"\x00" + (b"\x11\x18\x27" * width)
    rows = []
    for y in range(height):
        if y in (0, 1, height - 2, height - 1, height // 2):
            rows.append(accent_row)
        elif y > (height * 3) // 4:
            rows.append(dark_row)
        else:
            rows.append(bar_row)
    raw = b"".join(rows)

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    return (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw, level=1))
        + chunk(b"IEND", b"")
    )


def generate_h264_frames() -> tuple[bytes, bytes, list[list[bytes]]]:
    """Generate a 4-second 640x360@15fps Baseline H.264 Annex-B clip via ffmpeg
    and split it into (sps, pps, access_units)."""
    cmd = [
        "ffmpeg",
        "-loglevel",
        "error",
        "-f",
        "lavfi",
        "-i",
        "testsrc2=size=640x360:rate=15:duration=4",
        "-c:v",
        "libx264",
        "-profile:v",
        "baseline",
        "-level",
        "3.0",
        "-pix_fmt",
        "yuv420p",
        "-threads",
        "1",
        "-slices",
        "1",
        "-g",
        "15",
        "-keyint_min",
        "15",
        "-sc_threshold",
        "0",
        "-bf",
        "0",
        "-tune",
        "zerolatency",
        "-x264-params",
        "repeat-headers=1:annexb=1:sliced-threads=0",
        "-f",
        "h264",
        "-",
    ]
    raw = subprocess.check_output(cmd)

    # Split Annex-B stream on 3-byte or 4-byte start codes
    nals: list[bytes] = []
    i = 0
    n = len(raw)
    starts: list[tuple[int, int]] = []
    while i < n - 3:
        if raw[i] == 0 and raw[i + 1] == 0:
            if raw[i + 2] == 1:
                starts.append((i, i + 3))
                i += 3
                continue
            if i + 3 < n and raw[i + 2] == 0 and raw[i + 3] == 1:
                starts.append((i, i + 4))
                i += 4
                continue
        i += 1
    for idx, (_, body_start) in enumerate(starts):
        end = starts[idx + 1][0] if idx + 1 < len(starts) else n
        nal = raw[body_start:end]
        if nal:
            nals.append(nal)

    sps = b""
    pps = b""
    access_units: list[list[bytes]] = []
    current_au: list[bytes] = []
    has_vcl = False
    for nal in nals:
        nal_type = nal[0] & 0x1F
        if nal_type == 7 and not sps:
            sps = nal
        elif nal_type == 8 and not pps:
            pps = nal
        # Skip SEI/AUD if present
        if nal_type in (6, 9):
            continue
        if nal_type in (7, 8):
            if has_vcl:
                access_units.append(current_au)
                current_au = []
                has_vcl = False
            current_au.append(nal)
        elif nal_type in (1, 5):
            if has_vcl:
                access_units.append(current_au)
                current_au = []
            current_au.append(nal)
            has_vcl = True
    if current_au and has_vcl:
        access_units.append(current_au)

    if not sps or not pps or not access_units:
        raise RuntimeError("Failed to parse H.264 SPS/PPS/frames from ffmpeg output")
    return sps, pps, access_units


def packetize_h264_nal(
    nal: bytes, seq: int, timestamp: int, ssrc: int, is_last_nal_of_frame: bool, max_payload: int = 1350
) -> tuple[list[bytes], int]:
    """Packetize one H.264 NAL unit into RFC 6184 RTP packets (Single NAL or FU-A)."""
    packets: list[bytes] = []
    if len(nal) <= max_payload:
        marker = 0x80 if is_last_nal_of_frame else 0x00
        hdr = struct.pack("!BBHII", 0x80, marker | 96, seq & 0xFFFF, timestamp & 0xFFFFFFFF, ssrc)
        packets.append(hdr + nal)
        seq = (seq + 1) & 0xFFFF
        return packets, seq

    nal_hdr = nal[0]
    nri = nal_hdr & 0xE0
    nal_type = nal_hdr & 0x1F
    fu_indicator = nri | 28  # FU-A
    body = nal[1:]
    offset = 0
    chunk_size = max_payload - 2
    while offset < len(body):
        end_pos = min(offset + chunk_size, len(body))
        is_start = offset == 0
        is_end = end_pos == len(body)
        fu_header = nal_type | (0x80 if is_start else 0) | (0x40 if is_end else 0)
        marker = 0x80 if (is_end and is_last_nal_of_frame) else 0x00
        hdr = struct.pack("!BBHII", 0x80, marker | 96, seq & 0xFFFF, timestamp & 0xFFFFFFFF, ssrc)
        packets.append(hdr + bytes([fu_indicator, fu_header]) + body[offset:end_pos])
        seq = (seq + 1) & 0xFFFF
        offset = end_pos
    return packets, seq


class MockRtspServer:
    """Minimal RFC 2326 + RFC 6184 TCP-interleaved H.264 RTSP server."""

    def __init__(
        self,
        host: str,
        port: int,
        sps: bytes,
        pps: bytes,
        access_units: list[list[bytes]],
        stats: dict,
        stats_lock: threading.Lock,
        flush_stats,
    ) -> None:
        self.sps = sps
        self.pps = pps
        self.access_units = access_units
        self.stats = stats
        self.stats_lock = stats_lock
        self.flush_stats = flush_stats
        self._stop = threading.Event()
        self._sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._sock.bind((host, port))
        self._sock.listen(32)
        self._sock.settimeout(0.5)
        self.port = self._sock.getsockname()[1]

        profile_level = (
            f"{sps[1]:02X}{sps[2]:02X}{sps[3]:02X}" if len(sps) >= 4 else "42E01E"
        )
        sprop = (
            base64.b64encode(sps).decode("ascii")
            + ","
            + base64.b64encode(pps).decode("ascii")
        )
        self._fmtp = f"packetization-mode=1; profile-level-id={profile_level}; sprop-parameter-sets={sprop}"

    def start(self) -> None:
        threading.Thread(target=self._accept_loop, daemon=True).start()

    def stop(self) -> None:
        self._stop.set()
        try:
            self._sock.close()
        except OSError:
            pass

    def _accept_loop(self) -> None:
        while not self._stop.is_set():
            try:
                conn, _ = self._sock.accept()
            except socket.timeout:
                continue
            except OSError:
                break
            threading.Thread(target=self._handle_client, args=(conn,), daemon=True).start()

    def _build_sdp(self, is_playback: bool) -> bytes:
        lines = [
            "v=0",
            "o=- 0 0 IN IP4 127.0.0.1",
            "s=MockHikvisionRTSP",
            "c=IN IP4 127.0.0.1",
            "t=0 0",
            "a=control:*",
        ]
        if is_playback:
            lines.append("a=range:npt=0-60.0")
        lines.extend(
            [
                "m=video 0 RTP/AVP 96",
                "a=rtpmap:96 H264/90000",
                f"a=fmtp:96 {self._fmtp}",
                "a=framerate:15",
                "a=control:trackID=1",
            ]
        )
        return ("\r\n".join(lines) + "\r\n").encode("ascii")

    def _read_rtsp_request(self, buf: bytearray) -> tuple[str | None, str | None, dict[str, str], bytearray]:
        # Discard any interleaved RTCP packets ($ + channel + 2-byte len + payload)
        while buf and buf[0] == 0x24:
            if len(buf) < 4:
                return None, None, {}, buf
            pkt_len = struct.unpack("!H", buf[2:4])[0]
            if len(buf) < 4 + pkt_len:
                return None, None, {}, buf
            del buf[: 4 + pkt_len]

        sep = buf.find(b"\r\n\r\n")
        if sep < 0:
            return None, None, {}, buf
        raw_hdr = bytes(buf[:sep]).decode("latin1", errors="ignore")
        del buf[: sep + 4]
        lines = raw_hdr.split("\r\n")
        if not lines or not lines[0].strip():
            return None, None, {}, buf
        parts = lines[0].split(" ")
        method = parts[0].upper()
        url = parts[1] if len(parts) > 1 else ""
        headers: dict[str, str] = {}
        for line in lines[1:]:
            if ":" in line:
                k, v = line.split(":", 1)
                headers[k.strip().lower()] = v.strip()
        return method, url, headers, buf

    def _handle_client(self, conn: socket.socket) -> None:
        conn.setblocking(False)
        buf = bytearray()
        rtp_channel = 0
        playing = False
        is_playback = False
        session_id = f"{int(time.time() * 1000) & 0x7FFFFFFF}"
        seq = 1
        timestamp = 90000
        ssrc = 0x12345678
        au_index = 0
        next_frame_at = time.monotonic()
        frames_sent = 0
        last_url = ""

        try:
            while not self._stop.is_set():
                wait_s = 0.05
                if playing:
                    wait_s = max(0.002, min(0.05, next_frame_at - time.monotonic()))
                rlist, _, _ = select.select([conn], [], [], wait_s)
                if rlist:
                    try:
                        chunk = conn.recv(4096)
                    except BlockingIOError:
                        chunk = b""
                    if not chunk:
                        break
                    buf.extend(chunk)

                while True:
                    method, url, headers, buf = self._read_rtsp_request(buf)
                    if method is None:
                        break
                    cseq = headers.get("cseq", "1")
                    if url:
                        last_url = url
                        if "/Streaming/tracks/" in url:
                            is_playback = True

                    if method == "OPTIONS":
                        resp = (
                            f"RTSP/1.0 200 OK\r\n"
                            f"CSeq: {cseq}\r\n"
                            f"Public: OPTIONS, DESCRIBE, SETUP, PLAY, PAUSE, TEARDOWN, GET_PARAMETER\r\n\r\n"
                        ).encode("ascii")
                        conn.sendall(resp)
                    elif method == "DESCRIBE":
                        sdp = self._build_sdp(is_playback)
                        resp = (
                            f"RTSP/1.0 200 OK\r\n"
                            f"CSeq: {cseq}\r\n"
                            f"Content-Type: application/sdp\r\n"
                            f"Content-Base: {url}/\r\n"
                            f"Content-Length: {len(sdp)}\r\n\r\n"
                        ).encode("ascii") + sdp
                        conn.sendall(resp)
                    elif method == "SETUP":
                        transport = headers.get("transport", "")
                        m = re.search(r"interleaved=(\d+)-(\d+)", transport)
                        if m:
                            rtp_channel = int(m.group(1))
                            rtcp_channel = int(m.group(2))
                        else:
                            rtp_channel, rtcp_channel = 0, 1
                        resp = (
                            f"RTSP/1.0 200 OK\r\n"
                            f"CSeq: {cseq}\r\n"
                            f"Transport: RTP/AVP/TCP;unicast;interleaved={rtp_channel}-{rtcp_channel}\r\n"
                            f"Session: {session_id}\r\n\r\n"
                        ).encode("ascii")
                        conn.sendall(resp)
                    elif method == "PLAY":
                        playing = True
                        next_frame_at = time.monotonic()
                        with self.stats_lock:
                            if is_playback:
                                self.stats["rtsp_playback_plays"] += 1
                            else:
                                self.stats["rtsp_live_plays"] += 1
                            self.flush_stats()
                        rng = "npt=0.000-60.000" if is_playback else "npt=0.000-"
                        base_u = last_url.rstrip("/")
                        resp = (
                            f"RTSP/1.0 200 OK\r\n"
                            f"CSeq: {cseq}\r\n"
                            f"Session: {session_id}\r\n"
                            f"Range: {rng}\r\n"
                            f"RTP-Info: url={base_u}/trackID=1;seq={seq};rtptime={timestamp}\r\n\r\n"
                        ).encode("ascii")
                        conn.sendall(resp)
                        # Send an immediate RTCP Sender Report so libavformat locks PTS instantly
                        ntp_sec = int(time.time()) + 2208988800
                        rtcp_sr = struct.pack(
                            "!BBHIIIIII",
                            0x80,
                            200,
                            6,
                            ssrc,
                            ntp_sec & 0xFFFFFFFF,
                            0,
                            timestamp & 0xFFFFFFFF,
                            0,
                            0,
                        )
                        conn.sendall(struct.pack("!BBH", 0x24, rtcp_channel, len(rtcp_sr)) + rtcp_sr)
                    elif method == "PAUSE":
                        playing = False
                        resp = (
                            f"RTSP/1.0 200 OK\r\n"
                            f"CSeq: {cseq}\r\n"
                            f"Session: {session_id}\r\n\r\n"
                        ).encode("ascii")
                        conn.sendall(resp)
                    elif method == "GET_PARAMETER":
                        resp = (
                            f"RTSP/1.0 200 OK\r\n"
                            f"CSeq: {cseq}\r\n"
                            f"Session: {session_id}\r\n\r\n"
                        ).encode("ascii")
                        conn.sendall(resp)
                    elif method == "TEARDOWN":
                        resp = (
                            f"RTSP/1.0 200 OK\r\n"
                            f"CSeq: {cseq}\r\n"
                            f"Session: {session_id}\r\n\r\n"
                        ).encode("ascii")
                        try:
                            conn.sendall(resp)
                        except OSError:
                            pass
                        return
                    else:
                        resp = f"RTSP/1.0 200 OK\r\nCSeq: {cseq}\r\n\r\n".encode("ascii")
                        conn.sendall(resp)

                now = time.monotonic()
                if playing and now >= next_frame_at:
                    au = self.access_units[au_index]
                    au_index = (au_index + 1) % len(self.access_units)
                    out = bytearray()
                    for idx, nal in enumerate(au):
                        pkts, seq = packetize_h264_nal(
                            nal,
                            seq,
                            timestamp,
                            ssrc,
                            is_last_nal_of_frame=(idx == len(au) - 1),
                        )
                        for p in pkts:
                            out.extend(struct.pack("!BBH", 0x24, rtp_channel, len(p)))
                            out.extend(p)
                    # Temporarily block briefly to flush frame reliably
                    conn.setblocking(True)
                    conn.settimeout(2.0)
                    conn.sendall(out)
                    conn.setblocking(False)
                    with self.stats_lock:
                        self.stats["rtsp_bytes_sent"] += len(out)
                        frames_sent += 1
                        if frames_sent == 1 or frames_sent % 15 == 0:
                            self.flush_stats()
                    timestamp = (timestamp + 6000) & 0xFFFFFFFF  # 90kHz / 15fps
                    next_frame_at = now + (1.0 / 15.0)
        except OSError:
            pass
        finally:
            try:
                conn.close()
            except OSError:
                pass


def verify_digest(auth_header: str, method: str, uri: str) -> bool:
    if not auth_header.startswith("Digest "):
        return False
    params = {}
    for key, qval, uval in re.findall(r'(\w+)\s*=\s*(?:"([^"]*)"|([^,\s]+))', auth_header[7:]):
        params[key.lower()] = qval or uval
    if params.get("username") != USERNAME or params.get("nonce") != NONCE:
        return False
    ha1 = hashlib.md5(f"{USERNAME}:{REALM}:{PASSWORD}".encode()).hexdigest()
    ha2 = hashlib.md5(f"{method}:{uri}".encode()).hexdigest()
    if params.get("qop"):
        expected = hashlib.md5(
            f"{ha1}:{NONCE}:{params.get('nc', '')}:{params.get('cnonce', '')}:{params['qop']}:{ha2}".encode()
        ).hexdigest()
    else:
        expected = hashlib.md5(f"{ha1}:{NONCE}:{ha2}".encode()).hexdigest()
    return params.get("response") == expected


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--rtsp-port", type=int, default=0)
    parser.add_argument("--no-rtsp", action="store_true")
    parser.add_argument("--stats-file", required=True)
    args = parser.parse_args()

    png_bytes = build_test_png(640, 360)
    stats_path = Path(args.stats_file)
    stats_lock = threading.Lock()
    alert_queues_lock = threading.Lock()
    alert_queues: list[queue.Queue[int]] = []

    stats = {
        "port": 0,
        "rtsp_port": 0,
        "snapshot_requests": 0,
        "main_stream_snapshots": 0,
        "sub_stream_snapshots": 0,
        "alert_connections": 0,
        "isapi_searches": 0,
        "rtsp_live_plays": 0,
        "rtsp_playback_plays": 0,
        "rtsp_bytes_sent": 0,
    }

    def flush_stats() -> None:
        tmp = stats_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(stats), encoding="utf-8")
        tmp.replace(stats_path)

    rtsp_server: MockRtspServer | None = None
    if not args.no_rtsp:
        sps, pps, access_units = generate_h264_frames()
        rtsp_server = MockRtspServer(
            "127.0.0.1",
            args.rtsp_port,
            sps,
            pps,
            access_units,
            stats,
            stats_lock,
            flush_stats,
        )
        rtsp_server.start()
        stats["rtsp_port"] = rtsp_server.port

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, format: str, *msg_args) -> None:
            return

        def _require_auth(self, method: str) -> bool:
            auth = self.headers.get("Authorization", "")
            if verify_digest(auth, method, self.path):
                return True
            body = b"Unauthorized"
            self.send_response(401)
            self.send_header(
                "WWW-Authenticate",
                f'Digest realm="{REALM}", qop="auth", nonce="{NONCE}", algorithm=MD5',
            )
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return False

        def do_GET(self) -> None:
            if self.path == "/_control/stats":
                with stats_lock:
                    payload = json.dumps(stats).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)
                return

            if not self._require_auth("GET"):
                return

            if self.path.startswith("/ISAPI/Streaming/channels/") and "/picture" in self.path:
                with stats_lock:
                    stats["snapshot_requests"] += 1
                    if "videoResolutionWidth=1920" in self.path:
                        stats["main_stream_snapshots"] += 1
                    else:
                        stats["sub_stream_snapshots"] += 1
                    flush_stats()
                self.send_response(200)
                self.send_header("Content-Type", "image/png")
                self.send_header("Content-Length", str(len(png_bytes)))
                self.end_headers()
                self.wfile.write(png_bytes)
                return

            if self.path == "/ISAPI/Event/notification/alertStream":
                q: queue.Queue[int] = queue.Queue()
                with alert_queues_lock:
                    alert_queues.append(q)
                with stats_lock:
                    stats["alert_connections"] += 1
                    flush_stats()

                def motion_chunk(ch: int) -> bytes:
                    return (
                        b"--boundary\r\n"
                        b"<EventNotificationAlert>\n"
                        + f"  <channelID>{ch}</channelID>\n".encode("ascii")
                        + b"  <eventType>VMD</eventType>\n"
                        b"</EventNotificationAlert>\r\n"
                    )

                self.send_response(200)
                self.send_header("Content-Type", "multipart/mixed; boundary=boundary")
                self.send_header("Connection", "close")
                self.end_headers()
                self.close_connection = True
                try:
                    # Send initial Cam 1 motion event immediately
                    self.wfile.write(motion_chunk(1))
                    self.wfile.flush()
                    # Keep stream open for on-demand triggered motion events
                    deadline = time.monotonic() + 120.0
                    while time.monotonic() < deadline:
                        try:
                            ch = q.get(timeout=0.5)
                            self.wfile.write(motion_chunk(ch))
                            self.wfile.flush()
                        except queue.Empty:
                            continue
                except OSError:
                    pass
                finally:
                    with alert_queues_lock:
                        if q in alert_queues:
                            alert_queues.remove(q)
                return

            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()

        def do_POST(self) -> None:
            length = int(self.headers.get("Content-Length", "0"))
            raw_body = self.rfile.read(length) if length > 0 else b""

            if self.path.startswith("/_control/trigger_motion"):
                qs = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
                ch = int(qs.get("channel", ["1"])[0])
                with alert_queues_lock:
                    for q in alert_queues:
                        q.put(ch)
                    delivered = len(alert_queues)
                body = json.dumps({"ok": True, "channel": ch, "clients": delivered}).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return

            if not self._require_auth("POST"):
                return

            if self.path == "/ISAPI/ContentMgmt/search":
                req_xml = raw_body.decode("utf-8", errors="ignore")
                tm = re.search(r"<trackID>(\d+)</trackID>", req_xml)
                track_id = tm.group(1) if tm else "101"
                rtsp_p = stats["rtsp_port"] or 554
                with stats_lock:
                    stats["isapi_searches"] += 1
                    flush_stats()
                xml = (
                    '<?xml version="1.0" encoding="UTF-8"?>\n'
                    "<CMSearchResult><responseStatusStrg>OK</responseStatusStrg>"
                    "<numOfMatches>2</numOfMatches><matchList>"
                    "<searchMatchItem>"
                    f"<trackID>{track_id}</trackID><timeSpan>"
                    "<startTime>2026-12-18T10:00:00Z</startTime>"
                    "<endTime>2026-12-18T10:15:00Z</endTime></timeSpan>"
                    "<mediaSegmentDescriptor><playbackURI>"
                    f"rtsp://127.0.0.1:{rtsp_p}/Streaming/tracks/{track_id}/?name=flatpak_clip_1&amp;size=2097152"
                    "</playbackURI></mediaSegmentDescriptor>"
                    "<metadataMatches><metadataDescriptor>recordType.meta.hikvision.com/motion</metadataDescriptor></metadataMatches>"
                    "</searchMatchItem>"
                    "<searchMatchItem>"
                    f"<trackID>{track_id}</trackID><timeSpan>"
                    "<startTime>2026-12-18T10:20:00Z</startTime>"
                    "<endTime>2026-12-18T10:35:00Z</endTime></timeSpan>"
                    "<mediaSegmentDescriptor><playbackURI>"
                    f"rtsp://127.0.0.1:{rtsp_p}/Streaming/tracks/{track_id}/?name=flatpak_clip_2&amp;size=4194304"
                    "</playbackURI></mediaSegmentDescriptor>"
                    "<metadataMatches><metadataDescriptor>recordType.meta.hikvision.com/time</metadataDescriptor></metadataMatches>"
                    "</searchMatchItem>"
                    "</matchList></CMSearchResult>"
                ).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/xml")
                self.send_header("Content-Length", str(len(xml)))
                self.end_headers()
                self.wfile.write(xml)
                return

            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()

    class QuietThreadingHTTPServer(ThreadingHTTPServer):
        def handle_error(self, request, client_address) -> None:
            return

    server = QuietThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    stats["port"] = server.server_address[1]
    flush_stats()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        if rtsp_server is not None:
            rtsp_server.stop()


if __name__ == "__main__":
    main()
