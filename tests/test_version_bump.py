"""A bump changes every place that names a pin, and its pull request is safe to repeat."""

import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("bump_versions", ROOT / "helpers/bump-versions.py")
bump = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bump)

FILES = ["src/config/constants.star", "examples/pos.yml", "README.md", "AGENTS.md", "tools/Dockerfile",
         "contracts/Dockerfile", ".github/actions/setup-kurtosis/action.yml", "helpers/gen-config-reference.py"]
FILES += ["docs/config/" + name for name in bump.GENERATED + bump.HAND_WRITTEN]
NEW = "99.98.97"
IMAGE_SHA, COMMIT = "1" * 64, "3" * 40
ASSETS = ["kurtosis-cli_{}_linux_amd64.deb", "foundry_v{}_linux_amd64.tar.gz", "foundry_v{}_linux_arm64.tar.gz",
          "platform-cli_{}_linux_amd64.tar.gz", "platform-cli_{}_linux_arm64.tar.gz"]
# A different checksum for each asset, so that a mix-up shows.
ASSET_SHA = {name: digit * 64 for name, digit in zip(ASSETS, "abcde")}


def fetch(path):
    """Answer every GitHub API request with release 99.98.97."""
    if "/commits/" in path:
        return {"sha": COMMIT}
    if "/releases/tags/" in path:
        return {"assets": [{"name": name.format(NEW), "digest": "sha256:" + ASSET_SHA[name]} for name in ASSETS]}
    if path.endswith("/latest"):
        tag = NEW if "kurtosis" in path else "v" + NEW
        return dict(tag_name=tag, draft=False, prerelease=False)
    prefixes = ["v"] if "loki" in path else ["signature-aggregator-v", "icm-relayer-v"]
    return [dict(tag_name=prefix + NEW, draft=False, prerelease=False) for prefix in prefixes]


class BumpTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        for name in FILES:
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / name, self.root / name)
        self.pins = bump.watch.pins(self.root)

    def bump(self, pins=None, image=lambda _: IMAGE_SHA, references=lambda *_: []):
        with patch.object(bump, "image_checksum", side_effect=image), \
             patch.object(bump, "regenerate_references", side_effect=references):
            return bump.bump_all(self.root, bump.outdated(pins or self.pins, fetch), fetch)

    def text(self):
        return {name: (self.root / name).read_text() for name in FILES}

    def test_every_watched_pin_has_a_bump(self):
        done, failed, problems = self.bump()
        self.assertEqual((failed, problems), (0, []))
        self.assertEqual([name for name, *_ in done], [pin[0] for pin in self.pins if pin[0] != "Subnet-EVM image"])
        for name, _, _, current in bump.watch.pins(self.root):
            with self.subTest(name=name):
                self.assertEqual(current.removeprefix("v"), NEW)

    def test_every_place_gets_the_new_version_and_its_own_checksum(self):
        self.bump()
        text = self.text()
        for argument, asset in (("FOUNDRY", "foundry_v{}"), ("PLATFORM_CLI", "platform-cli_{}")):
            for arch in ("amd64", "arm64"):
                self.assertIn("ARG {}_SHA256_{}={}\n".format(
                    argument, arch.upper(), ASSET_SHA["{}_linux_{}.tar.gz".format(asset, arch)]), text["tools/Dockerfile"])
        setup = text[".github/actions/setup-kurtosis/action.yml"]
        self.assertIn("KURTOSIS_SHA256: {}\n".format(ASSET_SHA["kurtosis-cli_{}_linux_amd64.deb"]), setup)
        self.assertIn("CI uses version {}.".format(NEW), text["README.md"])
        for row in ("AvalancheGo, for the Primary Network", "AvalancheGo with Subnet-EVM, for the L1 nodes",
                    "Signature aggregator", "ICM relayer", "Alloy", "Grafana", "Loki", "Prometheus"):
            self.assertIn("| {} | v{} |".format(row, NEW), text["README.md"])
        self.assertIn("compiler image. Foundry v{},".format(NEW), text["contracts/Dockerfile"])
        self.assertEqual(text["tools/Dockerfile"].count(IMAGE_SHA), 1)
        self.assertEqual(text["contracts/Dockerfile"].count(IMAGE_SHA), 1)
        self.assertEqual(text["src/config/constants.star"].count(IMAGE_SHA), len(bump.IMAGES))
        self.assertIn("v{}, commit `{}`".format(NEW, COMMIT), text["AGENTS.md"])
        self.assertIn("grafana/grafana:" + NEW, text["examples/pos.yml"])
        self.assertIn("grafana/alloy:v" + NEW, text["examples/pos.yml"])
        for file in bump.HAND_WRITTEN:
            self.assertIn("v{})".format(NEW), text["docs/config/" + file].splitlines()[0])

    def test_current_pins_change_nothing(self):
        before = self.text()
        for version in (NEW, "100.0.0"):
            pins = [(name, repo, prefix, "v" + version) for name, repo, prefix, _ in self.pins]
            self.assertEqual(self.bump(pins), ([], 0, []))
        self.assertEqual(self.text(), before)

    def test_a_text_that_occurs_more_or_less_than_once_stops_a_bump(self):
        readme = self.root / "README.md"
        original = readme.read_text()
        row = next(line for line in original.splitlines() if line.startswith("| Grafana |"))
        for text in (original.replace(row, ""), original + row):
            readme.write_text(text)
            with self.subTest(count=text.count(row)):
                _, failed, problems = self.bump([pin for pin in self.pins if pin[0] == "Grafana"])
                self.assertEqual(failed, 1)
                self.assertIn("README.md: expected 1 of", problems[0])

    def test_commits_name_each_bump_and_the_workflow_as_author(self):
        def git(*command):
            return subprocess.run(["git", "-C", str(self.root), *command], check=True, capture_output=True, text=True).stdout

        git("init", "--quiet")
        git("add", ".")
        bump.commit_all(self.root, "base", "body")
        pins = [pin for pin in self.pins if pin[0] in ("Grafana", "platform-cli")]
        with patch.object(bump, "image_checksum", return_value=IMAGE_SHA):
            bump.bump_all(self.root, bump.outdated(pins, fetch), fetch, commit=True)
        self.assertEqual(git("log", "--reverse", "--format=%ae %ce %s").splitlines()[1:], [
            "{0} {0} build(observability): bump Grafana to v{1}".format(bump.BOT_EMAIL, NEW),
            "{0} {0} build(tools): bump platform-cli to {1}".format(bump.BOT_EMAIL, NEW)])
        self.assertEqual(git("status", "--porcelain"), "")

    def test_a_dirty_working_tree_is_not_committed(self):
        with patch.object(bump, "run", return_value=" M README.md\n"), patch("sys.argv", ["bump-versions.py", "--commit"]), \
             self.assertRaisesRegex(SystemExit, "clean working tree"):
            bump.main()

    def test_an_unknown_latest_release_proposes_nothing(self):
        def broken(path):
            if "loki" in path:
                raise OSError("rate limited")
            return fetch(path)

        output = self.root / "out"
        with patch.object(bump, "ROOT", self.root), patch.object(bump.watch, "github_client", return_value=broken), \
             patch("sys.argv", ["bump-versions.py", "--output", str(output)]), \
             contextlib.redirect_stdout(io.StringIO()) as log:
            self.assertEqual(bump.main(), 1)
        self.assertIn("rate limited", log.getvalue())
        self.assertFalse(output.exists())

    def test_a_failed_bump_changes_no_file_and_stops_no_other(self):
        before = self.text()

        def image(reference):
            # The second image of the AvalancheGo bump is missing.
            if "subnet-evm" in reference:
                raise ValueError("not published")
            return IMAGE_SHA

        done, failed, problems = self.bump(image=image)
        self.assertNotIn("AvalancheGo", [name for name, *_ in done])
        self.assertIn("Grafana", [name for name, *_ in done])
        self.assertEqual((failed, problems), (1, ["AvalancheGo is not bumped to v{}: not published".format(NEW)]))
        self.assertEqual((self.root / "AGENTS.md").read_text(), before["AGENTS.md"])
        self.assertNotIn("AvalancheGo v" + NEW, (self.root / "src/config/constants.star").read_text())

    def test_a_failed_regeneration_keeps_the_bump_and_restores_the_files(self):
        reference = self.root / "docs/config/node.yml"
        before = reference.read_text()

        def run(*command):
            if command[-2:-1] == ("--avalanchego",):
                reference.write_text("half")
                raise ValueError("generator failed")
            return ""

        with patch.object(bump, "run", side_effect=run), self.assertRaisesRegex(ValueError, "generator failed"):
            bump.regenerate_references(self.root, COMMIT)
        self.assertEqual(reference.read_text(), before)

        def fail(*_):
            raise ValueError("generator failed")

        done, failed, problems = self.bump(references=fail)
        self.assertEqual(failed, 1)
        self.assertIn("AvalancheGo", [name for name, *_ in done])
        self.assertIn("generator failed", problems[0])

    def test_options_that_the_generator_drops_are_reported(self):
        reference = self.root / "docs/config/c-chain.yml"
        reference.write_text("    # Prose: text.\n    #kept: 1\n    #dropped-option: 2\n")

        def run(*command):
            if command[-2:-1] == ("--avalanchego",):
                reference.write_text("    #kept: 3\n    #added: 4\n")
            return ""

        with patch.object(bump, "run", side_effect=run):
            (line,) = bump.regenerate_references(self.root, COMMIT)
        self.assertIn("docs/config/c-chain.yml lost options: dropped-option. ", line)

    def test_only_complete_images_and_checksums_are_accepted(self):
        def index(*architectures, digest="sha256:" + IMAGE_SHA):
            return json.dumps({"digest": digest, "manifests": [{"platform": {"architecture": a}} for a in architectures]})

        with patch.object(bump, "run", return_value=index("amd64", "arm64", "unknown")):
            self.assertEqual(bump.image_checksum("example:v1"), IMAGE_SHA)
        for output in (index("amd64"), json.dumps({"digest": "sha256:" + IMAGE_SHA}), index("amd64", "arm64", digest="sha256:1")):
            with self.subTest(output=output), patch.object(bump, "run", return_value=output), self.assertRaises(ValueError):
                bump.image_checksum("example:v1")
        for assets in ([], [{"name": "a", "digest": None}]):
            with self.subTest(assets=assets), self.assertRaises(ValueError):
                bump.asset_checksum(lambda _: {"assets": assets}, "example/tool", "v1", "a")

    def test_pull_request_lists_bumps_and_problems(self):
        targets = [("Grafana", "v1.0.0", "v1.0.1", "", ""), ("Loki", "v1.0.0", "v1.0.2", "", "")]
        title, body = bump.pull_request(targets, [("Grafana", "v1.0.0", "v1.0.1", "https://example.com")], 1,
                                        ["Loki is not bumped: `x`\n<!-- y"])
        self.assertEqual(title, "build: bump Grafana to v1.0.1")
        self.assertIn("| Grafana | v1.0.0 | [v1.0.1](https://example.com) |", body)
        self.assertIn("- `Loki is not bumped: 'x' <!-- y`\n", body)
        self.assertTrue(body.endswith("\n<!-- version-watch: Grafana v1.0.1; Loki v1.0.2 -->\n<!-- failed-steps: 1 -->\n"))
        self.assertNotIn("upgrade.json", body)

    def test_exit_status_and_output(self):
        for done, problems, status in (([], [], 0), ([], ["a"], 1), ([("Grafana", "v1.0.0", "v1.0.1", "l")], ["a"], 0)):
            output = self.root / "out{}{}".format(len(done), len(problems))
            with self.subTest(done=done, problems=problems), patch.object(bump, "outdated", return_value=[]), \
                 patch.object(bump, "bump_all", return_value=(done, len(problems), problems)), \
                 patch("sys.argv", ["bump-versions.py", "--output", str(output)]), \
                 contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(bump.main(), status)
                self.assertEqual((output / "title.txt").exists(), bool(done))


