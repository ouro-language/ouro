"""Offline tests for pull request compiler cache provenance and fallback."""
from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import Mock, patch
import zipfile

import ci_pr_compiler_cache as cache
from ci_pr_compiler_cache import _same_policy_tree


class PullRequestCompilerCacheTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.workspace = root / "checkout"
        repository = {"id": 101, "full_name": "owner/repo"}
        self.head, self.base, self.merge = ("a" * 40, "b" * 40, "c" * 40)
        self.tree, self.base_tree, self.common_tree = ("d" * 40, "e" * 40, "f" * 40)
        self.pull = {"number": 17, "head": {"repo": repository, "sha": self.head},
                     "base": {"repo": repository, "sha": self.base}}
        event = root / "event.json"
        event.write_text(json.dumps({"repository": repository, "number": 17, "pull_request": self.pull}))
        self.env = {"GITHUB_API_URL": "https://api.github.com", "GITHUB_EVENT_NAME": "pull_request",
                    "GITHUB_EVENT_PATH": str(event), "GITHUB_REF": "refs/pull/17/merge",
                    "GITHUB_REPOSITORY": "owner/repo", "GITHUB_REPOSITORY_ID": "101",
                    "GITHUB_WORKFLOW_REF": f"owner/repo/{cache.WORKFLOW}@refs/pull/17/merge",
                    "GITHUB_RUN_ID": "50", "GITHUB_RUN_ATTEMPT": "1", "GITHUB_SHA": self.merge,
                    "GITHUB_WORKSPACE": str(self.workspace), "RUNNER_TEMP": str(root / "runner"),
                    "RUNNER_OS": "Linux", "RUNNER_ARCH": "X64", "PR_COMPILER_KEY": "1" * 64,
                    "PR_HISTORICAL_KEY": "2" * 64}
        self.run = {"id": 40, "run_attempt": 1, "event": "pull_request", "status": "completed", "conclusion": "failure",
                    "path": cache.WORKFLOW, "repository": repository, "head_repository": repository,
                    "pull_requests": [self.pull], "head_sha": self.head}
        self.marker = "ouro-pr-compiler-v1-17-Linux-X64-" + "1" * 64 + "-" + "2" * 64
        self.archive = b"export from this compiler job"
        self.digest = hashlib.sha256(self.archive).hexdigest()
        self.prefix = "Seal PR compiler " + "1" * 64 + " " + "2" * 64 + " "
        self.stamp = {"name": self.prefix + self.digest, "status": "completed", "conclusion": "success"}
        self.job = {"name": "Host compiler", "run_id": 40, "run_attempt": 1, "status": "completed",
                    "conclusion": "success", "steps": [self.stamp]}
        self.artifact = {"id": 310, "name": self.marker, "expired": False, "workflow_run":
                         {"id": 40, "repository_id": 101, "head_repository_id": 101}}
        self.local = {".github": ("040000", "tree", "1" * 40), "scripts": ("040000", "tree", "2" * 40)}
        self.old = dict(self.local)
        self.tree_rows = {self.tree: self.old}
        self.base_commit = {"sha": self.base, "commit": {"tree": {"sha": self.base_tree}}}
        self.ancestor = self.base_commit
        self.parents = []
        self.merges = {}
        self.calls = []
        self.log = self.enterContext(contextlib.redirect_stderr(io.StringIO()))
        environment = patch.dict(os.environ, self.env)
        environment.start()
        self.addCleanup(environment.stop)

    def read(self, path):
        self.calls.append(path)
        if "/actions/artifacts?" in path:
            return {"artifacts": [self.artifact]}
        if "/jobs?" in path:
            return {"jobs": [self.job]}
        if "/actions/runs/" in path:
            return self.run
        if "/git/commits/" in path:
            sha = path.rsplit("/", 1)[-1]
            if sha in self.merges:
                return self.merges[sha]
            return {"sha": self.run["head_sha"], "tree": {"sha": self.tree}, "parents": self.parents}
        if "/compare/" in path:
            return {"base_commit": self.base_commit, "merge_base_commit": self.ancestor}
        tree_id = path.rsplit("/", 1)[-1]
        rows = [{"path": name, "mode": mode, "type": kind, "sha": sha}
                for name, (mode, kind, sha) in self.tree_rows[tree_id].items()]
        return {"sha": tree_id, "truncated": False, "tree": rows}

    def restore(self, job_name="Host compiler", prefix=None):
        target = cache.packet()
        with patch.object(cache, "download_member"):
            return cache.restore_packet(self.marker, job_name, self.prefix if prefix is None else prefix, target.name, target)

    def lookup(self):
        def filtered(ignored):
            return {name: row for name, row in self.local.items() if name not in ignored}
        with patch.object(cache, "_read", side_effect=self.read), patch.object(cache, "_local_tree", side_effect=filtered):
            return self.restore()

    def invoke(self, action):
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
            status = cache.main([action])
        return status, output.getvalue()

    def test_documentation_reuses_only_a_sealed_default_branch_push(self):
        self.run.update(event="push", conclusion="success", head_branch="main")
        self.stamp["name"] = self.stamp["name"].replace("Seal PR compiler", "Seal main compiler")
        self.artifact["name"] = "host-compiler-40-1"
        self.artifact["workflow_run"].update(head_sha=self.head, head_branch="main")
        workflow = {"type": "file", "sha": "e" * 40}
        repo = {"default_branch": "main"}

        def read(path):
            if path.endswith("/owner/repo"):
                return repo
            if "/contents/" in path:
                return workflow
            if "/actions/workflows/" in path:
                return {"workflow_runs": [self.run]}
            if "/actions/runs/40/artifacts?" in path:
                return {"artifacts": [self.artifact]}
            return self.read(path)

        with (patch.object(cache, "_read", side_effect=read),
              patch.object(cache.subprocess, "check_output", return_value=workflow["sha"] + "\n"),
              patch.object(cache, "download_member") as download,
              patch.object(cache, "import_packet") as install):
            self.assertEqual(self.invoke("restore-main"), (0, "verified=true\n"))
            download.assert_called_once_with("owner/repo", self.artifact, "host-compiler.tar.gz", cache.packet(), self.digest)
            install.assert_called_once_with(cache.packet(), self.digest)
            install.side_effect = ValueError("invalid bootstrap evidence")
            self.assertEqual(self.invoke("restore-main"), (0, ""))
            install.reset_mock()
            for target, field, bad in (
                (repo, "default_branch", "other"), (self.run, "event", "pull_request"),
                (self.run, "head_branch", "feature"), (self.run, "run_attempt", 2),
                (self.run, "conclusion", "failure"), (self.run, "head_repository", {"id": 3}),
                (workflow, "sha", "f" * 40), (self.stamp, "name", self.prefix + self.digest),
                (self.job, "conclusion", "failure"), (self.artifact, "expired", True),
                (self.artifact["workflow_run"], "head_sha", self.base),
            ):
                with self.subTest(field=field, bad=bad), patch.dict(target, {field: bad}):
                    self.assertEqual(self.invoke("restore-main"), (0, ""))
            install.assert_not_called()

    def test_exact_producer_can_survive_an_unrelated_job_failure_and_doc_edit(self):
        self.old["docs"] = ("040000", "tree", "7" * 40)
        self.assertEqual(self.lookup(), ("40-1", self.digest))
        self.assertEqual(len(self.calls), 6)
        self.assertIn("/repos/owner/repo/actions/runs/40/attempts/1/jobs?", self.calls[2])
        self.assertTrue(self.calls[0].endswith(f"name={self.marker}&per_page=4"))
        with patch.object(cache, "_read", return_value={"artifacts": []}) as read, patch.object(cache, "_local_tree") as tree:
            self.assertIsNone(self.restore())
            read.assert_called_once()
            tree.assert_not_called()
            self.assertIn("no retained artifact", self.log.getvalue())

    def previous_merge(self):
        # A later push changes pull_requests[].head.sha even on the previous run.
        self.pull["head"]["sha"] = "7" * 40
        self.artifact["workflow_run"]["head_sha"] = self.job["head_sha"] = self.head
        sha = "8" * 40
        self.merges[sha] = {"sha": sha, "tree": {"sha": self.tree},
                            "parents": [{"sha": self.base}, {"sha": self.head}]}
        return sha

    def historical_producer(self):
        merge = self.previous_merge()
        history = self.env["PR_HISTORICAL_KEY"]
        self.job.update(started_at="2026-12-05T07:26:43Z", completed_at="2026-12-05T08:01:18Z")
        self.stamp.update(name=f"Seal PR bootstrap {history} {self.digest} {merge}",
                          started_at="2026-12-05T08:01:11Z", completed_at="2026-12-05T08:01:14Z")
        self.artifact.update(name=f"ouro-pr-bootstrap-v1-17-Linux-X64-{history}", created_at="2026-12-05T08:01:12Z")
        self.enterContext(patch.object(cache, "_read", side_effect=self.read))
        self.enterContext(patch.object(cache, "_local_tree", return_value=self.local))
        return Path(self.env["RUNNER_TEMP"]) / "bootstrap-historical" / f"{history}.zip"

    def test_history_restore_binds_the_platform_and_history_across_compiler_keys(self):
        target = self.historical_producer()
        history = self.env["PR_HISTORICAL_KEY"]
        self.old["tools"] = ("040000", "tree", "4" * 40)
        with patch.object(cache, "download_member") as fetch, patch.object(cache, "import_packet") as install:
            for platform, arch, job in (("Linux", "X64", "Host compiler"), ("Windows", "X64", "Windows"),
                                        ("macOS", "ARM64", "Portable (macos-latest)")):
                marker = f"ouro-pr-bootstrap-v1-17-{platform}-{arch}-{history}"
                with (self.subTest(platform=platform), patch.dict(self.artifact, name=marker),
                      patch.dict(self.job, name=job),
                      patch.dict(os.environ, RUNNER_OS=platform, RUNNER_ARCH=arch, PR_COMPILER_KEY="9" * 64)):
                    self.calls.clear()
                    self.assertEqual(self.invoke("restore-history"), (0, f"sha256={self.digest}\n"))
                    self.assertIn(f"/actions/artifacts?name={marker}&", self.calls[0])
                    fetch.assert_called_once_with("owner/repo", self.artifact, target.name, target, self.digest)
                    fetch.reset_mock()
            install.assert_not_called()

    def test_history_publication_rechecks_the_revision_and_packet(self):
        target = self.historical_producer()
        target.parent.mkdir(parents=True)
        with (patch.dict(os.environ, HISTORICAL_KEY=target.stem, BUILT_HISTORICAL_SHA256=self.digest),
              patch.object(cache.subprocess, "check_output", return_value=self.merge) as revision):
            self.assertEqual(self.invoke("verify-history"), (1, ""))
            target.write_bytes(self.archive)
            self.assertEqual(self.invoke("verify-history"), (0, f"sha256={self.digest}\n"))
            with patch.object(cache, "MAX_HISTORY_BYTES", len(self.archive) - 1):
                self.assertEqual(self.invoke("verify-history"), (0, ""))
            revision.return_value = self.head
            self.assertEqual(self.invoke("verify-history"), (1, ""))
            revision.return_value = self.merge
            target.write_bytes(b"changed")
            self.assertEqual(self.invoke("verify-history"), (1, ""))

    def test_history_requires_the_same_pr_and_upload_during_the_successful_merge_seal(self):
        self.historical_producer()
        with patch.object(cache, "download_member") as fetch:
            for record, key, value in (
                    (self.artifact, "name", self.marker), (self.artifact, "expired", True),
                    (self.artifact, "created_at", "2026-12-05T08:01:10Z"),
                    (self.artifact, "created_at", "2026-12-05T08:01:15Z"),
                    (self.artifact["workflow_run"], "head_sha", self.base),
                    (self.job, "head_sha", self.base), (self.job, "run_attempt", 2),
                    (self.job, "conclusion", "failure"), (self.job, "steps", [self.stamp, self.stamp]),
                    (self.stamp, "conclusion", "skipped"), (self.stamp, "name", self.prefix + self.digest),
                    (self.stamp, "name", self.stamp["name"].replace(self.digest, self.digest[:-1])),
                    (self.run, "status", "in_progress"), (self.pull, "number", 19),
                    (os.environ, "PR_HISTORICAL_KEY", "3" * 64), (os.environ, "RUNNER_ARCH", "ARM64")):
                with self.subTest(field=key, value=value), patch.dict(record, {key: value}):
                    self.assertEqual(self.invoke("restore-history"), (0, ""))
            digest_only = self.stamp["name"].rsplit(" ", 1)[0]
            with patch.dict(self.pull["head"], sha=self.head), patch.dict(self.stamp, name=digest_only):
                self.assertEqual(self.invoke("restore-history"), (0, ""))
            fetch.assert_not_called()

    def test_history_rerun_requires_the_previous_attempt_and_its_tested_merge(self):
        self.historical_producer()
        merge = self.stamp["name"].rsplit(" ", 1)[1]
        self.artifact["workflow_run"]["id"] = self.run["id"] = self.job["run_id"] = 50
        commit = f"tree {self.tree}\nparent {self.base}\nparent {self.head}\n\nmerge\n".encode("ascii")
        with (patch.object(cache, "download_member") as fetch, patch.dict(os.environ, GITHUB_SHA=merge),
              patch.object(cache.subprocess, "check_output", side_effect=[merge, commit, merge])):
            self.assertEqual(self.invoke("restore-history"), (0, ""))
            with patch.dict(os.environ, GITHUB_RUN_ATTEMPT="2"):
                self.assertEqual(self.invoke("restore-history"), (0, f"sha256={self.digest}\n"))
                self.assertIn("/repos/owner/repo/actions/runs/50/attempts/1", self.calls)
                self.assertIn("/repos/owner/repo/actions/runs/50/attempts/1/jobs?per_page=12&page=1", self.calls)
                with patch.dict(self.stamp, name=self.stamp["name"].replace(merge, self.merge)):
                    self.assertEqual(self.invoke("restore-history"), (0, ""))
            fetch.assert_called_once()

    def test_history_only_stages_the_sealed_packet_from_a_verified_archive(self):
        target = self.historical_producer()
        for case, files in (
                ("member name", [("host-compiler.tar.gz", self.archive)]),
                ("extra member", [(target.name, self.archive), ("extra", b"x")]),
                ("payload digest", [(target.name, b"other")]),
                ("archive digest", [(target.name, self.archive)]),
                ("valid", [(target.name, self.archive)])):
            blob = self.zip_data(files)
            outer = hashlib.sha256(blob).hexdigest()
            digest = "0" * 64 if case == "archive digest" else outer
            self.artifact.update(size_in_bytes=len(blob), digest="sha256:" + digest)

            def download(_repo, _id, _size, dest, payload=blob, actual=outer):
                dest.write(payload)
                return actual

            with self.subTest(case=case), patch.object(cache, "_download", side_effect=download):
                if case == "valid":
                    self.assertEqual(self.invoke("restore-history"), (0, f"sha256={self.digest}\n"))
                    self.assertEqual(target.read_bytes(), self.archive)
                else:
                    self.assertEqual(self.invoke("restore-history"), (0, ""))
                    self.assertFalse(target.exists())

    def test_only_history_allows_regular_compiler_and_native_ouro_edits(self):
        self.historical_producer()
        self.old["compiler"] = ("040000", "tree", "3" * 40)
        self.local["compiler"] = ("040000", "tree", "4" * 40)
        before, after = ("100644", "blob", "5" * 40), ("100644", "blob", "6" * 40)
        old_compiler = {"driver.ouro": before, "native": ("040000", "tree", "7" * 40)}
        new_compiler = {"driver.ouro": after, "native": ("040000", "tree", "8" * 40)}
        old_native = {"x64.ouro": before, "removed.ouro": before}
        new_native = {"x64.ouro": after, "added.ouro": after}
        self.tree_rows.update({"3" * 40: old_compiler, "7" * 40: old_native})
        local_entries = {"4" * 40: new_compiler, "8" * 40: new_native}
        with (patch.object(cache, "_local_entries", side_effect=lambda tree, _ignored: local_entries[tree]),
              patch.object(cache, "download_member") as fetch):
            self.assertEqual(self.invoke("restore-history"), (0, f"sha256={self.digest}\n"))
            args = "/repos/owner/repo", self.tree, self.local
            self.assertFalse(_same_policy_tree(*args, cache.COMPILER_PASSIVE))
            self.assertFalse(_same_policy_tree(*args, cache.PASSIVE, historical=True))
            fetch.reset_mock()
            for rows, name, entry in (
                    (old_compiler, "driver.ouro", ("120000", "blob", before[2])),
                    (new_compiler, "driver.ouro", ("100755", "blob", after[2])),
                    (new_native, "x64.ouro", ("120000", "blob", after[2])),
                    (old_native, "x64.ouro", ("100755", "blob", before[2])),
                    (old_native, "removed.ouro", ("100644", "blob", "invalid")),
                    (new_native, "added.ouro", ("040000", "tree", after[2])),
                    (new_native, "native", ("040000", "tree", "9" * 40)),
                    (new_compiler, "native", ("120000", "blob", "8" * 40)),
                    (new_compiler, "bootstrap", ("040000", "tree", "9" * 40)),
                    (new_native, "helper.c", after), (self.old, ".github", ("040000", "tree", "9" * 40)),
                    (self.old, "scripts", ("040000", "tree", "9" * 40))):
                with self.subTest(name=name, entry=entry), patch.dict(rows, {name: entry}):
                    self.assertEqual(self.invoke("restore-history"), (0, ""))
            fetch.assert_not_called()

    def test_new_push_reuses_only_the_proved_merge_of_the_original_run(self):
        merge = self.previous_merge()
        self.assertIsNone(self.lookup(), "the live PR no longer identifies the tested merge")
        self.stamp["name"] += " " + merge
        for job in cache.JOBS.values():
            with self.subTest(job=job), patch.dict(self.job, name=job), \
                    patch.object(cache, "_read", side_effect=self.read), patch.object(cache, "_local_tree", return_value=self.local):
                self.assertEqual(self.restore(job), ("40-1", self.digest))
        self.assertIn(f"/repos/owner/repo/git/commits/{merge}", self.calls)
        self.assertIn(f"/repos/owner/repo/compare/{self.base}...{self.head}?per_page=1&page=2", self.calls)
        self.assertFalse(any(self.pull["head"]["sha"] in url for url in self.calls))
        self.job["name"] = "Prepare lint"
        self.stamp["name"] = "Prepared tool cache " + self.digest + " " + merge
        with patch.object(cache, "_read", side_effect=self.read), patch.object(cache, "_local_tree", return_value=self.local):
            self.assertEqual(self.restore("Prepare lint", "Prepared tool cache "), ("40-1", self.digest))
            self.old["tools"] = ("040000", "tree", "4" * 40)
            self.assertIsNone(self.restore("Prepare lint", "Prepared tool cache "))

    def test_merge_seal_cannot_replace_the_producer_or_its_policy(self):
        sha = self.previous_merge()
        merge = self.merges[sha]
        self.stamp["name"] += " " + sha
        self.assertIsNotNone(self.lookup())
        self.tree_rows[self.base_tree] = dict(self.local)
        for target, key, value in (
                (self.job, "head_sha", self.base), (self.artifact["workflow_run"], "head_sha", self.merge),
                (self.job, "run_attempt", None), (self.job, "steps", [self.stamp, self.stamp]),
                (self.run, "head_sha", self.pull["head"]["sha"]), (self.pull["base"], "sha", self.merge),
                (self.stamp, "name", self.stamp["name"][:-1]), (self.stamp, "name", self.stamp["name"] + " "),
                (self.stamp, "name", self.prefix + self.digest + " " + self.head),
                (merge, "sha", self.head), (merge, "parents", merge["parents"][::-1]),
                (merge, "parents", merge["parents"] + [{"sha": self.merge}]),
                (merge["tree"], "sha", self.base_tree), (self.merges, sha, {}),
                (self.old, ".github", ("040000", "tree", "1" * 39 + "2"))):
            with self.subTest(key=key, value=value), patch.dict(target, {key: value}):
                self.assertIsNone(self.lookup())
        self.ancestor = {"sha": "9" * 40}
        self.assertIsNone(self.lookup(), "a self-reported merge cannot prove a divergent tree")

    def test_false_seal_or_foreign_incomplete_producer_is_not_an_authority(self):
        for target, key, value in (
                (self.run, "event", "push"), (self.run, "path", ".github/workflows/other.yml"),
                (self.run, "status", "in_progress"), (self.run, "head_repository", {"id": 3, "full_name": "fork/repo"}),
                (self.run, "pull_requests", []), (self.pull, "number", 19),
                (self.artifact, "name", self.marker + "x"), (self.artifact, "expired", True),
                (self.job, "run_id", 51), (self.job, "run_attempt", 5), (self.job, "conclusion", "failure"),
                (self.job, "name", "Tests"), (self.job, "steps", [self.stamp, self.stamp]),
                (self.stamp, "name", self.prefix + self.digest[:-1]), (self.stamp, "name", "Seal elsewhere " + self.digest),
                (self.stamp, "conclusion", "skipped"), (self.old, ".github", ("040000", "tree", "wrong-policy"))):
            with self.subTest(key=key, value=value), patch.dict(target, {key: value}):
                self.assertIsNone(self.lookup())
        with patch.object(cache, "_read", return_value={}):
            self.assertIsNone(self.restore())

    def test_only_a_completed_earlier_attempt_can_supply_a_rerun(self):
        self.workspace.mkdir()
        git = ["git", "-C", str(self.workspace), "-c", "user.name=CI fixture", "-c", "user.email=ci@example.test",
               "-c", "commit.gpgSign=false"]

        def revision(*argv, data=None):
            return subprocess.check_output([*git, *argv], input=data, text=True, stderr=subprocess.PIPE).strip()

        def update(path, data):
            file = self.workspace / path
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(data, encoding="ascii")
            revision("add", "--", path)
            revision("commit", "-m", data)
            return revision("rev-parse", "HEAD")

        revision("init", "-q")
        target = update("scripts/ci_pr_resources.py", "budget v1")
        old_head = update("docs/ci.md", "prior documentation")
        old_tree = revision("rev-parse", "HEAD^{tree}")
        tested = revision("commit-tree", old_tree, "-p", target, "-p", old_head, data="original synthetic merge\n")
        self.pull["head"]["sha"] = update("docs/ci.md", "new documentation")
        self.pull["base"]["sha"] = target
        active = update("scripts/ci_pr_resources.py", "new budget")
        revision("checkout", "--detach", tested)
        (self.workspace / ".git/shallow").write_text(tested + "\n", encoding="ascii")

        origin = self.artifact["workflow_run"]
        origin.update(id=50, head_sha=old_head)
        self.run.update(id=50, head_sha=old_head)
        self.job.update(run_id=50, head_sha=old_head, started_at="2026-12-05T07:26:43Z", completed_at="2026-12-05T08:01:18Z")
        self.stamp.update(started_at="2026-12-05T08:01:11Z", completed_at="2026-12-05T08:01:14Z")
        self.artifact["created_at"] = "2026-12-05T08:01:14Z"

        run_git = subprocess.check_output
        with patch.dict(os.environ, {"GITHUB_SHA": tested}), patch.object(cache, "_read", side_effect=self.read), \
                patch.object(cache.subprocess, "check_output", side_effect=lambda argv, **kwargs:
                             run_git([argv[0], "-C", str(self.workspace), *argv[1:]], **kwargs)):
            self.assertIsNone(self.restore(), "the current first attempt cannot supply itself")
            with patch.dict(os.environ, {"GITHUB_RUN_ATTEMPT": "2"}):
                self.assertEqual(self.restore(), ("50-1", self.digest))
                with patch.dict(self.stamp, name=self.stamp["name"] + " " + tested):
                    self.assertEqual(self.restore(), ("50-1", self.digest))
                with patch.dict(self.stamp, name=self.stamp["name"] + " " + active):
                    self.assertIsNone(self.restore(), "a rerun must use its original test merge")
                self.assertIn("/repos/owner/repo/actions/runs/50/attempts/1", self.calls)
                self.assertFalse(any("/git/commits/" in path or "/compare/" in path for path in self.calls))
                for record, key, value in (
                        (self.run, "run_attempt", 2), (self.job, "run_attempt", 2), (self.job, "run_attempt", None),
                        (self.job, "head_sha", active), (origin, "head_sha", active),
                        (self.artifact, "created_at", "2026-12-05T08:00:00Z"),
                        (self.artifact, "created_at", "2026-12-05T08:01:15Z"), (self.stamp, "conclusion", "failure"),
                        (self.stamp, "name", self.prefix + self.digest[:-1]), (self.pull, "number", 18),
                        (os.environ, "GITHUB_SHA", active), (os.environ, "GITHUB_RUN_ATTEMPT", "3")):
                    with self.subTest(field=key, value=value), patch.dict(record, {key: value}):
                        self.assertIsNone(self.restore())
                with patch.dict(self.run, {"head_sha": active}), patch.dict(self.job, {"head_sha": active}), \
                        patch.dict(origin, {"head_sha": active}):
                    self.assertIsNone(self.restore(), "an agreeing producer SHA must still identify the checked merge")
                with patch.dict(self.run, {"head_sha": tested}), patch.dict(self.job, {"head_sha": tested}), \
                        patch.dict(origin, {"head_sha": tested}):
                    self.assertEqual(self.restore(), ("50-1", self.digest))
            with patch.dict(os.environ, {"GITHUB_RUN_ID": "51"}):
                self.assertIsNone(self.restore(), "a different run lacks the previous attempt's tested SHA")

    def test_native_tool_rerun_still_compares_the_prior_policy_tree(self):
        self.artifact["workflow_run"]["id"] = self.run["id"] = self.job["run_id"] = 50
        self.job["name"] = "Prepare lint"
        self.stamp["name"] = "Prepared tool cache " + self.digest
        with patch.dict(os.environ, {"GITHUB_RUN_ATTEMPT": "2"}), patch.object(cache, "_read", side_effect=self.read), \
                patch.object(cache, "_local_tree", return_value=self.local):
            self.assertEqual(self.restore("Prepare lint", "Prepared tool cache "), ("50-1", self.digest))
            self.old["scripts"] = ("040000", "tree", "9" * 40)
            self.assertIsNone(self.restore("Prepare lint", "Prepared tool cache "))

    def test_authentic_merge_parents_and_divergent_source_without_a_test_merge(self):
        self.run["head_sha"] = self.merge
        self.parents = [{"sha": self.base}, {"sha": self.head}]
        self.assertIsNotNone(self.lookup())
        self.parents.reverse()
        self.assertIsNone(self.lookup())
        self.run["head_sha"] = self.head
        self.ancestor = {"sha": self.head}
        self.tree_rows[self.base_tree] = dict(self.local)
        self.assertIsNotNone(self.lookup())
        self.ancestor = {"sha": "9" * 40, "commit": {"tree": {"sha": self.common_tree}}}
        self.assertIsNone(self.lookup())

    def test_only_the_compiler_seal_binds_bootstrap_tool_sources_before_acceptance(self):
        self.old["tools"] = ("040000", "tree", "4" * 40)
        self.local["tools"] = ("040000", "tree", "5" * 40)
        self.assertEqual(self.lookup(), ("40-1", self.digest))
        original = self.stamp["name"]
        with patch.dict(self.stamp, {"name": original.replace("1" * 64, "9" * 64)}):
            self.assertIsNone(self.lookup())
        self.job["name"] = "Prepare lint"
        self.stamp["name"] = "Prepared tool cache " + self.digest
        with patch.object(cache, "_read", side_effect=self.read), patch.object(cache, "_local_tree", return_value=self.local):
            self.assertIsNone(self.restore("Prepare lint", "Prepared tool cache "))

    def test_only_regular_reporting_commands_can_change_mode(self):
        old_tree = "6" * 40
        self.old["scripts"] = ("040000", "tree", old_tree)
        regular = ("100644", "blob", "7" * 40)
        executable = ("100755", *regular[1:])
        before = dict.fromkeys((*cache.REPORT_COMMANDS, "bootstrap_compiler.py"), regular)
        self.tree_rows[old_tree] = before
        after = {**before, **dict.fromkeys(cache.REPORT_COMMANDS, executable)}
        with patch.object(cache, "_local_entries", return_value=after) as entries:
            self.assertEqual(self.lookup(), ("40-1", self.digest))
            entries.assert_called_once_with(self.local["scripts"][2], ())
            for name, change in (("bootstrap_compiler.py", executable),
                                 ("ci_timing_report.py", ("100755", "blob", "8" * 40)),
                                 ("lint_shard_timing.py", ("120000", "blob", regular[2])),
                                 ("new.py", regular)):
                with self.subTest(name=name), patch.dict(after, {name: change}):
                    self.assertIsNone(self.lookup())
            for name in ("runtime", "compiler", ".github"):
                with self.subTest(root=name), patch.dict(self.old, {name: ("040000", "tree", old_tree)}):
                    self.assertIsNone(self.lookup())
            del after["ci_timing_report.py"]
            self.assertIsNone(self.lookup())

    def test_unrelated_event_ref_workflow_or_fork_cannot_publish(self):
        for key, value in (("GITHUB_EVENT_NAME", "pull_request_target"), ("GITHUB_REF", "refs/heads/main"),
                           ("GITHUB_WORKFLOW_REF", "owner/repo/other@refs/pull/17/merge"),
                           ("GITHUB_API_URL", "https://example.com"), ("GITHUB_REPOSITORY_ID", "102")):
            with self.subTest(key=key), patch.dict(os.environ, {key: value}):
                with self.assertRaises(ValueError):
                    cache.context()
        path = Path(self.env["GITHUB_EVENT_PATH"])
        event = json.loads(path.read_bytes())
        event["pull_request"]["head"]["repo"] = {"id": 2, "full_name": "fork/repo"}
        path.write_text(json.dumps(event))
        with self.assertRaises(ValueError):
            cache.context()

    def test_identical_export_is_staged_and_rejected_import_invalidates_receipt(self):
        source = self.workspace / "_build/ci/host-compiler.tar.gz"
        source.parent.mkdir(parents=True)
        source.write_bytes(self.archive)
        checkout = self.enterContext(patch.object(subprocess, "check_output", return_value=self.merge + "\n"))
        with patch.dict(os.environ, {"PR_COMPILER_SHA256": self.digest, "GITHUB_ENV": "should-not-propagate"}):
            marker_file = cache.packet().with_name("producer.txt")
            with patch.dict(os.environ, {"GITHUB_SHA": self.head}):
                self.assertEqual(self.invoke("stage"), (1, ""))
                self.assertFalse(marker_file.exists())
            checkout.assert_called_once_with(["git", "rev-parse", "HEAD"], text=True)
            self.assertEqual(self.invoke("stage"), (0, f"marker={self.marker}\npayload={marker_file}\n"))
            self.assertEqual(marker_file.read_text(), self.marker + "\n")
            self.assertFalse(cache.packet().exists())
            with patch.dict(os.environ, {"RUNNER_OS": "macOS"}):
                self.assertEqual(self.invoke("stage"), (0, f"marker={self.marker.replace('Linux', 'macOS')}\npayload={source}\n"))
            cache.packet().write_bytes(self.archive)
            checked = subprocess.CompletedProcess([], 0)
            with patch.object(subprocess, "run", return_value=checked) as runner:
                self.assertEqual(self.invoke("import"), (0, "verified=true\n"))
                self.assertEqual(runner.call_args.args[0][-2:], ["--compiler-sha256", self.digest])
                self.assertNotIn("GITHUB_ENV", runner.call_args.kwargs["env"])
            receipt = self.workspace / "_build/c/ouro1.bootstrap.json"
            receipt.parent.mkdir(parents=True)
            receipt.write_text("partial")
            with patch.object(subprocess, "run", return_value=subprocess.CompletedProcess([], 1)):
                self.assertEqual(self.invoke("import"), (0, ""))
                self.assertFalse(receipt.exists())
            source.write_bytes(b"replaced after export")
            self.assertEqual(self.invoke("stage"), (1, ""))
            with patch.dict(os.environ, {"RUNNER_TEMP": str(self.workspace / "fake-cache")}):
                self.assertEqual(self.invoke("stage"), (1, ""))

    @staticmethod
    def zip_data(files):
        blob = io.BytesIO()
        with zipfile.ZipFile(blob, "w") as archive:
            for name, payload in files:
                archive.writestr(name, payload)
        return blob.getvalue()

    def test_only_one_service_sealed_regular_member_can_leave_staging(self):
        target = cache.packet()
        member = target.name
        target.parent.mkdir(parents=True)
        target.write_bytes(b"prior destination")
        for label, files, digest, valid in (
                ("member", [(member, self.archive)], self.digest, True),
                ("changed acceptance fixture cannot substitute bytes", [(member, b"tampered by a test step")], self.digest, False),
                ("wrong archive", [(member, self.archive)], "9" * 64, False),
                ("parent", [("../" + member, self.archive)], self.digest, False),
                ("extra", [(member, self.archive), ("elsewhere", self.archive)], self.digest, False)):
            with self.subTest(case=label):
                target.write_bytes(b"prior destination")
                blob = self.zip_data(files)
                outer = hashlib.sha256(blob).hexdigest()
                artifact = {**self.artifact, "size_in_bytes": len(blob), "digest": "sha256:" + outer}
                def download(_repo, _id, _size, dest, payload=blob, digest=outer):
                    dest.write(payload)
                    return digest
                with patch.object(cache, "_download", side_effect=download):
                    if valid:
                        cache.download_member("owner/repo", artifact, member, target, digest)
                        self.assertEqual(target.read_bytes(), self.archive)
                    else:
                        with self.assertRaises(ValueError):
                            cache.download_member("owner/repo", artifact, member, target, digest)
                        self.assertEqual(target.read_bytes(), b"prior destination")
                    with self.assertRaisesRegex(ValueError, "GitHub artifact digest mismatch"):
                        cache.download_member("owner/repo", {**artifact, "digest": "sha256:" + "a" * 64}, member, target, digest)
                    with self.assertRaisesRegex(ValueError, "outside the checkout"):
                        cache.download_member("owner/repo", artifact, member, self.workspace / member, digest)

    def test_linux_uses_only_the_current_run_named_archive_and_the_prior_job_digest(self):
        target = cache.packet()
        info = cache.context(), 40, 2, self.digest, self.artifact
        artifact = {**self.artifact, "id": 777, "name": "host-compiler-40-2"}
        with patch.object(cache, "_find_producer", return_value=info), patch.object(cache, "_read", return_value={"artifacts": [artifact]}) as read, \
                patch.object(cache, "download_member") as fetch:
            result = cache.restore_packet(self.marker, "Host compiler", self.prefix, target.name, target,
                                          artifact_name="host-compiler-{run_id}-{attempt}")
            self.assertEqual(result, ("40-2", self.digest))
            self.assertIn("/actions/runs/40/artifacts?name=host-compiler-40-2", read.call_args.args[0])
            fetch.assert_called_once_with("owner/repo", artifact, target.name, target, self.digest)
            fetch.reset_mock()
            with patch.dict(artifact["workflow_run"], {"id": 999}), contextlib.redirect_stderr(io.StringIO()):
                self.assertIsNone(cache.restore_packet(self.marker, "Host compiler", self.prefix, target.name, target,
                                                       artifact_name="host-compiler-{run_id}-{attempt}"))
            fetch.assert_not_called()
        with patch.object(cache, "_find_producer", return_value=info), patch.object(cache, "_read") as read, \
                patch.object(cache, "download_member") as fetch:
            self.assertEqual(cache.restore_packet(self.marker, ("Windows", "Portable (macos-latest)"), self.prefix,
                                                  target.name, target), ("40-2", self.digest))
            read.assert_not_called()
            fetch.assert_called_once_with("owner/repo", self.artifact, target.name, target, self.digest)

    def test_only_api_receives_token_and_blob_bytes_are_bounded(self):
        location = "https://objects.example.net/file.zip?signature=temporary"
        target = cache.packet()
        blob = self.zip_data([(target.name, self.archive)])
        artifact = {**self.artifact, "size_in_bytes": len(blob), "digest": "sha256:" + hashlib.sha256(blob).hexdigest()}
        api, storage = Mock(), Mock()
        api.getresponse.return_value.status = 302
        api.getresponse.return_value.getheader.return_value = location
        response = storage.getresponse.return_value
        response.status = 200
        with patch.dict(os.environ, {"OURO_CACHE_READ_TOKEN": "fixture"}), \
                patch.object(cache.http.client, "HTTPSConnection", side_effect=[api, storage, api, storage]) as connect:
            response.read.side_effect = [blob, b""]
            cache.download_member("owner/repo", artifact, target.name, target, self.digest)
            self.assertEqual(target.read_bytes(), self.archive)
            self.assertEqual([call.args[0] for call in connect.call_args_list], ["api.github.com", "objects.example.net"])
            self.assertEqual(api.request.call_args.kwargs["headers"]["Authorization"], "Bearer fixture")
            storage.request.assert_called_once_with("GET", "/file.zip?signature=temporary")
            response.read.side_effect = [blob, b"x"]
            with self.assertRaisesRegex(ValueError, "size or time"):
                cache.download_member("owner/repo", artifact, target.name, target, self.digest)
            self.assertEqual(target.read_bytes(), self.archive)


if __name__ == "__main__":
    unittest.main()
