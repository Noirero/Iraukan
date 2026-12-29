"""Prepare one ARM64 GitHub release from a checked-out, explicitly selected commit."""

import hashlib
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import urlencode

REPO = "Noirero/Iraukan"
BETA = "c078bbb5af0d981625e1f05b52e0618c1111002c4ff2b2f11dc08a7bab702505"
KIKO = "b49fcc1a879b7dab15f223f7431dfbee447dbe268d1578fc549340c430ddc87f"
ABI = "arm64-v8a"
LIMIT = 95 * 1024 * 1024


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def run(*args):
    return subprocess.check_output(args, text=True).strip()


def api(route, *args):
    return json.loads(run("gh", "api", f"repos/{REPO}/{route}", *args))


def version_parts(version):
    require(re.fullmatch(r"[1-9]\d{0,2}(\.(0|[1-9]\d{0,2})){2}", version, re.ASCII),
            "Use X.Y.Z with no leading zeros, X=1..999 and Y,Z=0..999")
    return tuple(map(int, version.split(".")))


def plan(channel, version, sha, number, pin):
    require(channel in ("stable", "beta") and re.fullmatch("[0-9a-f]{40}", sha), "Invalid channel or SHA")
    major, minor, patch = version_parts(version)
    beta = channel == "beta"
    if beta:
        require(1700000000 <= number <= 2099997999, "Beta code outside reserved range")
        pin = BETA
    else:
        require(number == major * 1000000 + minor * 1000 + patch, "Invalid stable code")
        require(re.fullmatch("[0-9a-f]{64}", pin) and pin not in (BETA, KIKO), "Invalid production pin")
    name = version + ("-beta" if beta else "")
    return dict(channel=channel, sha=sha, package="com.noirero.hiraukan" + (".beta" if beta else ""),
                versionName=name, versionCode=number + 2000, abi=ABI, certificateSha256=pin,
                file=f"Hiraukan{'-Beta' if beta else ''}-android-{ABI}_{version.replace('.', '')}.apk")


def check_history(candidate, releases):
    beta = candidate["channel"] == "beta"
    version = version_parts(candidate["versionName"].removesuffix("-beta"))
    for release in releases:
        if release["prerelease"] is not beta:
            continue
        tag = release["tag_name"]
        require(tag.startswith("v") and tag.endswith("-beta") == beta, "Unexpected channel tag")
        previous = version_parts(tag[1:].removesuffix("-beta"))
        require(version > previous, "Version must exceed previous releases and drafts")
        apk, = [a for a in release["assets"] if a["name"].endswith(".apk")]
        package, abi, code, digest = apk["label"].split(":")
        require(package == candidate["package"] and abi == ABI and apk["state"] == "uploaded"
                and re.fullmatch("[0-9a-f]{64}", digest) and apk["digest"] == "sha256:" + digest
                and 0 < int(code) < candidate["versionCode"], "Invalid previous APK or versionCode rollback")


def preflight(candidate):
    branch = "beta" if candidate["channel"] == "beta" else "main"
    sha = candidate["sha"]
    require(os.environ["GITHUB_REPOSITORY"] == REPO and os.environ["GITHUB_EVENT_NAME"] == "workflow_dispatch"
            and os.environ["GITHUB_REF"] == "refs/heads/" + branch
            and sha == os.environ["GITHUB_SHA"] == run("git", "rev-parse", "HEAD")
            and sha == api("branches/" + branch)["commit"]["sha"], "Wrong repository, ref or commit")
    tag = "v" + candidate["versionName"]
    require(not tag_exists(tag), "Tag already exists")
    pages = api("releases?per_page=100", "--paginate", "--slurp")
    check_history(candidate, (item for page in pages for item in page))


def tag_exists(tag):
    return any(ref["ref"] == "refs/tags/" + tag for ref in api("git/matching-refs/tags/" + tag))


