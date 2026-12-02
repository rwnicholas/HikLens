import importlib.util
import os
import struct
import unittest
from pathlib import Path
from unittest.mock import patch

import steam_deck

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

try:
    from cam_viewer import _build_ffplay_cmd, _hidden_subprocess_kwargs
except ImportError:
    _build_ffplay_cmd = None
    _hidden_subprocess_kwargs = None


def _load_make_ico_module():
    script_path = (
        Path(__file__).resolve().parent.parent / "packaging" / "windows" / "make_ico.py"
    )
    spec = importlib.util.spec_from_file_location("make_ico", script_path)
    module = importlib.util.module_from_spec(spec)
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


class WindowsPackagingTests(unittest.TestCase):
    def test_pack_pngs_as_ico_writes_valid_header_and_entries(self):
        make_ico = _load_make_ico_module()
        png16 = b"\x89PNG\r\n\x1a\n16px"
        png256 = b"\x89PNG\r\n\x1a\n256px-data"

        ico_bytes = make_ico.pack_pngs_as_ico([(16, png16), (256, png256)])

        reserved, image_type, count = struct.unpack_from("<HHH", ico_bytes, 0)
        self.assertEqual((reserved, image_type, count), (0, 1, 2))

        entry1 = struct.unpack_from("<BBBBHHII", ico_bytes, 6)
        entry2 = struct.unpack_from("<BBBBHHII", ico_bytes, 22)
        expected_offset1 = 6 + 16 * 2
        expected_offset2 = expected_offset1 + len(png16)

        self.assertEqual(entry1, (16, 16, 0, 0, 1, 32, len(png16), expected_offset1))
        self.assertEqual(entry2, (0, 0, 0, 0, 1, 32, len(png256), expected_offset2))
        self.assertEqual(
            ico_bytes[expected_offset1:expected_offset2],
            png16,
        )
        self.assertEqual(ico_bytes[expected_offset2:], png256)

    def test_pack_pngs_as_ico_rejects_empty_or_invalid_sizes(self):
        make_ico = _load_make_ico_module()
        with self.assertRaises(ValueError):
            make_ico.pack_pngs_as_ico([])
        with self.assertRaises(ValueError):
            make_ico.pack_pngs_as_ico([(512, b"png")])

    def test_configure_vaapi_environment_is_noop_on_non_posix_os_environ(self):
        fake_env = {}
        with patch.object(steam_deck.os, "name", "nt"), patch.object(
            steam_deck.os, "environ", fake_env
        ):
            steam_deck.configure_vaapi_environment()
        self.assertEqual(fake_env, {})

    @unittest.skipIf(_build_ffplay_cmd is None, "PySide6 is required for cam_viewer tests")
    def test_ffplay_command_omits_vaapi_flags_on_windows(self):
        url = "rtsp://user:pass@192.0.2.1:554/Streaming/Channels/101"
        win_cmd = _build_ffplay_cmd(url, 1, platform_name="win32")
        linux_cmd = _build_ffplay_cmd(url, 1, platform_name="linux")

        self.assertNotIn("-hwaccel", win_cmd)
        self.assertNotIn("vaapi", win_cmd)
        self.assertIn("-hwaccel", linux_cmd)
        self.assertIn("h264_vaapi", linux_cmd)
        self.assertEqual(win_cmd[-1], url)

    @unittest.skipIf(
        _hidden_subprocess_kwargs is None, "PySide6 is required for cam_viewer tests"
    )
    def test_hidden_subprocess_kwargs_only_sets_creationflags_on_windows(self):
        self.assertEqual(_hidden_subprocess_kwargs("posix"), {})
        win_kwargs = _hidden_subprocess_kwargs("nt")
        self.assertIn("creationflags", win_kwargs)
        self.assertGreater(win_kwargs["creationflags"], 0)


if __name__ == "__main__":
    unittest.main()
