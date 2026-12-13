"""valid.py on runs with a recording. These make the recording with ffmpeg and valid.py reads it with ffprobe, so
they are kept out of scripts/tests, which CI runs on a machine without either. `just test` runs them."""
import subprocess
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "anim"))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
import valid  # noqa: E402
from test_anim_check import write_checked_run  # noqa: E402


class ValidTests(unittest.TestCase):
    """valid.py: a run with something else on screen than the animation is not counted."""

    def run_with(self, intruders=(), said=""):
        d = write_checked_run(intruders, said)
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=s=320x180:r=60:d=1.2", str(d / "screen.mp4")], check=True)
        return d

    def test_a_clean_run_is_counted(self):
        self.assertEqual(valid.problems(self.run_with()), [])

    def test_a_prompt_that_came_up_during_the_run_is_not(self):
        found = valid.problems(self.run_with([("universalAccessAuthWarn", 1.2, 1.9, False)]))
        self.assertEqual(len(found), 1)
        self.assertIn("universalAccessAuthWarn", found[0])

    def test_a_prompt_left_up_from_the_run_before_is_not_either(self):
        self.assertEqual(len(valid.problems(self.run_with([("UserNotificationCenter", 1.0, 1.0, True)]))), 1)

    def test_a_window_gone_within_a_few_frames_is_let_be(self):
        self.assertEqual(valid.problems(self.run_with([("Finder", 1.2, 1.3, False)])), [])

    def test_scuttle_without_screen_recording_is_not_counted(self):
        said = "10:00:00.000 slide: workspace-switch = 'slide' needs Screen Recording; switching instantly until scuttle has it and is reopened\n"
        self.assertIn("scuttle has no Screen Recording grant", valid.problems(self.run_with(said=said))[0])


if __name__ == "__main__":
    unittest.main()
