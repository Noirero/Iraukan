import base64
import hashlib
import os
import secrets
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

from scripts import android_release as release

SHA = "a" * 40
PIN = "b" * 64


class AndroidReleaseTest(unittest.TestCase):
    def setUp(self):
        self.stable = release.plan("stable", "3.8.3", SHA, 3008003, PIN)
        self.beta = release.plan("beta", "3.8.3", SHA, 1800000000, "")

    def test_reserved_codes_and_pins(self):
        self.assertEqual(self.stable["versionCode"], 3010003)
        self.assertEqual(self.beta["versionCode"], 1800002000)
        self.assertEqual(self.beta["versionName"], "3.8.3-beta")
        high = release.plan("stable", "999.999.999", SHA, 999999999, PIN)
        low = release.plan("beta", "1.0.0", SHA, 1700000000, "")
        self.assertLess(high["versionCode"], low["versionCode"])
        for pin in ("", release.BETA, release.KIKO, "f" * 63):
            with self.assertRaises(ValueError):
                release.plan("stable", "3.8.3", SHA, 3008003, pin)
        for version in ("0.1.0", "1.01.2", "1.0.1000", "1.0.0-beta", "1.2.3\n", "1.2.3;exit"):
            with self.assertRaises(ValueError):
                release.version_parts(version)
        for number in (1699999999, 2099998000):
            with self.assertRaises(ValueError):
                release.plan("beta", "3.8.3", SHA, number, "")

    def test_downgrades_and_reused_versions_fail(self):
        asset = dict(name="old.apk", state="uploaded", digest="sha256:" + PIN,
                     label=f"com.noirero.hiraukan:arm64-v8a:3010002:{PIN}")
        old = dict(prerelease=False, tag_name="v3.8.2", assets=[asset])
        release.check_history(self.stable, [old])
        release.check_history(self.beta, [old])
        for tag in ("v3.8.3", "v3.10.0", "v3.8.1-beta"):
            with self.assertRaises(ValueError):
                release.check_history(self.stable, [dict(old, tag_name=tag)])
        asset["label"] = asset["label"].replace("3010002", "3010003")
        with self.assertRaises(ValueError):
            release.check_history(self.stable, [old])

    def test_exact_checkout_and_live_branch(self):
        env = dict(GITHUB_REPOSITORY=release.REPO, GITHUB_EVENT_NAME="workflow_dispatch",
                   GITHUB_SHA=SHA, GITHUB_REF="refs/heads/main")
        with patch.dict(os.environ, env), patch.object(release, "run", return_value=SHA), \
                patch.object(release, "api") as api:
            api.side_effect = [{"commit": {"sha": SHA}}, [], [[]]]
            release.preflight(self.stable)
            api.side_effect = [{"commit": {"sha": "c" * 40}}]
            with self.assertRaises(ValueError):
                release.preflight(self.stable)
            for key in env:
                with patch.dict(os.environ, {key: "wrong"}), self.assertRaises(ValueError):
                    release.preflight(self.stable)

    def test_badging_and_signer(self):
        badging = ("package: name='com.noirero.hiraukan' versionCode='3010003' versionName='3.8.3'\n"
                   "application-label:'Hiraukan'\nnative-code: 'arm64-v8a' ")
        signer = f"Signer #1 certificate SHA-256 digest: {PIN}"
        release.check_identity(self.stable, badging, signer)
        for original, replacement in [("hiraukan", "hiraukan.beta"), ("3010003", "3010002"),
                                      ("3.8.3", "3.8.3-beta"), ("arm64-v8a", "arm64-v8a' 'x86")]:
            with self.assertRaises(ValueError):
                release.check_identity(self.stable, badging.replace(original, replacement), signer)
        for wrong in ("", signer.replace(PIN, release.BETA), signer.replace(PIN, release.KIKO),
                      signer.replace(PIN, SHA + "a" * 24), signer + "\nCN=Android Debug",
                      signer + "\n" + signer.replace(PIN, release.BETA)):
            with self.assertRaises(ValueError):
                release.check_identity(self.stable, badging, wrong)

    def test_upload_readback_and_publication_boundary(self):
        for candidate in [self.stable, self.beta]:
            beta = candidate is self.beta
            with tempfile.TemporaryDirectory() as root:
                apk = Path(root) / candidate["file"]
                apk.write_bytes(b"fixture")
                metadata = dict(candidate, size=7, sha256=release.sha256(apk))
                manifest = apk.with_suffix(".json")
                manifest.write_bytes(release.encode(metadata))
                draft = dict(id=7, draft=True, prerelease=beta, target_commitish=SHA,
                             tag_name="v" + candidate["versionName"], assets=[])

                def upload(*args):
                    query = parse_qs(urlsplit(args[2]).query)
                    path = args[-1]
                    self.assertEqual(query["name"], [path.name])
                    draft["assets"].append(dict(name=path.name, label=query["label"][0],
                                                state="uploaded", digest="sha256:" + release.sha256(path),
                                                size=path.stat().st_size))

                with patch.dict(os.environ, RELEASE_NOTES="fixture"), patch.object(release, "preflight"), \
                        patch.object(release, "run", side_effect=upload), patch.object(release, "api") as api:
                    api.side_effect = [draft, draft, {"commit": {"sha": SHA}}, [], {}]
                    release.stage(metadata, apk, manifest)
                    self.assertEqual(len(draft["assets"]), 2)
                    self.assertIn("draft=true", api.call_args_list[0].args)
                    self.assertEqual(api.call_count, 5 if beta else 4)
                    self.assertEqual("draft=false" in api.call_args.args, beta)
                assets = [(apk, draft["assets"][0]["label"]), (manifest, "Verified Android APK metadata")]
                for field in ("label", "digest", "size", "state", "name"):
                    for item in draft["assets"]:
                        with patch.dict(item, {field: "wrong"}), self.assertRaises(ValueError):
                            release.check_draft(draft, metadata, assets)
                for field in ("draft", "target_commitish", "tag_name", "prerelease"):
                    with patch.dict(draft, {field: None}), self.assertRaises(ValueError):
                        release.check_draft(draft, metadata, assets)
                apk.write_bytes(b"changed")
                draft["assets"][0]["digest"] = "sha256:" + release.sha256(apk)
                with self.assertRaises(ValueError):
                    release.check_draft(draft, metadata, assets)

    def test_private_signing_inputs(self):
        # Exercise the actual pre-build helper with inert bytes. Never invoke Gradle or publish.
        store = secrets.token_hex(11) + "_-"
        key = secrets.token_urlsafe(24)
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            env = dict(PATH=os.environ["PATH"], RUNNER_TEMP=temp, KEY_ALIAS="hiraukan", CERT_SHA256=PIN,
                       STORE_B64=base64.b64encode(b"fixture").decode(), PYTHON=sys.executable,
                       GITHUB_OUTPUT=str(root / "output"), GITHUB_STEP_SUMMARY=str(root / "summary"))
            probe = """source scripts/prepare_android_signing.sh
"$PYTHON" - <<'PY'
import hashlib, os, pathlib, stat
assert not {'STORE_PASSWORD', 'KEY_PASSWORD', 'STORE_B64'} & os.environ.keys()
p = pathlib.Path(os.environ['HIRAUKAN_PROD_SIGNING_FILE'])
props = dict(line.split('=', 1) for line in p.read_text().splitlines())
k = pathlib.Path(props['storeFile'])
assert k.parent == p.parent and p.parent.parent == pathlib.Path(os.environ['RUNNER_TEMP']).resolve()
assert stat.S_IMODE(p.parent.stat().st_mode) == 0o700
assert all(stat.S_IMODE(f.stat().st_mode) == 0o600 for f in (p, k))
assert k.read_bytes() == b'fixture' and props['keyAlias'] == 'hiraukan'
assert props['certificateSha256'] == os.environ['CERT_SHA256']
for name in ('storePassword', 'keyPassword'):
    assert hashlib.sha256(props[name].encode()).hexdigest() == os.environ[name]
PY
exit "$RESULT"
"""
            for a, b, result in [(store, key, 0), (key, key, 0), (key, store, 17)]:
                values = dict(env, STORE_PASSWORD=a, KEY_PASSWORD=b, RESULT=str(result),
                              storePassword=hashlib.sha256(a.encode()).hexdigest(),
                              keyPassword=hashlib.sha256(b.encode()).hexdigest())
                run = subprocess.run(["bash", "-c", probe], env=values, capture_output=True)
                self.assertEqual(run.returncode, result)
                self.assertTrue(not run.stdout and not run.stderr)
                self.assertFalse(list(root.iterdir()))
            def check(code, command=":", **overrides):
                values = dict(env, STORE_PASSWORD=store, KEY_PASSWORD=key)
                values.update(overrides)
                run = subprocess.run(["bash", "-c", "source scripts/prepare_android_signing.sh\n" + command],
                                     env=values, capture_output=True)
                self.assertEqual(run.returncode, 1 if code else 0)
                expected = f"::error::{code}\n".encode() if code else b""
                self.assertTrue(not run.stdout and run.stderr == expected, "Unexpected diagnostic: " + code)
                self.assertFalse(list(root.iterdir()))

            for field in ("STORE_PASSWORD", "KEY_PASSWORD"):
                check("MISSING_" + field, **{field: ""})
                for invalid in (store[:-1], key + "!", key + "\n", key + "é"):
                    check("INVALID_" + field, **{field: invalid})
            check("MISSING_KEYSTORE_B64", STORE_B64="")
            check("INVALID_BASE64", STORE_B64=env["STORE_B64"][:-1])
            check("INVALID_BASE64", STORE_B64="invalid!")
            check("INVALID_ALIAS", KEY_ALIAS="bad\nalias")
            check("INVALID_CERT_PIN", CERT_SHA256="bad")
            check("STORE_FORMAT", "preflight_signing")
            check("PREFLIGHT_FAILED", "java() { echo '::warning::dummy'; return 1; }; preflight_signing")
            for code, message in [
                ("BUILD_COMPILE", "Execution failed for task ':app:compileFlutterBuildProdRelease'."),
                ("BUILD_SIGNING", "Execution failed for task ':app:validateSigningProdRelease'."),
                ("BUILD_PACKAGING", "Execution failed for task ':app:packageProdRelease'."),
                ("BUILD_DEPENDENCIES", "Could not resolve all files for configuration"),
                ("BUILD_DISK", "No space left on device"),
                ("BUILD_UNKNOWN", "::error::untrusted text"),
                ("", "successful build"),
            ]:
                check(code, """private_build bash -c 'echo "$MESSAGE"; echo "::warning::dummy" >&2; exit "$STATUS"'""",
                      MESSAGE=message, STATUS="17" if code else "0")

    def test_workflows_stay_separate(self):
        root = Path(".github/workflows")
        stable = (root / "stable_draft.yml").read_text()
        self.assertIn("on:\n  workflow_dispatch:", stable)
        for field in ("STORE_PASSWORD", "KEY_PASSWORD"):
            self.assertIn(field + ": ${{ secrets.HIRAUKAN_PROD_" + field + " }}", stable)
        self.assertNotIn("secrets.HIRAUKAN_PROD_PASSWORD", stable)
        self.assertIn("source scripts/prepare_android_signing.sh\n          preflight_signing\n"
                      "          private_build flutter build apk", stable)
        self.assertIn("STORE_B64: ${{ secrets.HIRAUKAN_PROD_KEYSTORE_B64 }}", stable)
        self.assertIn("KEY_ALIAS: ${{ vars.HIRAUKAN_PROD_ALIAS }}", stable)
        self.assertIn("CERT_SHA256: ${{ vars.HIRAUKAN_PROD_CERT_SHA256 }}", stable)
        for required in ("refs/heads/main", "inputs.candidate_sha == github.sha", "environment: hiraukan-production",
                         "--flavor prod --target-platform android-arm64 --split-per-abi",
                         "plan stable", "verify stable", "stage stable"):
            self.assertIn(required, stable)
        for forbidden in ("upload-artifact", "stage beta", "draft=false", "pull_request:", "push:"):
            self.assertNotIn(forbidden, stable)
        for workflow in root.glob("*.yml"):
            if workflow.name == "stable_draft.yml":
                continue
            text = workflow.read_text()
            self.assertNotIn("secrets.HIRAUKAN_PROD", text)
            self.assertEqual("stage beta" in text, workflow.name == "build.yml")
            if workflow.name != "build.yml":
                self.assertNotIn("contents: write", text)
