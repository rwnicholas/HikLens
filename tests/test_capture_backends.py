import unittest

from capture_backends import (
    create_capture_backend,
    should_camera_be_active,
    supports_play_on_motion,
    supports_selectable_fps,
)


class FakeBackend:
    def __init__(self, channel, config, parent):
        self.args = (channel, config, parent)


class FakeHTTPBackend(FakeBackend):
    pass


class FakeRTSPBackend(FakeBackend):
    pass


class FakeHikvisionBackend(FakeBackend):
    pass


class CaptureBackendTests(unittest.TestCase):
    def setUp(self):
        self.config = object()
        self.parent = object()

    def create(self, mode):
        return create_capture_backend(
            mode,
            3,
            self.config,
            self.parent,
            http_backend=FakeHTTPBackend,
            rtsp_backend=FakeRTSPBackend,
            hikvision_backend=FakeHikvisionBackend,
        )

    def test_selects_all_supported_backends_with_shared_arguments(self):
        expected_types = {
            "HTTP": FakeHTTPBackend,
            "RTSP": FakeRTSPBackend,
            "HIKVISION": FakeHikvisionBackend,
        }
        for mode, expected_type in expected_types.items():
            with self.subTest(mode=mode):
                backend = self.create(mode)
                self.assertIsInstance(backend, expected_type)
                self.assertEqual(backend.args, (3, self.config, self.parent))

    def test_rejects_unknown_backend_instead_of_falling_back(self):
        with self.assertRaisesRegex(ValueError, "Unknown capture backend: UNKNOWN"):
            self.create("UNKNOWN")

    def test_selectable_fps_is_available_for_rtsp_and_hikvision_only(self):
        self.assertTrue(supports_selectable_fps("RTSP"))
        self.assertTrue(supports_selectable_fps("HIKVISION"))
        self.assertFalse(supports_selectable_fps("HTTP"))

    def test_play_on_motion_is_available_for_http_only(self):
        self.assertTrue(supports_play_on_motion("HTTP"))
        self.assertFalse(supports_play_on_motion("RTSP"))
        self.assertFalse(supports_play_on_motion("HIKVISION"))

    def test_should_camera_be_active_gates_http_polling_on_motion(self):
        # Idle HTTP cameras stay inactive when Play on Motion is enabled
        self.assertFalse(
            should_camera_be_active(
                channel=1,
                active_mode="ALL",
                selected_channels={1, 2},
                recording_channel=None,
                backend_mode="HTTP",
                play_on_motion=True,
                motion_awake_channels=set(),
            )
        )
        # Motion on channel 1 wakes channel 1, while channel 2 stays idle
        self.assertTrue(
            should_camera_be_active(
                channel=1,
                active_mode="ALL",
                selected_channels={1, 2},
                recording_channel=None,
                backend_mode="HTTP",
                play_on_motion=True,
                motion_awake_channels={1},
            )
        )
        self.assertFalse(
            should_camera_be_active(
                channel=2,
                active_mode="ALL",
                selected_channels={1, 2},
                recording_channel=None,
                backend_mode="HTTP",
                play_on_motion=True,
                motion_awake_channels={1},
            )
        )
        # Hidden channel does not poll even if motion occurs on it
        self.assertFalse(
            should_camera_be_active(
                channel=3,
                active_mode="ALL",
                selected_channels={1, 2},
                recording_channel=None,
                backend_mode="HTTP",
                play_on_motion=True,
                motion_awake_channels={3},
            )
        )
        # Active recording overrides motion gating
        self.assertTrue(
            should_camera_be_active(
                channel=2,
                active_mode="ALL",
                selected_channels={1, 2},
                recording_channel=2,
                backend_mode="HTTP",
                play_on_motion=True,
                motion_awake_channels=set(),
            )
        )
        # Non-HTTP backends ignore play_on_motion gating
        self.assertTrue(
            should_camera_be_active(
                channel=1,
                active_mode="ALL",
                selected_channels={1, 2},
                recording_channel=None,
                backend_mode="RTSP",
                play_on_motion=True,
                motion_awake_channels=set(),
            )
        )


if __name__ == "__main__":
    unittest.main()
