#!/usr/bin/env python3
"""Bump every pinned dependency that has a newer stable upstream release.

    python3 helpers/bump-versions.py [--commit] [--output DIR]

The script finds the releases with helpers/watch-versions.py. For each one it
changes the version and the digest or checksum of the pin, and the documents
that name the version. A bump of AvalancheGo also regenerates docs/config/.

The script does not judge a release. Read the release notes and run the
examples before you merge a bump ("Where to make a change" in AGENTS.md).

A bump that fails, for example because its image is not published yet, changes
no file and does not stop the others. The exit status is 1 if a bump failed
and none succeeded. If the latest release of any pin cannot be found, the
script changes nothing: a partial answer would look like another set of bumps.

--commit makes one commit for each bump, with the workflow bot as its author.
Only the version watch workflow needs it.
--output writes title.txt and body.md for a pull request, if a pin changed.

It needs Docker with buildx, and network access. GITHUB_TOKEN is optional and
raises the rate limit of the GitHub API.
"""

import argparse
import importlib.util
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import quote


ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("watch_versions", ROOT / "helpers/watch-versions.py")
watch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)

CONSTANTS = "src/config/constants.star"
EXAMPLE = "examples/pos.yml"
SETUP = ".github/actions/setup-kurtosis/action.yml"
# The author of the commits. helpers/open-bump-pr.sh replaces a branch only if
# every commit on it has this author.
BOT_NAME = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"

# Component -> key in IMAGES, image repository, prefix of the image tag.
IMAGES = {
    "AvalancheGo": ("avalanchego", "avaplatform/avalanchego", "v"),
    "Subnet-EVM image": ("subnet_evm", "avaplatform/subnet-evm", "v"),
    "Signature aggregator": ("signature_aggregator", "avaplatform/signature-aggregator", "v"),
    "ICM relayer": ("icm_relayer", "avaplatform/icm-relayer", "v"),
    "Alloy": ("alloy", "grafana/alloy", "v"),
    "Grafana": ("grafana", "grafana/grafana", ""),
    "Loki": ("loki", "grafana/loki", ""),
    "Prometheus": ("prometheus", "prom/prometheus", "v"),
}
# The scope of the commit of each component.
SCOPES = {
    "AvalancheGo": "", "Signature aggregator": "(l1)", "ICM relayer": "(l1)", "Alloy": "(observability)",
    "Grafana": "(observability)", "Loki": "(observability)", "Prometheus": "(observability)",
    "Kurtosis CLI": "(ci)", "Foundry": "(contracts)", "platform-cli": "(tools)",
}
GENERATED = ("node.yml", "l1-chain.yml", "c-chain.yml")
HAND_WRITTEN = ("l1-genesis.yml", "l1-subnet.yml", "p-x-chain.yml")
FAILURES = (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError)


class Edits:
    """Text replacements that reach the disk together, or not at all."""

    def __init__(self, root):
        self.root = root
        self.files = {}

    def replace(self, path, old, new, count=1):
        """Replace `old`, which must occur exactly `count` times."""
        text = self.files.get(path) or (self.root / path).read_text()
        if text.count(old) != count:
            raise ValueError("{}: expected {} of {!r}, found {}".format(path, count, old, text.count(old)))
        self.files[path] = text.replace(old, new)

    def replace_checksum(self, path, prefix, new):
        """Replace the one SHA-256 (64 hex digits) that follows `prefix`."""
        text = self.files.get(path) or (self.root / path).read_text()
        self.files[path], found = re.subn(re.escape(prefix) + "[0-9a-f]{64}", lambda _: prefix + new, text)
        if found != 1:
            raise ValueError("{}: expected one checksum after {!r}, found {}".format(path, prefix, found))

    def write(self):
        for path, text in self.files.items():
            (self.root / path).write_text(text)


def run(*command):
    """Run a command and return its output; its error output joins the exception."""
    result = subprocess.run(command, capture_output=True, text=True, timeout=900)
    if result.returncode:
        raise ValueError("{} failed: {}".format(" ".join(command[:3]), result.stderr.strip()[-500:]))
    return result.stdout


