#!/usr/bin/env python3
"""launcher.py 的行为测试。不写仓库里的配置，不启动局域网端口。"""
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import launcher  # noqa: E402

REAL_ROOT = HERE.parents[1]
SECRET = "super-secret-value-should-not-leak"


def make_root(tmp: Path, *, config=None, config_text=None, db=False, folders=False) -> Path:
    root = Path(tmp)
    root.mkdir(parents=True, exist_ok=True)
    (root / "AGENTS.md").write_text("测试\n", encoding="utf-8")
    server = root / "3-工具" / "工作台"
    server.mkdir(parents=True)
    (server / "server.py").write_text("# 占位\n", encoding="utf-8")
    (root / "配置模板.json").write_text(
        json.dumps({"工作台端口": 8765, "数据库位置": "data/sop.db"}, ensure_ascii=False),
        encoding="utf-8",
    )
    (root / "启动问卷.md").write_text("问卷\n", encoding="utf-8")
    if config_text is not None:
        (root / "配置.json").write_text(config_text, encoding="utf-8")
    elif config is not None:
        (root / "配置.json").write_text(json.dumps(config, ensure_ascii=False), encoding="utf-8")
    if folders:
        for name in ("待加工", "成片", "工作区", "参考", "学习"):
            (root / name).mkdir()
        (root / "参考" / "封面").mkdir()
        (root / "参考" / "视频风格").mkdir()
    if db:
        data = root / "data"
        data.mkdir(parents=True, exist_ok=True)
        (data / "sop.db").write_bytes(b"")
    return root


def free_port() -> int:
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    return port


