import os
import subprocess
import tempfile
import unittest
from pathlib import Path


class PromotionValidationTest(unittest.TestCase):
    def setUp(self):
        self.head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()

    def check(self, valid, **overrides):
        with tempfile.TemporaryDirectory() as tmp:
            summary = Path(tmp) / "summary"
            env = dict(PATH=os.environ["PATH"], GITHUB_REPOSITORY="Noirero/Iraukan",
                       GITHUB_SHA=self.head, EXPECTED_SHA=self.head,
                       GITHUB_REF="refs/heads/validation/example", GITHUB_EVENT_NAME="workflow_dispatch",
                       BROWSER_PR="", BETA_SHA="", EMULATOR_ONLY="false", GITHUB_STEP_SUMMARY=str(summary))
            result = subprocess.run(["bash", "scripts/check_promotion_checkout.sh"],
                                    env={**env, **overrides}, text=True, capture_output=True)
            self.assertEqual(result.returncode, 0 if valid else 1, result.stderr)
            self.assertEqual(summary.exists(), valid)
            if valid:
                self.assertIn(self.head, summary.read_text())
            else:
                self.assertIn("::error::", result.stderr)

    def test_dispatch_is_pinned_and_separate_from_beta_acceptance(self):
        self.check(True)
        for key, value in [
            ("GITHUB_REPOSITORY", "other/repo"), ("GITHUB_EVENT_NAME", "push"),
            ("GITHUB_REF", "refs/heads/main"), ("GITHUB_REF", "refs/heads/beta"),
            ("GITHUB_REF", "refs/tags/v1"), ("EXPECTED_SHA", self.head[:12]),
            ("EXPECTED_SHA", "0" * 40), ("GITHUB_SHA", "1" * 40),
            ("BROWSER_PR", "1"), ("BETA_SHA", self.head), ("EMULATOR_ONLY", "true"),
            ("HIRAUKAN_PROD_SIGNING_FILE", "unexpected"),
        ]:
            with self.subTest(key=key, value=value):
                self.check(False, **{key: value})

    def test_merge_ref_requires_both_parents_in_order(self):
        raw = subprocess.check_output(["git", "cat-file", "commit", "HEAD"])
        parents = [line[7:].decode() for line in raw.split(b"\n\n", 1)[0].splitlines()
                   if line.startswith(b"parent ")]
        event = dict(GITHUB_EVENT_NAME="pull_request", GITHUB_REF="refs/pull/1/merge",
                     GITHUB_BASE_REF="main", PR_BASE="0" * 40, PR_HEAD="1" * 40)
        self.check(False, **event)
        if len(parents) == 2:
            self.check(True, **dict(event, PR_BASE=parents[0], PR_HEAD=parents[1]))
            self.check(False, **dict(event, PR_BASE=parents[1], PR_HEAD=parents[0]))

    def test_promotion_jobs_have_no_release_or_artifact_steps(self):
        root = Path(".github/workflows")
        beta = (root / "beta_validation.yml").read_text()
        validate, acceptance = beta.split("\n  browser-acceptance:")
        smoke = acceptance.split("- &android_smoke")[1].split("- name: Build and verify")[0]
        promotion = acceptance.split("\n  promotion-audio:")[1]
        audio = (root / "audio_extension_validation.yml").read_text()
        self.assertIn("inputs.promotion_sha == ''", acceptance.split("needs: validate")[0])
        self.assertIn("pull_request:\n    branches:\n      - beta\n      - main", validate)
        self.assertIn("bash scripts/check_promotion_checkout.sh", validate)
        for text in [validate, promotion]:
            self.assertIn("if: github.base_ref == 'main' || inputs.promotion_sha != ''", text)
        self.assertIn("uses: ./.github/workflows/audio_extension_validation.yml", promotion)
        self.assertIn("needs: promotion-audio", promotion)
        self.assertIn("- *android_smoke", promotion)
        self.assertIn(":app:assembleProdDebug :app:assembleBetaDebug", smoke)
        self.assertIn(":app:connectedBetaDebugAndroidTest", smoke)
        for text in [validate, smoke, promotion, audio]:
            self.assertNotRegex(text, r"flutter build (?!apk --debug )")
            for token in ["secrets", "environment:", "upload-artifact", "contents: write",
                          "prepare_android_signing", ":app:assembleProdRelease", "gh release", "git push"]:
                self.assertNotIn(token, text)
