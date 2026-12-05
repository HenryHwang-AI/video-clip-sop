#!/usr/bin/env python3
"""给 macOS 应用准备「检查」和「启动命令」。

应用只是现有工作台的入口：不生成 配置.json、不写密钥、不改数据库、不代做人工关卡。
这里拼出的启动命令一律带 `--bind 127.0.0.1 --no-open`，忽略「工作台局域网」。
命令行直接运行 `python3 3-工具/工作台/server.py` 的行为不变。

用法（在项目根目录）:
  python3 3-工具/mac应用/launcher.py check
  python3 3-工具/mac应用/launcher.py check --json
  python3 3-工具/mac应用/launcher.py serve
  python3 3-工具/mac应用/launcher.py listen --port 8765 --json
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

BIND = "127.0.0.1"
MARK_AGENTS = "AGENTS.md"
MARK_SERVER = Path("3-工具") / "工作台" / "server.py"
FOLDER_KEYS = (
    ("待加工目录", "待加工"),
    ("成片目录", "成片"),
    ("工作区目录", "工作区"),
    ("参考目录", "参考"),
    ("学习目录", "学习"),
)
REF_SUBS = ("封面", "视频风格")
LOCAL_ADDRS = {"127.0.0.1", "::1"}


def is_project_root(path) -> bool:
    root = Path(path)
    return (root / MARK_AGENTS).is_file() and (root / MARK_SERVER).is_file()


def find_root(starts) -> Path | None:
    """从若干起点向上找仓库根。找不到返回 None，不创建任何文件。"""
    for start in starts:
        if not start:
            continue
        cur = Path(start).expanduser()
        try:
            cur = cur.resolve()
        except OSError:
            continue
        if cur.is_file():
            cur = cur.parent
        for _ in range(12):
            if is_project_root(cur):
                return cur
            parent = cur.parent
            if parent == cur:
                break
            cur = parent
    return None


def default_root() -> Path | None:
    env = (os.environ.get("VIDEO_CLIP_SOP_ROOT") or "").strip()
    starts = []
    if env:
        starts.append(Path(env))
    starts.append(Path(__file__).resolve())
    starts.append(Path.cwd())
    return find_root(starts)


def _read_json(path: Path):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return None


def load_user_config(root: Path):
    """只读用户的 配置.json。没有或坏了都不回落到模板、也不改文件。"""
    path = root / "配置.json"
    if not path.exists():
        return "missing", {}
    if not path.is_file():
        return "broken", {}
    data = _read_json(path)
    if not isinstance(data, dict):
        return "broken", {}
    return "ok", data


def template_config(root: Path) -> dict:
    data = _read_json(root / "配置模板.json")
    return data if isinstance(data, dict) else {}


def port_of(cfg: dict) -> int:
    try:
        port = int(cfg.get("工作台端口") or 8765)
    except (TypeError, ValueError):
        return 8765
    if 1 <= port <= 65535:
        return port
    return 8765


def database_path(root: Path, cfg: dict) -> Path:
    raw = str(cfg.get("数据库位置") or "data/sop.db")
    path = Path(os.path.expanduser(raw))
    return path if path.is_absolute() else root / path


def folder_path(root: Path, cfg: dict, key: str, default: str) -> Path:
    raw = cfg.get(key, default) if cfg else default
    path = Path(os.path.expanduser(str(raw)))
    return path if path.is_absolute() else root / path


def _python_ok(path: Path) -> bool:
    if not path.is_file() or not os.access(path, os.X_OK):
        return False
    try:
        proc = subprocess.run(
            [str(path), "-c", "import sys; raise SystemExit(0 if sys.version_info >= (3, 9) else 1)"],
            capture_output=True, timeout=15,
        )
    except (OSError, subprocess.TimeoutExpired):
        return False
    return proc.returncode == 0


def find_python() -> str | None:
    """Finder 启动的应用 PATH 很短，所以按 Apple 芯片 Mac 上常见位置找 Python 3.9+。"""
    home = Path.home()
    ordered = [
        Path("/opt/homebrew/bin/python3"),
        Path("/usr/local/bin/python3"),
        home / ".local/bin/python3",
    ]
    path_env = os.environ.get("PATH", "")
    for piece in path_env.split(os.pathsep):
        if piece:
            ordered.append(Path(piece) / "python3")
    ordered.append(Path("/usr/bin/python3"))
    seen = set()
    for cand in ordered:
        key = str(cand)
        if key in seen:
            continue
        seen.add(key)
        if _python_ok(cand):
            return key
    found = shutil.which("python3")
    if found and _python_ok(Path(found)):
        return found
    return None


def server_command(root: Path, *, python: str | None = None, port: int | None = None) -> list[str]:
    """工作台进程参数。绑定地址写死为本机，调用方不能改成 0.0.0.0。"""
    status, cfg = load_user_config(root)
    use_cfg = cfg if status == "ok" else {}
    use_port = port if port is not None else port_of(use_cfg)
    if not (1 <= int(use_port) <= 65535):
        use_port = 8765
    py = python if python else (find_python() or "python3")
    return [
        py,
        str(root / MARK_SERVER),
        "--port", str(int(use_port)),
        "--bind", BIND,
        "--no-open",
    ]


def shell_hint(root: Path) -> str:
    quoted = "'" + str(root).replace("'", "'\\''") + "'"
    return f"cd {quoted}\npython3 3-工具/check_env.py --fix"


def _display_path(root: Path, path: Path) -> str:
    try:
        return str(path.resolve().relative_to(root.resolve()))
    except (OSError, ValueError):
        return str(path)


def assess(root: Path, *, python: str | None = None) -> dict:
    """检查能不能打开工作台。只读，不创建配置、文件夹或数据库。"""
    root = Path(root)
    status, cfg = load_user_config(root)
    use_cfg = cfg if status == "ok" else template_config(root)
    port = port_of(use_cfg if status != "ok" else cfg)
    db = database_path(root, use_cfg if status != "broken" else template_config(root))
    if status == "ok":
        db = database_path(root, cfg)
        port = port_of(cfg)

    py = find_python() if python is None else (python or None)
    blockers = []
    guides = []

    if not is_project_root(root):
        blockers.append("这不是视频剪辑 SOP 的项目文件夹（缺少 AGENTS.md 或 3-工具/工作台/server.py）。请重新选择克隆下来的那一层。")
    if not py:
        blockers.append("找不到可用的 python3（需要 3.9 或更高）。请先在终端运行 xcode-select --install，装好苹果命令行工具后再打开本应用。")
    if status == "missing":
        guides.append("还没有 配置.json。请按项目里的「启动问卷.md」生成：让 AI 按问卷问你，或自己把「配置模板.json」复制为「配置.json」再改。不要写入密钥、Cookie 或账号。本应用不会替你生成配置。")
    elif status == "broken":
        blockers.append("配置.json 读不了。请按「启动问卷.md」重新生成。不要把密钥写进这个文件，本应用也不会尝试修好它。")
    if status != "broken":
        missing = []
        for key, default in FOLDER_KEYS:
            path = folder_path(root, use_cfg if status != "ok" else cfg, key, default)
            if not (path.is_dir() and os.access(path, os.W_OK)):
                missing.append(_display_path(root, path))
        ref_base = folder_path(root, use_cfg if status != "ok" else cfg, "参考目录", "参考")
        for sub in REF_SUBS:
            path = ref_base / sub
            if not path.is_dir():
                missing.append(_display_path(root, path))
        if missing:
            guides.append("这些文件夹还没准备好：" + "、".join(missing) + "。请在项目根目录运行 python3 3-工具/check_env.py --fix（只建文件夹和空数据库，不写配置、不写密钥）。")
        if not db.exists():
            blockers.append("还没有数据库（" + _display_path(root, db) + "）。工作台启动前需要它。请在项目根目录运行 python3 3-工具/check_env.py --fix，或只运行 python3 3-工具/db.py init。")

    command = server_command(root, python=py, port=port) if py and is_project_root(root) else []
    if command and (BIND not in command or "0.0.0.0" in command or "::" in command):
        blockers.append("内部错误：启动命令不是只绑定 127.0.0.1。已拒绝启动。")
        command = []

    can_launch = not blockers and bool(py) and is_project_root(root) and bool(command)
    needs_setup = bool(blockers or guides)
    if blockers:
        title = "还不能打开工作台"
    elif guides:
        title = "第一次打开前，先看这里"
    else:
        title = "视频剪辑 SOP 工作台"

    if needs_setup:
        lines = [
            "这个窗口打开的是现有工作台，只连接本机 127.0.0.1，不监听局域网。关掉窗口，就会停掉本应用自己启动的服务。",
            "",
            "还差这些：",
        ]
        for item in blockers + guides:
            lines.append("· " + item)
        lines += [
            "",
            "建议在项目根目录按这个顺序做：",
            "1. 没有 配置.json 时，打开「启动问卷.md」。让 AI 问你，或复制配置模板再改。不要写入密钥。",
            "2. 运行：python3 3-工具/check_env.py --fix",
            "3. 再双击本应用。",
            "",
            "ChatCut、驱动 AI（Claude Code / Codex / Cursor CLI / Pi）、ffmpeg、ego lite 不在这个应用里，仍要按 check_env.py 的说明单独安装并登录。应用不会代填账号，不会自动扣费，也没有「立即发布」。",
            "挑选、看片、授权发布、同意改标准，仍然要你自己在工作台里决定。",
        ]
    else:
        lines = [
            "可以打开工作台。只连接本机 127.0.0.1。关掉应用窗口，就会停掉本应用自己启动的服务。",
            "ChatCut、驱动 AI、ffmpeg、ego lite 若还没装，不影响打开这个窗口；剪辑和发布仍按 check_env.py 单独准备。",
        ]

    return {
        "root": str(root),
        "needs_setup": needs_setup,
        "can_launch": can_launch,
        "title": title,
        "message": "\n".join(lines),
        "questionnaire": str(root / "启动问卷.md"),
        "shell_hint": shell_hint(root),
        "bind": BIND,
        "port": port,
        "url": f"http://{BIND}:{port}/",
        "python": py or "",
        "server": str(root / MARK_SERVER),
        "command": command,
        "blockers": blockers,
        "guides": guides,
    }


def _decode_ipv4(hexip: str) -> str:
    raw = bytes.fromhex(hexip)
    return ".".join(str(b) for b in reversed(raw))


def _decode_ipv6(hexip: str) -> str:
    import ipaddress
    raw = bytes.fromhex(hexip)
    parts = [raw[i:i + 4][::-1] for i in range(0, 16, 4)]
    return str(ipaddress.IPv6Address(b"".join(parts)))


def _pid_for_socket_inode(inode: str) -> int | None:
    needle = f"socket:[{inode}]"
    proc = Path("/proc")
    if not proc.is_dir():
        return None
    try:
        names = list(proc.iterdir())
    except OSError:
        return None
    for pid_dir in names:
        if not pid_dir.name.isdigit():
            continue
        fd_dir = pid_dir / "fd"
        try:
            fds = list(fd_dir.iterdir())
        except OSError:
            continue
        for fd in fds:
            try:
                if os.readlink(fd) == needle:
                    return int(pid_dir.name)
            except OSError:
                continue
    return None


def command_line(pid: int) -> str:
    proc = Path(f"/proc/{pid}/cmdline")
    if proc.exists():
        try:
            return proc.read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
        except OSError:
            return ""
    try:
        result = subprocess.run(
            ["ps", "-p", str(pid), "-o", "command="],
            capture_output=True, text=True, timeout=3,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return result.stdout or ""


def is_workbench_server(pid: int) -> bool:
    cmd = command_line(pid)
    return "server.py" in cmd and "工作台" in cmd


def _listeners_proc(port: int) -> list[dict]:
    found = []
    seen = set()
    for path, ipv6 in ((Path("/proc/net/tcp"), False), (Path("/proc/net/tcp6"), True)):
        if not path.exists():
            continue
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()[1:]
        except OSError:
            continue
        for line in lines:
            parts = line.split()
            if len(parts) < 10:
                continue
            local, state, inode = parts[1], parts[3], parts[9]
            if state != "0A":
                continue
            try:
                ip_hex, port_hex = local.split(":")
                got = int(port_hex, 16)
            except ValueError:
                continue
            if got != port:
                continue
            addr = _decode_ipv6(ip_hex) if ipv6 else _decode_ipv4(ip_hex)
            pid = _pid_for_socket_inode(inode)
            key = (pid, addr)
            if key in seen:
                continue
            seen.add(key)
            found.append({
                "pid": pid,
                "addr": addr,
                "workbench": bool(pid and is_workbench_server(pid)),
            })
    return found


def _listeners_lsof(port: int) -> list[dict]:
    lsof = shutil.which("lsof")
    if not lsof:
        return []
    try:
        result = subprocess.run(
            [lsof, "-nP", f"-iTCP:{port}", "-sTCP:LISTEN", "-F", "pn"],
            capture_output=True, text=True, timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired):
        return []
    found = []
    pid = None
    for line in (result.stdout or "").splitlines():
        if not line:
            continue
        kind, value = line[0], line[1:]
        if kind == "p":
            try:
                pid = int(value)
            except ValueError:
                pid = None
        elif kind == "n" and pid:
            addr = value
            if addr.startswith("["):
                host = addr.split("]")[0].lstrip("[")
            else:
                host = addr.rsplit(":", 1)[0]
            if host in ("*", ""):
                host = "0.0.0.0"
            found.append({
                "pid": pid,
                "addr": host,
                "workbench": is_workbench_server(pid),
            })
    return found


def _listeners_ss(port: int) -> list[dict] | None:
    ss = shutil.which("ss")
    if not ss:
        return None
    try:
        result = subprocess.run(
            [ss, "-H", "-ltnp", f"sport = :{port}"],
            capture_output=True, text=True, timeout=3,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode != 0:
        return None
    rows = []
    for line in (result.stdout or "").splitlines():
        parts = line.split()
        if len(parts) < 4:
            continue
        local = parts[3]
        addr = local.rsplit(":", 1)[0]
        if addr.startswith("[") and addr.endswith("]"):
            addr = addr[1:-1]
        if addr in ("*", ""):
            addr = "0.0.0.0"
        pid = None
        marker = "pid="
        if marker in line:
            chunk = line.split(marker, 1)[1]
            digits = []
            for ch in chunk:
                if ch.isdigit():
                    digits.append(ch)
                else:
                    break
            if digits:
                pid = int("".join(digits))
        rows.append({
            "pid": pid,
            "addr": addr,
            "workbench": bool(pid and is_workbench_server(pid)),
        })
    return rows


def listeners(port: int) -> list[dict]:
    if Path("/proc/net/tcp").exists():
        via_ss = _listeners_ss(port)
        if via_ss is not None and (not via_ss or all(row.get("pid") for row in via_ss)):
            return via_ss
        # ss 看不见进程号时，改从 /proc 对 inode，避免误判成「不是工作台」。
        return _listeners_proc(port)
    return _listeners_lsof(port)


def describe_port(port: int) -> dict:
    rows = listeners(port)
    if not rows:
        return {"listeners": [], "localhost_only": True, "busy": False}
    only_local = all(row.get("addr") in LOCAL_ADDRS for row in rows)
    return {"listeners": rows, "localhost_only": only_local, "busy": True}


def owns_server(pid: int, port: int) -> bool:
    """仅当这个进程是工作台、并且只监听本机时，应用才可以在退出时关掉它。"""
    if pid <= 0 or not is_workbench_server(pid):
        return False
    info = describe_port(port)
    if not info["localhost_only"]:
        return False
    return any(row.get("pid") == pid and row.get("workbench") for row in info["listeners"])


def _print_check(report: dict, as_json: bool) -> int:
    if as_json:
        print(json.dumps(report, ensure_ascii=False, indent=1))
    else:
        print(report["title"])
        print(report["message"])
        if report["can_launch"]:
            print("\n启动命令：")
            print(" ".join(report["command"]))
    return 0 if report["can_launch"] else 2


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="视频剪辑 SOP macOS 工作台启动器")
    sub = parser.add_subparsers(dest="cmd", required=True)

    check = sub.add_parser("check", help="检查配置、文件夹和数据库（只读）")
    check.add_argument("--root", default="")
    check.add_argument("--json", action="store_true")

    serve = sub.add_parser("serve", help="在前台启动工作台，只绑定 127.0.0.1")
    serve.add_argument("--root", default="")

    listen = sub.add_parser("listen", help="查看谁在监听某个端口")
    listen.add_argument("--port", type=int, required=True)
    listen.add_argument("--json", action="store_true")

    owns = sub.add_parser("owns", help="这个进程是不是本应用可以关闭的本机工作台")
    owns.add_argument("--pid", type=int, required=True)
    owns.add_argument("--port", type=int, required=True)

    args = parser.parse_args(argv)
    if args.cmd == "listen":
        info = describe_port(args.port)
        if args.json:
            print(json.dumps(info, ensure_ascii=False))
        else:
            print(json.dumps(info, ensure_ascii=False, indent=1))
        return 0
    if args.cmd == "owns":
        ok = owns_server(args.pid, args.port)
        print("yes" if ok else "no")
        return 0 if ok else 1

    root = Path(args.root).expanduser() if args.root else default_root()
    if root is None or not is_project_root(root):
        report = {
            "root": str(root or ""),
            "needs_setup": True,
            "can_launch": False,
            "title": "还不能打开工作台",
            "message": "没有找到视频剪辑 SOP 的项目文件夹。请选择含有 AGENTS.md 和 3-工具/工作台/server.py 的那一层。",
            "questionnaire": "",
            "shell_hint": "python3 3-工具/check_env.py --fix",
            "bind": BIND,
            "port": 8765,
            "url": f"http://{BIND}:8765/",
            "python": find_python() or "",
            "server": "",
            "command": [],
            "blockers": ["没有找到项目文件夹。"],
            "guides": [],
        }
        if args.cmd == "serve":
            print(report["message"], file=sys.stderr)
            return 2
        return _print_check(report, args.json)

    report = assess(root)
    if args.cmd == "check":
        return _print_check(report, args.json)
    if not report["can_launch"]:
        print(report["message"], file=sys.stderr)
        return 2
    cmd = report["command"]
    if "--bind" not in cmd or cmd[cmd.index("--bind") + 1] != BIND or "0.0.0.0" in cmd:
        print("拒绝启动：命令不是只绑定 127.0.0.1。", file=sys.stderr)
        return 2
    os.execv(cmd[0], cmd)
    return 1


if __name__ == "__main__":
    sys.exit(main())
