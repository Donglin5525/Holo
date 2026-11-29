import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from holo_build import check_test_summary, read_test_summary, scan_log


def summary(*, passed=0, failed=0, skipped=0, expected_failures=0, result="Passed"):
    return {
        "result": result,
        "totalTestCount": passed + failed + skipped + expected_failures,
        "passedTests": passed,
        "failedTests": failed,
        "skippedTests": skipped,
        "expectedFailures": expected_failures,
    }


class TestResultBundleTests(unittest.TestCase):
    def test_scan_uses_only_the_bundle_path_reported_for_this_run(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "build.log"
            result_path = str(Path(directory) / "Game Test.xcresult")
            for header in (
                f"Test session results, code coverage, and logs:\n\t{result_path}",
                f"Result bundle written to path: {result_path}",
            ):
                with self.subTest(header=header):
                    log.write_text(f"previous artifact: /tmp/other.xcresult\n{header}\n** TEST SUCCEEDED **\n")
                    facts = scan_log(log)
                    self.assertEqual(facts["result_path"], result_path)
                    self.assertTrue(facts["test_succeeded"])
            log.write_text("Test Suite 'All tests' passed.\n** TEST SUCCEEDED **\n")
            self.assertIsNone(scan_log(log)["result_path"])

    def test_missing_bundle_cannot_certify_a_test_run(self):
        with self.assertRaisesRegex(ValueError, "没有可读取"):
            read_test_summary(None)

    def test_invalid_summary_cannot_certify_a_test_run(self):
        with tempfile.TemporaryDirectory() as bundle:
            inconsistent = summary(passed=3)
            inconsistent["totalTestCount"] = 4
            with patch("holo_build.subprocess.run", return_value=subprocess.CompletedProcess(
                [], 0, stdout=json.dumps(inconsistent), stderr=""
            )):
                with self.assertRaisesRegex(ValueError, "分类计数不一致"):
                    read_test_summary(bundle)

    def test_host_crash_counts_even_if_console_missed_the_failure_line(self):
        crashed = summary(passed=2, failed=1, result="Failed")
        with tempfile.TemporaryDirectory() as bundle:
            with patch("holo_build.subprocess.run", return_value=subprocess.CompletedProcess(
                [], 0, stdout=json.dumps(crashed), stderr=""
            )):
                actual = read_test_summary(bundle)
        self.assertEqual(actual["totalTestCount"], 3)
        self.assertIn("失败 1 项", check_test_summary(actual, expected=3)[0])

    def test_valid_run_zero_cases_skipped_only_and_wrong_count(self):
        self.assertEqual(check_test_summary(summary(passed=3, skipped=1, expected_failures=1), expected=5), [])
        self.assertTrue(check_test_summary(summary(), expected=0))
        self.assertTrue(check_test_summary(summary(skipped=1), expected=1))
        self.assertTrue(check_test_summary(summary(passed=1), expected=2))


if __name__ == "__main__":
    unittest.main()