GH = '''#!/usr/bin/env python3
import json, os, pathlib, sys
state = pathlib.Path(os.environ["GH_STATE"])
args = sys.argv[1:]
with open(state / "calls", "a") as calls:
    calls.write(" ".join(args) + "\\n")
if args[:2] == ["pr", "list"]:
    assert args[args.index("--head") + 1] == "version-watch/main" and args[args.index("--base") + 1] == "main"
    print((state / "prs.json").read_text())
'''


class PullRequestTest(unittest.TestCase):
    """helpers/open-bump-pr.sh, with a local remote and a fake gh."""

    BRANCH = "version-watch/main"

    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.work = Path(temporary.name)
        (self.work / "gh").write_text(GH)
        (self.work / "gh").chmod(0o755)
        self.env = dict(os.environ, PATH=str(self.work) + os.pathsep + os.environ["PATH"], GH_STATE=str(self.work),
                        BASE="main", GH_REPO="example/repo", GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull)
        self.git("init", "--quiet", "--bare", "origin", cwd=self.work)
        self.git("init", "--quiet", "checkout", cwd=self.work)
        self.git("checkout", "--quiet", "-b", "main")
        self.git("remote", "add", "origin", str(self.work / "origin"))
        self.commit("base", "someone@example.com")
        self.git("push", "--quiet", "origin", "main")
        self.commit("bump", bump.BOT_EMAIL)
        self.pull_requests()
        self.body = self.propose()

    def propose(self, failed=0):
        """Write the input of the script, and return the body."""
        targets = [("Grafana", "v1.0.0", "v1.0.1", "", "")]
        title, body = bump.pull_request(targets, [("Grafana", "v1.0.0", "v1.0.1", "link")], failed, [])
        (self.work / "title.txt").write_text(title)
        (self.work / "body.md").write_text(body)
        return body

    def git(self, *command, cwd=None):
        return subprocess.run(["git", *command], cwd=cwd or self.work / "checkout", env=self.env,
                              check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, name, email):
        (self.work / "checkout" / name).write_text(name)
        self.git("add", name)
        self.git("-c", "user.name=x", "-c", "user.email=" + email, "commit", "--quiet", "-m", name)

    def pull_requests(self, *items):
        defaults = dict(number=7, state="OPEN", body="", isCrossRepository=False)
        (self.work / "prs.json").write_text(json.dumps([dict(defaults, **item) for item in items]))

    def run_script(self):
        """Return the exit status, the gh calls after the list, and the pushed commit."""
        (self.work / "calls").write_text("")
        result = subprocess.run(["bash", str(ROOT / "helpers/open-bump-pr.sh"), str(self.work)],
                                cwd=self.work / "checkout", env=self.env, capture_output=True, text=True)
        calls = [line for line in (self.work / "calls").read_text().splitlines() if not line.startswith("pr list")]
        pushed = self.git("ls-remote", "origin", "refs/heads/" + self.BRANCH).split("\t")[0]
        return result.returncode, calls, pushed

    def content(self):
        return "--title build: bump Grafana to v1.0.1 --body-file {}/body.md".format(self.work)

    def create(self):
        return ["pr create --base main --head {} {}".format(self.BRANCH, self.content())]

    def push(self, name, email):
        """Leave a commit on the remote branch, and go back to the bump."""
        self.commit(name, email)
        self.git("push", "--quiet", "origin", "HEAD:refs/heads/" + self.BRANCH)
        pushed = self.git("rev-parse", "HEAD")
        self.git("reset", "--quiet", "--hard", "HEAD~1")
        return pushed

    def test_opens_a_pull_request(self):
        self.assertEqual(self.run_script(), (0, self.create(), self.git("rev-parse", "HEAD")))

    def test_the_same_bumps_are_not_proposed_twice(self):
        crlf = self.body.replace("\n", "\r\n")
        for state, body in (("OPEN", self.body), ("CLOSED", self.body), ("OPEN", crlf)):
            with self.subTest(state=state):
                self.pull_requests(dict(state=state, body=body))
                self.assertEqual(self.run_script(), (0, [], ""))

    def test_only_fewer_failed_steps_update_the_same_bumps(self):
        # (state, failed steps of the pull request, failed steps now, updated)
        for state, before, now, updated in (("OPEN", 0, 1, False), ("OPEN", 1, 1, False), ("OPEN", 2, 1, True),
                                            ("CLOSED", 2, 1, False)):
            with self.subTest(state=state, before=before, now=now):
                self.pull_requests(dict(state=state, body=self.propose(before)))
                self.propose(now)
                self.assertEqual(self.run_script()[:2], (0, ["pr edit 7 " + self.content()] if updated else []))

    def test_merged_and_fork_pull_requests_do_not_count(self):
        self.pull_requests(dict(state="MERGED", body=self.body), dict(body=self.body, isCrossRepository=True))
        self.assertEqual(self.run_script()[1], self.create())

    def test_new_bumps_replace_the_commits_of_the_workflow(self):
        self.push("old bump", bump.BOT_EMAIL)
        self.pull_requests(dict(body="<!-- version-watch: Grafana v1.0.0 -->\n<!-- failed-steps: 0 -->"))
        self.assertEqual(self.run_script(), (0, ["pr edit 7 " + self.content()], self.git("rev-parse", "HEAD")))

    def test_commits_of_someone_else_are_never_replaced(self):
        for author, committer in (("a@example.com", None), (bump.BOT_EMAIL, "a@example.com"), ("a@example.com", bump.BOT_EMAIL)):
            with self.subTest(author=author, committer=committer):
                self.env.update(GIT_COMMITTER_EMAIL=committer or author, GIT_COMMITTER_NAME="x",
                                GIT_AUTHOR_EMAIL=author, GIT_AUTHOR_NAME="x")
                self.git("push", "--quiet", "--force", "origin", "HEAD:refs/heads/" + self.BRANCH)
                theirs = self.push("fix by hand", author)
                self.assertEqual(self.run_script(), (1, [], theirs))

    def test_a_branch_that_moves_during_the_run_is_not_replaced(self):
        self.push("old bump", bump.BOT_EMAIL)
        theirs = self.git("rev-parse", "HEAD~1")
        # This git moves the branch after the check of the script, before its push.
        (self.work / "git").write_text(
            '#!/bin/sh\nif [ "$1" = push ]; then "{0}" --git-dir="{1}/origin" update-ref "refs/heads/{2}" {3}; fi\n'
            'exec "{0}" "$@"\n'.format(shutil.which("git"), self.work, self.BRANCH, theirs))
        (self.work / "git").chmod(0o755)
        status, calls, pushed = self.run_script()
        self.assertNotEqual(status, 0)
        self.assertEqual((calls, pushed), ([], theirs))


if __name__ == "__main__":
    unittest.main()