def checksum(value):
    """Return the hex digits of a `sha256:` digest."""
    match = re.fullmatch(r"sha256:([0-9a-f]{64})", value or "")
    if not match:
        raise ValueError("not a SHA-256 digest: {!r}".format(value))
    return match[1]


def image_checksum(reference):
    """Return the digest of a multi-platform image index, without `sha256:`."""
    index = json.loads(run("docker", "buildx", "imagetools", "inspect", reference, "--format", "{{json .Manifest}}"))
    platforms = {(m.get("platform") or {}).get("architecture") for m in index.get("manifests", [])}
    if not {"amd64", "arm64"} <= platforms:
        raise ValueError(reference + " is not published for both amd64 and arm64")
    return checksum(index["digest"])


def asset_checksum(fetch, repo, tag, name):
    """Return the SHA-256 that GitHub recorded for a release asset."""
    release = fetch("/repos/{}/releases/tags/{}".format(repo, quote(tag, safe="")))
    for asset in release["assets"]:
        if asset["name"] == name:
            return checksum(asset.get("digest"))
    raise ValueError("release {} of {} has no asset {}".format(tag, repo, name))


def bump_image(edits, name, old, new):
    """Change one entry of IMAGES, and the example that shows its tag."""
    key, repository, prefix = IMAGES[name]
    old_tag, new_tag = (prefix + value.removeprefix("v") for value in (old, new))
    sha = image_checksum(repository + ":" + new_tag)
    edits.replace_checksum(CONSTANTS, '"{}": "{}@sha256:'.format(key, repository), sha)
    # Two images carry the AvalancheGo version; the text after it differs.
    comment, end = {"AvalancheGo": ("AvalancheGo", ". Runs"), "Subnet-EVM image": ("AvalancheGo", " with")}.get(name, (name, ". "))
    edits.replace(CONSTANTS, "# {} {}{}".format(comment, old, end), "# {} {}{}".format(comment, new, end))
    line = "#   {}: {}:".format(key, repository)
    edits.replace(EXAMPLE, line + old_tag, line + new_tag)
    return sha


def bump_avalanchego(edits, old, new, fetch):
    """Change both node images, the tools image, and every document that names the release."""
    sha = bump_image(edits, "AvalancheGo", old, new)
    bump_image(edits, "Subnet-EVM image", old, new)
    edits.replace_checksum("tools/Dockerfile", "COPY --from=avaplatform/avalanchego@sha256:", sha)
    for row in ("AvalancheGo, for the Primary Network", "AvalancheGo with Subnet-EVM, for the L1 nodes"):
        edits.replace("README.md", "| {} | {} |".format(row, old), "| {} | {} |".format(row, new))
    commit = fetch("/repos/ava-labs/avalanchego/commits/" + new)["sha"]
    agents = (edits.root / "AGENTS.md").read_text()
    row = re.search(r"\| AvalancheGo \| {}, commit `[0-9a-f]{{40}}` \|".format(re.escape(old)), agents)
    if not row or not re.fullmatch("[0-9a-f]{40}", commit):
        raise ValueError("cannot update the AvalancheGo commit in AGENTS.md")
    edits.replace("AGENTS.md", row[0], "| AvalancheGo | {}, commit `{}` |".format(new, commit))
    for file in HAND_WRITTEN:
        edits.replace("docs/config/" + file, old + ")", new + ")")
    return commit