class LauncherTests(unittest.TestCase):
    def test_find_root_walks_up_and_rejects_empty(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(Path(tmp) / "proj")
            nested = root / "成片" / "一条"
            nested.mkdir(parents=True)
            self.assertEqual(launcher.find_root([nested / "x.txt"]), root.resolve())
            self.assertIsNone(launcher.find_root([Path(tmp)]))
            self.assertFalse(launcher.is_project_root(Path(tmp)))

    def test_missing_config_does_not_invent_one(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(Path(tmp) / "proj", folders=True, db=True)
            before = sorted(p.name for p in root.iterdir())
            report = launcher.assess(root)
            after = sorted(p.name for p in root.iterdir())
            self.assertEqual(before, after)
            self.assertFalse((root / "配置.json").exists())
            self.assertTrue(report["needs_setup"])
            self.assertTrue(report["can_launch"])
            self.assertIn("启动问卷.md", report["message"])
            self.assertIn("check_env.py", report["message"])
            self.assertNotIn(SECRET, json.dumps(report, ensure_ascii=False))

    def test_missing_database_blocks_launch(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(Path(tmp) / "proj", folders=True, config={"工作台端口": 8765})
            report = launcher.assess(root)
            self.assertFalse(report["can_launch"])
            self.assertTrue(report["needs_setup"])
            self.assertIn("check_env.py", report["message"])
            self.assertIn("db.py init", report["message"])

    def test_broken_config_is_not_rewritten(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(Path(tmp) / "proj", folders=True, db=True, config_text="{")
            report = launcher.assess(root)
            self.assertEqual((root / "配置.json").read_text(encoding="utf-8"), "{")
            self.assertFalse(report["can_launch"])
            self.assertIn("配置.json", report["message"])

    def test_lan_flag_still_binds_loopback_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(
                Path(tmp) / "proj",
                folders=True,
                db=True,
                config={
                    "工作台端口": 9123,
                    "工作台局域网": True,
                    "数据库位置": "data/sop.db",
                    "密钥": SECRET,
                },
            )
            report = launcher.assess(root)
            cmd = report["command"]
            self.assertTrue(report["can_launch"])
            self.assertFalse(report["needs_setup"])
            self.assertEqual(cmd[cmd.index("--bind") + 1], "127.0.0.1")
            self.assertEqual(cmd[cmd.index("--port") + 1], "9123")
            self.assertIn("--no-open", cmd)
            self.assertNotIn("0.0.0.0", cmd)
            self.assertNotIn("::", cmd)
            blob = json.dumps(report, ensure_ascii=False)
            self.assertNotIn(SECRET, blob)
            self.assertEqual(report["url"], "http://127.0.0.1:9123/")

    def test_bad_port_falls_back(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(
                Path(tmp) / "proj",
                folders=True,
                db=True,
                config={"工作台端口": 0, "数据库位置": "data/sop.db"},
            )
            report = launcher.assess(root)
            self.assertEqual(report["port"], 8765)
            self.assertIn("8765", report["command"])

    def test_missing_python_is_a_blocker(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(Path(tmp) / "proj", folders=True, db=True, config={"数据库位置": "data/sop.db"})
            report = launcher.assess(root, python="")
            self.assertFalse(report["can_launch"])
            self.assertEqual(report["command"], [])
            self.assertIn("python3", report["message"])
            self.assertIn("xcode-select --install", report["message"])

    def test_check_cli_json(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(Path(tmp) / "proj")
            proc = subprocess.run(
                [sys.executable, str(HERE / "launcher.py"), "check", "--root", str(root), "--json"],
                capture_output=True, text=True, timeout=30,
            )
            self.assertEqual(proc.returncode, 2, proc.stderr)
            report = json.loads(proc.stdout)
            self.assertFalse(report["can_launch"])
            self.assertIn("127.0.0.1", report["message"])
            self.assertFalse((root / "配置.json").exists())

    def test_serve_refuses_without_starting(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = make_root(Path(tmp) / "proj")
            proc = subprocess.run(
                [sys.executable, str(HERE / "launcher.py"), "serve", "--root", str(root)],
                capture_output=True, text=True, timeout=30,
            )
            self.assertEqual(proc.returncode, 2)
            self.assertIn("127.0.0.1", proc.stderr)
            self.assertFalse((Path(tmp) / "proj" / "配置.json").exists())

    def test_closed_port_is_not_busy(self):
        port = free_port()
        info = launcher.describe_port(port)
        self.assertFalse(info["busy"])
        self.assertEqual(info["listeners"], [])

    def test_real_server_listens_on_loopback_only(self):
        port = free_port()
        db_dir = tempfile.TemporaryDirectory()
        self.addCleanup(db_dir.cleanup)
        db_path = Path(db_dir.name) / "sop.db"
        env = os.environ.copy()
        env["SOP_DB"] = str(db_path)
        env["PYTHONUNBUFFERED"] = "1"
        init = subprocess.run(
            [sys.executable, str(REAL_ROOT / "3-工具" / "db.py"), "init"],
            cwd=REAL_ROOT, env=env, capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(init.returncode, 0, init.stdout + init.stderr)
        self.assertTrue(db_path.exists())
        real_db = REAL_ROOT / "data" / "sop.db"
        real_existed = real_db.exists()

        cmd = launcher.server_command(REAL_ROOT, port=port)
        self.assertEqual(cmd[cmd.index("--bind") + 1], "127.0.0.1")
        self.assertNotIn("0.0.0.0", cmd)
        proc = subprocess.Popen(
            cmd, cwd=REAL_ROOT, env=env,
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        )
        self.addCleanup(self._stop, proc)
        body = ""
        output = ""
        deadline = time.time() + 8
        while time.time() < deadline:
            if proc.poll() is not None:
                output = proc.stdout.read() if proc.stdout else ""
                self.fail(f"服务提前退出 {proc.returncode}: {output}")
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=0.4) as resp:
                    body = resp.read().decode("utf-8", "replace")
                if "视频剪辑 SOP" in body:
                    break
            except Exception:
                time.sleep(0.1)
        else:
            self.fail("工作台没有在 127.0.0.1 上起来")

        info = launcher.describe_port(port)
        self.assertTrue(info["busy"], info)
        self.assertTrue(info["localhost_only"], info)
        addrs = {row["addr"] for row in info["listeners"]}
        self.assertIn("127.0.0.1", addrs)
        self.assertNotIn("0.0.0.0", addrs)
        self.assertTrue(any(row["workbench"] and row["pid"] == proc.pid for row in info["listeners"]), info)
        self.assertTrue(launcher.owns_server(proc.pid, port))
        self.assertFalse(launcher.owns_server(os.getpid(), port))
        self.assertIn("视频剪辑 SOP", body)
        self.assertEqual(real_db.exists(), real_existed)

    def _stop(self, proc: subprocess.Popen):
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
        if proc.stdout:
            proc.stdout.close()


if __name__ == "__main__":
    unittest.main()