def check_identity(candidate, badging, signing):
    label = "Hiraukan Beta" if candidate["channel"] == "beta" else "Hiraukan"
    package, = re.findall(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']+)'", badging, re.M)
    require(package == (candidate["package"], str(candidate["versionCode"]), candidate["versionName"])
            and f"application-label:'{label}'" in badging.splitlines()
            and re.findall(r"^native-code: (.+?) *$", badging, re.M) == [f"'{ABI}'"]
            and "application-debuggable" not in badging, "Wrong APK identity, version or ABI")
    certs = re.findall(r"certificate SHA-256 digest: ([0-9a-f]{64})$", signing, re.M)
    require(set(certs) == {candidate["certificateSha256"]}
            and not re.search(r"CN\s*=\s*Android\s+Debug", signing, re.I), "Unexpected APK signer")


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify(candidate, apk):
    require(apk.name == candidate["file"] and 0 < apk.stat().st_size <= LIMIT, "Wrong APK name or size")
    tools = Path(os.environ["BUILD_TOOLS"])
    check_identity(candidate, run(tools / "aapt", "dump", "badging", apk),
                   run(tools / "apksigner", "verify", "--print-certs", apk))
    return dict(candidate, size=apk.stat().st_size, sha256=sha256(apk))


def encode(metadata):
    return (json.dumps(metadata, indent=2, sort_keys=True) + "\n").encode()


def check_draft(draft, metadata, assets):
    require(draft["draft"] is True and draft["prerelease"] is (metadata["channel"] == "beta")
            and draft["tag_name"] == "v" + metadata["versionName"] and draft["target_commitish"] == metadata["sha"],
            "Unexpected draft identity")
    require(len(draft["assets"]) == len(assets), "Unexpected draft assets")
    for path, label in assets:
        asset, = [a for a in draft["assets"] if a["name"] == path.name]
        # Compare GitHub's readback to the verified snapshot, even if the
        # working files have since changed.
        if path.name == metadata["file"]:
            size, digest = metadata["size"], metadata["sha256"]
        else:
            encoded = encode(metadata)
            size, digest = len(encoded), hashlib.sha256(encoded).hexdigest()
        require(asset["state"] == "uploaded" and asset["label"] == label
                and asset["size"] == size and asset["digest"] == "sha256:" + digest,
                "Uploaded asset differs from verified file")


def stage(metadata, apk, manifest):
    beta = metadata["channel"] == "beta"
    tag = "v" + metadata["versionName"]
    label = f"{metadata['package']}:{ABI}:{metadata['versionCode']}:{metadata['sha256']}"
    assets = [(apk, label), (manifest, "Verified Android APK metadata")]
    preflight(metadata)
    draft = api("releases", "--method", "POST", "-f", "tag_name=" + tag, "-f", "target_commitish=" + metadata["sha"],
                "-f", "name=Hiraukan " + metadata["versionName"], "-f", "body=" + os.environ["RELEASE_NOTES"],
                "-F", "draft=true", "-F", "prerelease=" + str(beta).lower())
    check_draft(draft, metadata, [])
    release_id = int(draft["id"])
    for path, asset_label in assets:
        query = urlencode(dict(name=path.name, label=asset_label))
        url = f"https://uploads.github.com/repos/{REPO}/releases/{release_id}/assets?{query}"
        run("gh", "api", url, "--method", "POST", "-H", "Content-Type: application/octet-stream", "--input", path)
    route = f"releases/{release_id}"
    check_draft(api(route), metadata, assets)
    branch = "beta" if beta else "main"
    require(api("branches/" + branch)["commit"]["sha"] == metadata["sha"]
            and not tag_exists(tag), "Branch or tag moved during upload")
    print(f"Verified draft {release_id}: {tag} at {metadata['sha']}")
    # Only the separate Beta prerelease dispatch authorizes publication.
    if beta:
        api(route, "--method", "PATCH", "-F", "draft=false", "-F", "prerelease=true")


def main():
    action, channel = sys.argv[1:]
    version = os.environ["VERSION"].removeprefix("v")
    major, minor, patch = version_parts(version)
    if action == "plan":
        number = int(time.time()) if channel == "beta" else major * 1000000 + minor * 1000 + patch
    else:
        number = int(os.environ["BUILD_NUMBER"])
    candidate = plan(channel, version, os.environ["CANDIDATE_SHA"], number, os.getenv("CERT_SHA256", ""))
    if action == "plan":
        preflight(candidate)
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print(f"version={version}\nnumber={number}\nfile={candidate['file']}", file=out)
        return
    require(action in ("verify", "stage"), "Invalid action")
    apk = Path("dist") / candidate["file"]
    metadata = verify(candidate, apk)
    manifest = apk.with_suffix(".json")
    encoded = encode(metadata)
    if action == "verify":
        manifest.write_bytes(encoded)
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            print("manifest=" + sha256(manifest), file=out)
        print(encoded.decode())
    else:
        require(manifest.read_bytes() == encoded and sha256(manifest) == os.environ["EXPECTED_MANIFEST"],
                "Artifact metadata differs from verified build")
        stage(metadata, apk, manifest)


if __name__ == "__main__":
    main()