def bump(edits, name, old, new, tag, fetch):
    """Collect the edits of one component."""
    if name in IMAGES:
        bump_image(edits, name, old, new)
        edits.replace("README.md", "| {} | {} |".format(name, old), "| {} | {} |".format(name, new))
    elif name == "Kurtosis CLI":
        # The archives have their own repository, with the same tags.
        sha = asset_checksum(fetch, "kurtosis-tech/kurtosis-cli-release-artifacts", tag,
                             "kurtosis-cli_{}_linux_amd64.deb".format(new))
        edits.replace(SETUP, "KURTOSIS_VERSION: " + old, "KURTOSIS_VERSION: " + new)
        edits.replace_checksum(SETUP, "KURTOSIS_SHA256: ", sha)
        edits.replace("README.md", "CI uses version {}.".format(old), "CI uses version {}.".format(new))
    elif name == "Foundry":
        image = "ghcr.io/foundry-rs/foundry:"
        sha = image_checksum(image + new)
        edits.replace("contracts/Dockerfile", "# Developer-only compiler image. Foundry {},".format(old),
                      "# Developer-only compiler image. Foundry {},".format(new))
        edits.replace("contracts/Dockerfile", image + old + "@", image + new + "@")
        edits.replace_checksum("contracts/Dockerfile", image + new + "@sha256:", sha)
        bump_archive(edits, "FOUNDRY", old, new, "foundry-rs/foundry", tag, "foundry_{}_linux_{}.tar.gz", fetch)
    elif name == "platform-cli":
        bump_archive(edits, "PLATFORM_CLI", old, new, "ava-labs/platform-cli", tag, "platform-cli_{}_linux_{}.tar.gz", fetch)
    else:
        raise ValueError("no bump is defined for " + name)


def bump_archive(edits, argument, old, new, repo, tag, asset, fetch):
    """Change the version and both checksums of a release archive in the tools image."""
    line = "ARG {}_VERSION=".format(argument)
    edits.replace("tools/Dockerfile", line + old + "\n", line + new + "\n")
    for arch in ("amd64", "arm64"):
        edits.replace_checksum("tools/Dockerfile", "ARG {}_SHA256_{}=".format(argument, arch.upper()),
                               asset_checksum(fetch, repo, tag, asset.format(new, arch)))


def regenerate_references(root, commit):
    """Regenerate docs/config/ from the pinned images and the source of `commit`.

    Return a line for each file that lost options. Upstream may have removed
    them, or moved their description to a file that the generator does not read.
    On a failure, restore the files: the generator writes them one by one.
    """
    def options(text):
        return set(re.findall(r"^ *#([a-z0-9-]+):", text, re.M))

    files = [root / "docs/config" / name for name in GENERATED]
    before = [file.read_text() for file in files]
    try:
        with tempfile.TemporaryDirectory() as checkout:
            run("git", "init", "--quiet", checkout)
            run("git", "-C", checkout, "fetch", "--quiet", "--depth", "1",
                "https://github.com/ava-labs/avalanchego.git", commit)
            run(sys.executable, str(root / "helpers/gen-config-reference.py"), "--avalanchego", checkout)
    except FAILURES:
        for file, text in zip(files, before):
            file.write_text(text)
        raise
    lost = [(file.name, sorted(options(text) - options(file.read_text()))) for file, text in zip(files, before)]
    return ["docs/config/{} lost options: {}. Check that upstream removed them, or fix "
            "helpers/gen-config-reference.py".format(name, ", ".join(names)) for name, names in lost if names]


def commit_all(root, subject, body):
    """Commit the changes of tracked files as the workflow bot."""
    identity = ["-c", "user.name=" + BOT_NAME, "-c", "user.email=" + BOT_EMAIL]
    run("git", "-C", str(root), *identity, "commit", "--quiet", "--all", "-m", subject, "-m", body)


def outdated(current_pins, fetch):
    """Return (name, old, new, repo, tag) of each pin that is behind a stable release."""
    result = []
    for name, repo, prefix, old in current_pins:
        if name == "Subnet-EVM image":
            continue  # Moves with AvalancheGo: both images are one release.
        tag = watch.latest_release(repo, prefix, fetch)
        number = tag.removeprefix(prefix).removeprefix("v")
        if watch.version(number) > watch.version(old):
            result.append((name, old, ("v" if old.startswith("v") else "") + number, repo, tag))
    return result


