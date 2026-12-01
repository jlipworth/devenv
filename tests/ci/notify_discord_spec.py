"""Exercise GitHub status aggregation without contacting GitHub or Discord."""

import io
import json
import runpy
import unittest
from pathlib import Path
from unittest.mock import patch


pipeline_result = runpy.run_path(
    str(Path(__file__).resolve().parents[2] / "ci/notify-discord.py")
)["pipeline_result"]


class NotifyDiscordSpec(unittest.TestCase):
    def result(self, event, statuses):
        payload = [
            {"context": f"ci/woodpecker/{context}", "state": state}
            for context, state in statuses
        ]
        with patch("urllib.request.urlopen", return_value=io.BytesIO(json.dumps(payload).encode())):
            return pipeline_result("test-commit", event)

    def test_failed_native_lane(self):
        self.assertEqual(
            self.result("push", [("push/macos", "failure"), ("push/lint", "success")]),
            ("failure", ["macos"]),
        )

    def test_skipped_native_lane(self):
        self.assertEqual(
            self.result("pull_request", [("pr/lint", "success"), ("push/macos", "failure")]),
            ("success", []),
        )


if __name__ == "__main__":
    unittest.main()