def bump_all(root, targets, fetch, commit=False):
    """Apply the result of `outdated`.

    Return the bumps (name, old, new, link), the number of failed steps, and
    the lines that tell a person what is left to do.
    """
    done, failed, problems = [], 0, []
    for name, old, new, repo, tag in targets:
        try:
            edits = Edits(root)
            if name == "AvalancheGo":
                upstream = bump_avalanchego(edits, old, new, fetch)
            else:
                bump(edits, name, old, new, tag, fetch)
            edits.write()
        except FAILURES as error:
            failed += 1
            problems.append("{} is not bumped to {}: {}".format(name, new, error))
            continue
        if name == "AvalancheGo":
            try:
                problems += regenerate_references(root, upstream)
            except FAILURES as error:
                failed += 1
                problems.append("docs/config/ is not regenerated for AvalancheGo {}: {}".format(new, error))
        link = "https://github.com/{}/releases/tag/{}".format(repo, quote(tag, safe=""))
        if commit:
            commit_all(root, "build{}: bump {} to {}".format(SCOPES[name], name, new), "Release notes: " + link)
        done.append((name, old, new, link))
    return done, failed, problems


def pull_request(targets, done, failed, problems):
    """Return the title and the body of the pull request."""
    title = "build: bump " + ", ".join("{} to {}".format(name, new) for name, _, new, _ in done)
    lines = ["The version watch found newer stable releases. `helpers/bump-versions.py` wrote this change.", "",
             "| Component | From | To |", "| --- | --- | --- |"]
    lines += ["| {} | {} | [{}]({}) |".format(name, old, new, link) for name, old, new, link in done]
    if problems:
        lines += ["", "**Needs work by hand:**", ""]
        # An error can quote the output of a tool: keep it on one line, as code.
        lines += ["- `{}`".format(" ".join(problem.replace("`", "'").split())) for problem in problems]
    lines += ["", "Before you merge:", "",
              "- [ ] Read the release notes for breaking changes.",
              "- [ ] Select \"Approve workflows to run\" below. GitHub holds back the workflows of a pull request "
              "that a workflow opened. `package checks` and `functionality tests` must pass."]
    for name, old, new, _ in done:
        if name == "AvalancheGo":
            lines += [
                "- [ ] Compare the hand-written files in `docs/config/` with [the upstream changes]"
                "(https://github.com/ava-labs/avalanchego/compare/{}...{}). Only their version changed here.".format(old, new),
                "- [ ] Add a new network upgrade to `static_files/upgrade.json`, if the release has one."]
    # helpers/open-bump-pr.sh compares these lines to find out if a pull
    # request already proposes the same releases, and how much of them failed.
    lines += ["", "<!-- version-watch: {} -->".format("; ".join("{} {}".format(name, new) for name, _, new, *_ in targets)),
              "<!-- failed-steps: {} -->".format(failed)]
    return title, "\n".join(lines) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--commit", action="store_true", help="make one commit for each bump")
    parser.add_argument("--output", type=Path, help="write title.txt and body.md for a pull request here")
    args = parser.parse_args()
    if args.commit and run("git", "-C", str(ROOT), "status", "--porcelain", "--untracked-files=no"):
        raise SystemExit("--commit needs a clean working tree")
    fetch = watch.github_client(os.environ.get("GITHUB_TOKEN"))
    try:
        targets = outdated(watch.pins(ROOT), fetch)
    except FAILURES as error:
        print("::error title=Version bump::Cannot find the latest releases: " + " ".join(str(error).split()))
        return 1
    done, failed, problems = bump_all(ROOT, targets, fetch, args.commit)
    for name, old, new, _ in done:
        print("Bumped {}: {} -> {}".format(name, old, new))
    for problem in problems:
        print("::warning title=Version bump::" + " ".join(problem.split()))
    if not done:
        print("No pin changed.")
    elif args.output:
        title, body = pull_request(targets, done, failed, problems)
        args.output.mkdir(parents=True, exist_ok=True)
        (args.output / "title.txt").write_text(title + "\n")
        (args.output / "body.md").write_text(body)
    return 1 if failed and not done else 0


if __name__ == "__main__":
    sys.exit(main())
