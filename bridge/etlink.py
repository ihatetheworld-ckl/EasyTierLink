#!/usr/bin/python3
"""EasyTierLink Mac <-> Windows smart compute bridge CLI and library.

Compatible with macOS system Python 3.9+ using stdlib only.
"""
from __future__ import annotations

import argparse
import base64
import fcntl
import json
import os
import posixpath
import re
import shlex
import socket
import subprocess
import sys
import tarfile
import tempfile
import time
import uuid
from contextlib import contextmanager
from typing import Any, Callable, Dict, Iterator, List, Optional, Tuple

HOME = os.path.expanduser("~")
STATE_DIR = os.path.join(HOME, ".local", "share", "easytierlink")
STATE_PATH = os.path.join(STATE_DIR, "bridge-state.json")
LOCK_PATH = os.path.join(STATE_DIR, "bridge-state.lock")
HELPER_PATH = "/usr/local/libexec/easytierlink-helper"
SSH_KEY_DEFAULT = os.path.join(HOME, ".ssh", "id_ed25519_win_bridge")
SSH_CM_PATTERN = os.path.join(HOME, ".ssh", "cm-etlink-%r@%h:%p")
CODEX_CONFIG_PATH = os.path.join(HOME, ".codex", "config.toml")
AGY_MCP_CONFIG_PATH = os.path.join(HOME, ".gemini", "config", "mcp_config.json")

PROJECT_NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")
DEFAULT_EXCLUDES = [
    ".git",
    "node_modules",
    ".venv",
    "venv",
    "__pycache__",
    ".DS_Store",
    "target",
    ".build",
    "build",
    "dist",
    ".next",
    ".nuxt",
    ".gradle",
    "*.pyc",
    ".etlink-manifest.json",
]

DEFAULT_STATE: Dict[str, Any] = {
    "lanHost": os.environ.get("ETLINK_LAN_HOST", ""),
    "easytierHost": os.environ.get("ETLINK_EASYTIER_HOST", "10.144.144.1"),
    "sshPort": int(os.environ.get("ETLINK_SSH_PORT", "22")),
    "sshUser": os.environ.get("ETLINK_SSH_USER", os.environ.get("USER", "user")),
    "sshKeyPath": SSH_KEY_DEFAULT,
    "wslDistro": os.environ.get("ETLINK_WSL_DISTRO", "Ubuntu-24.04"),
    "defaultTarget": "wsl",
    "autoConnectEnabled": True,
    "autoDisconnectEnabled": True,
    "idleDisconnectMinutes": 15,
    "startedByBridge": False,
    "lastActivityEpoch": 0.0,
    "lastRoute": "offline",
    "lastWindowsMetrics": None,
    "activeJobs": [],
    "recentJobs": [],
    "activeTunnels": [],
}


def ensure_state_dir() -> None:
    os.makedirs(STATE_DIR, exist_ok=True)


@contextmanager
def state_lock() -> Iterator[None]:
    ensure_state_dir()
    with open(LOCK_PATH, "a+", encoding="utf-8") as fh:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX)
        try:
            yield
        finally:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)


def _read_state_unlocked() -> Dict[str, Any]:
    state = json.loads(json.dumps(DEFAULT_STATE))
    if os.path.exists(STATE_PATH):
        try:
            with open(STATE_PATH, "r", encoding="utf-8") as fh:
                raw = json.load(fh)
            if isinstance(raw, dict):
                for k, v in raw.items():
                    state[k] = v
        except Exception:
            pass
    return state


def _write_state_unlocked(state: Dict[str, Any]) -> None:
    ensure_state_dir()
    tmp = f"{STATE_PATH}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(state, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
    os.replace(tmp, STATE_PATH)


def load_state() -> Dict[str, Any]:
    with state_lock():
        state = _read_state_unlocked()
        if not os.path.exists(STATE_PATH):
            _write_state_unlocked(state)
        return state


def update_state(mutator: Callable[[Dict[str, Any]], Any]) -> Dict[str, Any]:
    with state_lock():
        state = _read_state_unlocked()
        mutator(state)
        _write_state_unlocked(state)
        return state


def touch_activity(route: Optional[str] = None, started_by_bridge: Optional[bool] = None) -> Dict[str, Any]:
    def _mut(s: Dict[str, Any]) -> None:
        s["lastActivityEpoch"] = time.time()
        if route is not None:
            s["lastRoute"] = route
        if started_by_bridge is not None:
            s["startedByBridge"] = started_by_bridge

    return update_state(_mut)


def validate_project_name(project: str) -> str:
    if not project or project in (".", "..") or not PROJECT_NAME_RE.match(project):
        raise ValueError(f"Invalid project name: {project!r} (allowed: A-Za-z0-9._-)")
    return project


def remote_workspace(project: str, target: str) -> str:
    proj = validate_project_name(project)
    if target == "wsl":
        return f"/root/remote-work/{proj}"
    if target == "windows":
        return f"E:\\RemoteWork\\{proj}"
    raise ValueError(f"Unknown target: {target!r}")


def is_easytier_running() -> bool:
    res = subprocess.run(["/usr/bin/pgrep", "-x", "easytier-core"], capture_output=True)
    return res.returncode == 0


def is_moonlight_running() -> bool:
    res = subprocess.run(["/usr/bin/pgrep", "-x", "Moonlight"], capture_output=True)
    return res.returncode == 0


def is_helper_installed() -> bool:
    if not os.access(HELPER_PATH, os.X_OK):
        return False
    res = subprocess.run(["/usr/bin/sudo", "-n", HELPER_PATH, "status"], capture_output=True)
    return res.returncode == 0


def is_pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def probe_ssh_banner(host: str, port: int = 22, timeout: float = 1.0) -> Tuple[bool, Optional[float]]:
    """Verify real SSH server by reading the SSH-2.0 banner (defeats proxy TUN fake SYN-ACK)."""
    if not host:
        return False, None
    start = time.monotonic()
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.settimeout(timeout)
    try:
        sock.connect((host, port))
        banner = sock.recv(64)
        if banner.startswith(b"SSH-"):
            rtt_ms = round((time.monotonic() - start) * 1000.0, 1)
            return True, rtt_ms
        return False, None
    except OSError:
        return False, None
    finally:
        try:
            sock.close()
        except OSError:
            pass


def resolve_route(ensure_connect: bool = True, max_wait_sec: float = 15.0) -> Dict[str, Any]:
    state = load_state()
    lan_host = state["lanHost"]
    et_host = state["easytierHost"]
    ssh_port = int(state.get("sshPort", 22))

    # 1. Prefer real LAN if reachable
    ok, rtt = probe_ssh_banner(lan_host, ssh_port, timeout=0.9)
    if ok:
        touch_activity(route="lan")
        return {"route": "lan", "host": lan_host, "port": ssh_port, "rtt_ms": rtt, "auto_started": False}

    # 2. Check existing EasyTier P2P
    ok, rtt = probe_ssh_banner(et_host, ssh_port, timeout=1.5)
    if ok:
        touch_activity(route="easytier")
        return {"route": "easytier", "host": et_host, "port": ssh_port, "rtt_ms": rtt, "auto_started": False}

    # 3. Auto-start EasyTier if permitted and helper installed
    if ensure_connect and state.get("autoConnectEnabled", True) and is_helper_installed():
        was_running = is_easytier_running()
        auto_started = False
        if not was_running:
            res = subprocess.run(["/usr/bin/sudo", "-n", HELPER_PATH, "start"], capture_output=True, text=True)
            if res.returncode == 0:
                auto_started = True
        deadline = time.monotonic() + max_wait_sec
        while time.monotonic() < deadline:
            ok, rtt = probe_ssh_banner(et_host, ssh_port, timeout=1.2)
            if ok:
                touch_activity(route="easytier", started_by_bridge=True if auto_started else None)
                return {
                    "route": "easytier",
                    "host": et_host,
                    "port": ssh_port,
                    "rtt_ms": rtt,
                    "auto_started": auto_started,
                }
            time.sleep(0.8)

    update_state(lambda s: s.__setitem__("lastRoute", "offline"))
    return {"route": "offline", "host": None, "port": ssh_port, "rtt_ms": None, "auto_started": False}


def _ssh_base_args(host: str, state: Dict[str, Any], multiplex: bool = True) -> List[str]:
    key_path = state.get("sshKeyPath") or SSH_KEY_DEFAULT
    user = state.get("sshUser") or os.environ.get("USER", "user")
    port = str(state.get("sshPort", 22))
    args = [
        "/usr/bin/ssh",
        "-F", "/dev/null",
        "-i", key_path,
        "-p", port,
        "-o", "IdentitiesOnly=yes",
        "-o", "BatchMode=yes",
        "-o", "StrictHostKeyChecking=accept-new",
        "-o", "ConnectTimeout=8",
        "-o", "ServerAliveInterval=15",
        "-o", "ServerAliveCountMax=3",
    ]
    if multiplex:
        args.extend([
            "-o", "ControlMaster=auto",
            "-o", f"ControlPath={SSH_CM_PATTERN}",
            "-o", "ControlPersist=180",
        ])
    args.append(f"{user}@{host}")
    return args


def ssh_exec_framed(
    host: str,
    target: str,
    command: str,
    cwd: Optional[str] = None,
    timeout: int = 300,
    stdin_bytes: Optional[bytes] = None,
) -> Dict[str, Any]:
    state = load_state()
    distro = state.get("wslDistro", "Ubuntu-24.04")
    nonce = uuid.uuid4().hex[:12]
    begin_m = f"__ETLINK_BEGIN_{nonce}__"
    exit_prefix = f"__ETLINK_EXIT_{nonce}:"
    end_m = f"__ETLINK_END_{nonce}__"

    if target == "wsl":
        cd_part = f"cd {shlex.quote(cwd)} || exit 1\n" if cwd else ""
        script = (
            f"printf '%s\\n' {shlex.quote(begin_m)}\n"
            f"{cd_part}"
            f"{command}\n"
            f"__rc=$?\n"
            f"printf '\\n%s%d__\\n' {shlex.quote(exit_prefix)} \"$__rc\"\n"
            f"printf '%s\\n' {shlex.quote(end_m)}\n"
            f"exit 0\n"
        )
        b64 = base64.b64encode(script.encode("utf-8")).decode("ascii")
        remote_cmd = f"wsl -d {distro} -- bash -c \"echo {b64} | base64 -d | bash\""
    elif target == "windows":
        cd_part = f"Set-Location -LiteralPath '{cwd.replace(chr(39), chr(39)*2)}'\n" if cwd else ""
        ps_script = (
            "[Console]::OutputEncoding = [Text.Encoding]::UTF8\n"
            "[Console]::InputEncoding = [Text.Encoding]::UTF8\n"
            f"Write-Output '{begin_m}'\n"
            f"{cd_part}"
            "$global:LASTEXITCODE = 0\n"
            "try {\n"
            f"{command}\n"
            "  if ($null -eq $LASTEXITCODE) { $__rc = 0 } else { $__rc = [int]$LASTEXITCODE }\n"
            "} catch {\n"
            "  [Console]::Error.WriteLine($_.Exception.Message)\n"
            "  $__rc = 1\n"
            "}\n"
            f"Write-Output ('{exit_prefix}' + $__rc + '__')\n"
            f"Write-Output '{end_m}'\n"
        )
        b64 = base64.b64encode(ps_script.encode("utf-16le")).decode("ascii")
        remote_cmd = f"powershell -NoProfile -EncodedCommand {b64}"
    else:
        raise ValueError(f"Unsupported target: {target}")

    args = _ssh_base_args(host, state) + [remote_cmd]
    start = time.monotonic()
    proc = subprocess.run(args, input=stdin_bytes, capture_output=True, timeout=timeout)
    elapsed_ms = round((time.monotonic() - start) * 1000.0, 1)

    raw_out = proc.stdout.decode("utf-8", errors="replace").replace("\r\n", "\n")
    raw_err = proc.stderr.decode("utf-8", errors="replace").replace("\r\n", "\n")

    b_idx = raw_out.find(begin_m)
    e_idx = raw_out.find(end_m)
    if b_idx != -1 and e_idx != -1 and e_idx > b_idx:
        body = raw_out[b_idx + len(begin_m):e_idx]
        if body.startswith("\n"):
            body = body[1:]
        m_exit = re.search(rf"\n?{re.escape(exit_prefix)}(-?\d+)__\s*$", body)
        if m_exit:
            rc = int(m_exit.group(1))
            stdout_clean = body[:m_exit.start()]
        else:
            rc = proc.returncode
            stdout_clean = body
    else:
        rc = proc.returncode if proc.returncode != 0 else 1
        stdout_clean = raw_out

    touch_activity()
    return {
        "exit_code": rc,
        "stdout": stdout_clean.rstrip("\n"),
        "stderr": raw_err.strip(),
        "elapsed_ms": elapsed_ms,
    }


def _match_exclude(rel_path: str, name: str, patterns: List[str]) -> bool:
    for pat in patterns:
        if pat.startswith("*"):
            if name.endswith(pat[1:]) or rel_path.endswith(pat[1:]):
                return True
        elif "/" in pat:
            if rel_path == pat or rel_path.startswith(pat + "/"):
                return True
        else:
            if name == pat or pat in rel_path.split("/"):
                return True
    return False


def scan_local_manifest(local_dir: str, excludes: Optional[List[str]] = None) -> Dict[str, List[int]]:
    root = os.path.abspath(local_dir)
    if not os.path.isdir(root):
        raise FileNotFoundError(f"Local directory does not exist: {root}")
    patterns = list(DEFAULT_EXCLUDES) + (excludes or [])
    manifest: Dict[str, List[int]] = {}
    for cur, dirs, files in os.walk(root):
        rel_dir = os.path.relpath(cur, root)
        rel_dir_posix = "" if rel_dir == "." else rel_dir.replace(os.sep, "/")
        dirs[:] = [
            d for d in sorted(dirs)
            if not _match_exclude(posixpath.join(rel_dir_posix, d) if rel_dir_posix else d, d, patterns)
        ]
        for fname in sorted(files):
            rel = posixpath.join(rel_dir_posix, fname) if rel_dir_posix else fname
            if _match_exclude(rel, fname, patterns):
                continue
            full = os.path.join(cur, fname)
            if os.path.islink(full):
                continue
            st = os.stat(full)
            manifest[rel] = [int(st.st_size), int(st.st_mtime)]
    return manifest


def _push_bytes_handshake(
    host: str,
    target: str,
    payload_bytes: bytes,
    remote_dir: str,
    to_delete: List[str],
    timeout: int = 180,
) -> None:
    state = load_state()
    distro = state.get("wslDistro", "Ubuntu-24.04")
    nonce = uuid.uuid4().hex[:12]
    ready_m = f"__ETLINK_READY_{nonce}__"
    eof_m = f"__ETLINK_EOF_{nonce}__"
    ok_m = f"__ETLINK_OK_{nonce}__"

    if target == "wsl":
        remote_py = f"""
import base64, os, sys, tarfile
r_dir = os.path.abspath({remote_dir!r})
tmp_tgz = {("/tmp/etlink-in-" + nonce + ".tar.gz")!r}
ready_m = {ready_m!r}
eof_m = {eof_m!r}
ok_m = {ok_m!r}
to_delete = {to_delete!r}
os.makedirs(r_dir, exist_ok=True)
print(ready_m, flush=True)
chunks = []
for line in sys.stdin:
    s = line.strip()
    if s == eof_m:
        break
    if s:
        chunks.append(s)
data = base64.b64decode("".join(chunks))
with open(tmp_tgz, "wb") as fh:
    fh.write(data)
try:
    for rel in to_delete:
        p = os.path.abspath(os.path.join(r_dir, rel))
        if p.startswith(r_dir + os.sep) and os.path.exists(p):
            os.remove(p)
    with tarfile.open(tmp_tgz, "r:gz") as tar:
        tar.extractall(r_dir)
finally:
    if os.path.exists(tmp_tgz):
        os.remove(tmp_tgz)
print(ok_m, flush=True)
"""
        b64_py = base64.b64encode(remote_py.encode("utf-8")).decode("ascii")
        remote_cmd = f"wsl -d {distro} -- python3 -c \"import base64; exec(base64.b64decode('{b64_py}'))\""
    elif target == "windows":
        del_items = ",".join(f"'{d.replace('/', chr(92)).replace(chr(39), chr(39)*2)}'" for d in to_delete)
        r_dir_ps = remote_dir.replace("'", "''")
        ps_script = (
            "[Console]::OutputEncoding = [Text.Encoding]::UTF8\n"
            "[Console]::InputEncoding = [Text.Encoding]::ASCII\n"
            f"$rDir = [IO.Path]::GetFullPath('{r_dir_ps}')\n"
            "New-Item -ItemType Directory -Path $rDir -Force | Out-Null\n"
            f"[Console]::Out.WriteLine('{ready_m}'); [Console]::Out.Flush()\n"
            "$sb = New-Object Text.StringBuilder\n"
            f"while ($null -ne ($line = [Console]::In.ReadLine())) {{ $t = $line.Trim(); if ($t -eq '{eof_m}') {{ break }}; if ($t.Length -gt 0) {{ [void]$sb.Append($t) }} }}\n"
            "$bytes = [Convert]::FromBase64String($sb.ToString())\n"
            "$tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'etlink-in-' + [Guid]::NewGuid().ToString('N') + '.tar.gz')\n"
            "try {\n"
            "  [IO.File]::WriteAllBytes($tmp, $bytes)\n"
            + (
                f"  foreach ($rel in @({del_items})) {{ $p = [IO.Path]::GetFullPath((Join-Path $rDir $rel)); if ($p.StartsWith($rDir + [IO.Path]::DirectorySeparatorChar) -and (Test-Path -LiteralPath $p)) {{ Remove-Item -LiteralPath $p -Force }} }}\n"
                if to_delete else ""
            )
            + "  & tar.exe -xzf $tmp -C $rDir\n"
            "  if ($LASTEXITCODE -ne 0) { throw ('tar failed ' + $LASTEXITCODE) }\n"
            "} finally {\n"
            "  if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }\n"
            "}\n"
            f"[Console]::Out.WriteLine('{ok_m}'); [Console]::Out.Flush()\n"
        )
        b64_ps = base64.b64encode(ps_script.encode("utf-16le")).decode("ascii")
        remote_cmd = f"powershell -NoProfile -EncodedCommand {b64_ps}"
    else:
        raise ValueError(f"Unsupported target: {target}")

    args = _ssh_base_args(host, state) + [remote_cmd]
    proc = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    ready_seen = False
    ok_seen = False
    other_lines: List[str] = []
    try:
        assert proc.stdout is not None and proc.stdin is not None
        while True:
            raw_line = proc.stdout.readline()
            if not raw_line:
                break
            text = raw_line.decode("utf-8", errors="replace").strip()
            if not ready_seen:
                if text == ready_m:
                    ready_seen = True
                    b64_data = base64.b64encode(payload_bytes).decode("ascii")
                    for i in range(0, len(b64_data), 65536):
                        proc.stdin.write((b64_data[i:i + 65536] + "\n").encode("ascii"))
                    proc.stdin.write((eof_m + "\n").encode("ascii"))
                    proc.stdin.flush()
                    proc.stdin.close()
                continue
            if text == ok_m:
                ok_seen = True
            elif text:
                other_lines.append(text)
        rc = proc.wait(timeout=timeout)
    except Exception:
        proc.kill()
        raise

    err_text = proc.stderr.read().decode("utf-8", errors="replace").strip() if proc.stderr else ""
    if not ready_seen or not ok_seen or rc != 0:
        detail = err_text or "\n".join(other_lines) or f"ready={ready_seen}, ok={ok_seen}, rc={rc}"
        raise RuntimeError(f"Remote push handshake failed: {detail}")


def sync_push(
    local_dir: str,
    project: str,
    target: str = "wsl",
    excludes: Optional[List[str]] = None,
    clean_deleted: bool = True,
) -> Dict[str, Any]:
    start = time.monotonic()
    route_info = resolve_route(ensure_connect=True)
    host = route_info.get("host")
    if not host:
        raise RuntimeError("Windows 不可达（局域网与 EasyTier 均未连通）")

    root = os.path.abspath(local_dir)
    local_manifest = scan_local_manifest(root, excludes=excludes)
    r_dir = remote_workspace(project, target)

    if target == "wsl":
        prep_cmd = f"mkdir -p {shlex.quote(r_dir)} && (cat {shlex.quote(r_dir)}/.etlink-manifest.json 2>/dev/null || echo '{{}}')"
    else:
        prep_cmd = (
            f"New-Item -ItemType Directory -Path '{r_dir}' -Force | Out-Null; "
            f"$m = Join-Path '{r_dir}' '.etlink-manifest.json'; "
            "if (Test-Path -LiteralPath $m) { Get-Content -LiteralPath $m -Raw -Encoding UTF8 } else { Write-Output '{}' }"
        )
    prep = ssh_exec_framed(host, target, prep_cmd, timeout=60)
    try:
        remote_manifest = json.loads(prep["stdout"]) if prep["stdout"].strip() else {}
        if not isinstance(remote_manifest, dict):
            remote_manifest = {}
    except Exception:
        remote_manifest = {}

    to_upload = [rel for rel, meta in local_manifest.items() if remote_manifest.get(rel) != meta]
    to_delete = [rel for rel in remote_manifest.keys() if rel not in local_manifest] if clean_deleted else []
    skipped = len(local_manifest) - len(to_upload)

    transfer_bytes = 0
    if to_upload or to_delete or (local_manifest != remote_manifest):
        fd, tmp_tgz = tempfile.mkstemp(prefix="etlink-push-", suffix=".tar.gz", dir="/tmp")
        os.close(fd)
        fd_m, tmp_man = tempfile.mkstemp(prefix="etlink-man-", suffix=".json", dir="/tmp")
        os.close(fd_m)
        try:
            with open(tmp_man, "w", encoding="utf-8") as fh:
                json.dump(local_manifest, fh, ensure_ascii=False, separators=(",", ":"))
            with tarfile.open(tmp_tgz, "w:gz") as tar:
                for rel in to_upload:
                    tar.add(os.path.join(root, rel.replace("/", os.sep)), arcname=rel, recursive=False)
                tar.add(tmp_man, arcname=".etlink-manifest.json", recursive=False)
            with open(tmp_tgz, "rb") as fh:
                tgz_bytes = fh.read()
            transfer_bytes = len(tgz_bytes)
            _push_bytes_handshake(host, target, tgz_bytes, r_dir, to_delete, timeout=180)
        finally:
            for p in (tmp_tgz, tmp_man):
                try:
                    os.remove(p)
                except OSError:
                    pass

    return {
        "route": route_info["route"],
        "host": host,
        "target": target,
        "remote_dir": r_dir,
        "uploaded_files": len(to_upload),
        "deleted_files": len(to_delete),
        "skipped_files": skipped,
        "transfer_bytes": transfer_bytes,
        "elapsed_ms": round((time.monotonic() - start) * 1000.0, 1),
    }


def _safe_extract_tar(tar_path: str, dest_dir: str) -> List[str]:
    dest_abs = os.path.abspath(dest_dir)
    os.makedirs(dest_abs, exist_ok=True)
    extracted: List[str] = []
    with tarfile.open(tar_path, "r:gz") as tar:
        members = tar.getmembers()
        for m in members:
            if m.islnk() or m.issym():
                raise RuntimeError(f"Refusing unsafe link in archive: {m.name}")
            target_path = os.path.abspath(os.path.join(dest_abs, m.name))
            if target_path != dest_abs and not target_path.startswith(dest_abs + os.sep):
                raise RuntimeError(f"Refusing path traversal in archive: {m.name}")
        tar.extractall(dest_abs)
        for m in members:
            if m.isfile():
                extracted.append(m.name)
    return extracted


def sync_pull(
    project: str,
    remote_subpaths: List[str],
    local_dir: str,
    target: str = "wsl",
) -> Dict[str, Any]:
    if not remote_subpaths:
        raise ValueError("remote_subpaths must not be empty")
    for sub in remote_subpaths:
        if not sub or sub.startswith("/") or "\\" in sub or ".." in sub.split("/"):
            raise ValueError(f"Unsafe remote subpath: {sub!r}")

    start = time.monotonic()
    route_info = resolve_route(ensure_connect=True)
    host = route_info.get("host")
    if not host:
        raise RuntimeError("Windows 不可达（局域网与 EasyTier 均未连通）")

    r_dir = remote_workspace(project, target)
    if target == "wsl":
        quoted_subs = " ".join(shlex.quote(s) for s in remote_subpaths)
        pack_cmd = f"cd {shlex.quote(r_dir)} && tar -czf - {quoted_subs} | base64 | tr -d '\\n'"
        res = ssh_exec_framed(host, "wsl", pack_cmd, timeout=180)
    else:
        quoted_subs = " ".join(f'"{s.replace(chr(34), "")}"' for s in remote_subpaths)
        pack_cmd = (
            "$tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'etlink-pull-' + [Guid]::NewGuid().ToString('N') + '.tar.gz')\n"
            "try {\n"
            f"  & tar.exe -czf $tmp -C '{r_dir}' {quoted_subs}\n"
            "  if ($LASTEXITCODE -ne 0) { throw ('tar failed ' + $LASTEXITCODE) }\n"
            "  Write-Output ([Convert]::ToBase64String([IO.File]::ReadAllBytes($tmp)))\n"
            "} finally {\n"
            "  if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }\n"
            "}\n"
        )
        res = ssh_exec_framed(host, "windows", pack_cmd, timeout=180)

    if res["exit_code"] != 0:
        raise RuntimeError(f"Remote pack failed: {res['stderr'] or res['stdout']}")

    tgz_bytes = base64.b64decode("".join(res["stdout"].split()))
    fd, local_tgz = tempfile.mkstemp(prefix="etlink-pull-", suffix=".tar.gz", dir="/tmp")
    os.close(fd)
    try:
        with open(local_tgz, "wb") as fh:
            fh.write(tgz_bytes)
        extracted = _safe_extract_tar(local_tgz, local_dir)
        size_bytes = len(tgz_bytes)
    finally:
        try:
            os.remove(local_tgz)
        except OSError:
            pass

    return {
        "route": route_info["route"],
        "host": host,
        "target": target,
        "local_dir": os.path.abspath(local_dir),
        "files": extracted,
        "file_count": len(extracted),
        "transfer_bytes": size_bytes,
        "elapsed_ms": round((time.monotonic() - start) * 1000.0, 1),
    }


def _record_job(job: Dict[str, Any], active: bool) -> None:
    def _mut(s: Dict[str, Any]) -> None:
        s["activeJobs"] = [j for j in s.get("activeJobs", []) if j.get("id") != job["id"]]
        if active:
            s["activeJobs"].append(job)
        else:
            rec = [j for j in s.get("recentJobs", []) if j.get("id") != job["id"]]
            rec.insert(0, job)
            s["recentJobs"] = rec[:15]

    update_state(_mut)


def exec_remote(
    command: str,
    project: Optional[str] = None,
    target: str = "wsl",
    cwd: Optional[str] = None,
    timeout_sec: int = 300,
    background: bool = False,
) -> Dict[str, Any]:
    route_info = resolve_route(ensure_connect=True)
    host = route_info.get("host")
    if not host:
        raise RuntimeError("Windows 不可达（局域网与 EasyTier 均未连通）")

    effective_cwd = cwd
    if not effective_cwd and project:
        effective_cwd = remote_workspace(project, target)

    job_id = uuid.uuid4().hex[:8]
    short_cmd = command.strip().splitlines()[0][:80]
    started_at = time.time()

    if not background:
        res = ssh_exec_framed(host, target, command, cwd=effective_cwd, timeout=timeout_sec)
        job_rec = {
            "id": job_id,
            "project": project or "-",
            "target": target,
            "command": short_cmd,
            "route": route_info["route"],
            "status": "completed" if res["exit_code"] == 0 else "failed",
            "exit_code": res["exit_code"],
            "started_at": started_at,
            "finished_at": time.time(),
            "elapsed_ms": res["elapsed_ms"],
        }
        _record_job(job_rec, active=False)
        res["job_id"] = job_id
        res["route"] = route_info["route"]
        res["host"] = host
        res["target"] = target
        res["cwd"] = effective_cwd
        return res

    # Background detached execution
    if target == "wsl":
        log_file = f"/tmp/etlink-job-{job_id}.log"
        rc_file = f"/tmp/etlink-job-{job_id}.rc"
        inner_b64 = base64.b64encode(command.encode("utf-8")).decode("ascii")
        cd_part = f"cd {shlex.quote(effective_cwd)} || exit 1; " if effective_cwd else ""
        launch = (
            f"nohup bash -c '{cd_part}echo {inner_b64} | base64 -d | bash; echo $? > {rc_file}' "
            f"> {log_file} 2>&1 </dev/null & echo $!"
        )
        res = ssh_exec_framed(host, "wsl", launch, timeout=30)
        if res["exit_code"] != 0:
            raise RuntimeError(f"Failed to start background job: {res['stderr'] or res['stdout']}")
        pid = int(res["stdout"].strip().splitlines()[-1])
        job_rec = {
            "id": job_id,
            "project": project or "-",
            "target": "wsl",
            "command": short_cmd,
            "route": route_info["route"],
            "host": host,
            "pid": pid,
            "log_file": log_file,
            "rc_file": rc_file,
            "status": "running",
            "started_at": started_at,
        }
    else:
        log_file = f"E:\\RemoteWork\\.etlink-job-{job_id}.log"
        rc_file = f"E:\\RemoteWork\\.etlink-job-{job_id}.rc"
        cd_part = f"Set-Location -LiteralPath '{effective_cwd}'; " if effective_cwd else ""
        wrapped_ps = f"{cd_part}try {{ {command}\n $rc = if ($null -eq $LASTEXITCODE) {{ 0 }} else {{ [int]$LASTEXITCODE }} }} catch {{ Write-Error $_; $rc = 1 }}; [IO.File]::WriteAllText('{rc_file}', \"$rc\")"
        ps_b64 = base64.b64encode(wrapped_ps.encode("utf-16le")).decode("ascii")
        runner = (
            "New-Item -ItemType Directory -Path 'E:\\RemoteWork' -Force | Out-Null; "
            f"$cmd = \"powershell -NoProfile -EncodedCommand {ps_b64} > `\"{log_file}`\" 2>&1\"; "
            "$p = Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', $cmd -WindowStyle Hidden -PassThru; "
            "Write-Output $p.Id"
        )
        res = ssh_exec_framed(host, "windows", runner, timeout=30)
        if res["exit_code"] != 0:
            raise RuntimeError(f"Failed to start Windows background job: {res['stderr'] or res['stdout']}")
        pid = int(res["stdout"].strip().splitlines()[-1])
        job_rec = {
            "id": job_id,
            "project": project or "-",
            "target": "windows",
            "command": short_cmd,
            "route": route_info["route"],
            "host": host,
            "pid": pid,
            "log_file": log_file,
            "rc_file": rc_file,
            "status": "running",
            "started_at": started_at,
        }

    _record_job(job_rec, active=True)
    return {
        "job_id": job_id,
        "status": "running",
        "pid": pid,
        "route": route_info["route"],
        "host": host,
        "target": target,
        "log_file": log_file,
    }


def get_job_status(job_id: str, tail_lines: int = 80) -> Dict[str, Any]:
    state = load_state()
    job = None
    for j in state.get("activeJobs", []) + state.get("recentJobs", []):
        if j.get("id") == job_id:
            job = dict(j)
            break
    if not job:
        raise KeyError(f"Unknown job_id: {job_id}")
    if job.get("status") in ("completed", "failed"):
        return job

    route_info = resolve_route(ensure_connect=True)
    host = route_info.get("host")
    if not host:
        raise RuntimeError("Windows 不可达，无法查询后台任务")

    target = job["target"]
    pid = int(job["pid"])
    log_file = job["log_file"]
    rc_file = job["rc_file"]
    lines = max(1, min(int(tail_lines), 500))

    if target == "wsl":
        cmd = (
            f"if ps -p {pid} >/dev/null 2>&1; then echo STATE=running; else echo STATE=done; fi\n"
            f"if [ -f {shlex.quote(rc_file)} ]; then echo RC=$(cat {shlex.quote(rc_file)}); fi\n"
            f"echo '---LOG---'\n"
            f"tail -n {lines} {shlex.quote(log_file)} 2>/dev/null || true\n"
        )
    else:
        cmd = (
            f"if (Get-Process -Id {pid} -ErrorAction SilentlyContinue) {{ Write-Output 'STATE=running' }} else {{ Write-Output 'STATE=done' }}\n"
            f"if (Test-Path -LiteralPath '{rc_file}') {{ Write-Output ('RC=' + (Get-Content -LiteralPath '{rc_file}' -Raw).Trim()) }}\n"
            "Write-Output '---LOG---'\n"
            f"if (Test-Path -LiteralPath '{log_file}') {{ Get-Content -LiteralPath '{log_file}' -Tail {lines} }}\n"
        )

    res = ssh_exec_framed(host, target, cmd, timeout=30)
    out = res["stdout"]
    head, _, log_tail = out.partition("---LOG---\n")
    running = "STATE=running" in head
    rc_match = re.search(r"RC=(-?\d+)", head)
    exit_code = int(rc_match.group(1)) if rc_match else None

    if not running:
        final_rc = 0 if exit_code is None else exit_code
        job["status"] = "completed" if final_rc == 0 else "failed"
        job["exit_code"] = final_rc
        job["finished_at"] = time.time()
        _record_job(job, active=False)

    return {
        "job_id": job_id,
        "status": job["status"],
        "exit_code": job.get("exit_code"),
        "route": route_info["route"],
        "target": target,
        "log_tail": log_tail.strip(),
    }


def open_tunnel(remote_port: int, local_port: int) -> Dict[str, Any]:
    if not (1 <= remote_port <= 65535 and 1024 <= local_port <= 65535):
        raise ValueError("Invalid port range (local_port 1024-65535, remote_port 1-65535)")
    route_info = resolve_route(ensure_connect=True)
    host = route_info.get("host")
    if not host:
        raise RuntimeError("Windows 不可达，无法建立端口隧道")

    state = load_state()
    args = _ssh_base_args(host, state, multiplex=False)
    # Replace final user@host with flags + user@host
    target_spec = args.pop()
    args.extend([
        "-fN",
        "-o", "ExitOnForwardFailure=yes",
        "-L", f"127.0.0.1:{local_port}:127.0.0.1:{remote_port}",
        target_spec,
    ])
    res = subprocess.run(args, capture_output=True, text=True, timeout=15)
    if res.returncode != 0:
        raise RuntimeError(f"Failed to open tunnel: {res.stderr.strip()}")

    pg = subprocess.run(
        ["/usr/bin/pgrep", "-f", f"127.0.0.1:{local_port}:127.0.0.1:{remote_port}"],
        capture_output=True,
        text=True,
    )
    pids = [int(x) for x in pg.stdout.strip().splitlines() if x.strip().isdigit()]
    pid = pids[-1] if pids else 0
    rec = {
        "pid": pid,
        "local_port": local_port,
        "remote_port": remote_port,
        "host": host,
        "route": route_info["route"],
        "created_at": time.time(),
    }

    def _mut(s: Dict[str, Any]) -> None:
        tunnels = [t for t in s.get("activeTunnels", []) if is_pid_alive(int(t.get("pid", 0)))]
        tunnels.append(rec)
        s["activeTunnels"] = tunnels

    update_state(_mut)
    touch_activity()
    return rec


def list_tunnels() -> List[Dict[str, Any]]:
    state = load_state()
    alive = [t for t in state.get("activeTunnels", []) if is_pid_alive(int(t.get("pid", 0)))]
    if len(alive) != len(state.get("activeTunnels", [])):
        update_state(lambda s: s.__setitem__("activeTunnels", alive))
    return alive


def close_all_tunnels() -> int:
    tunnels = list_tunnels()
    closed = 0
    for t in tunnels:
        pid = int(t.get("pid", 0))
        if pid > 0:
            try:
                os.kill(pid, 15)
                closed += 1
            except OSError:
                pass
    update_state(lambda s: s.__setitem__("activeTunnels", []))
    return closed


def get_mac_metrics() -> Dict[str, Any]:
    mem_bytes = int(subprocess.check_output(["/usr/sbin/sysctl", "-n", "hw.memsize"]).strip())
    total_gb = round(mem_bytes / (1024 ** 3), 2)

    vm_out = subprocess.check_output(["/usr/bin/vm_stat"], text=True)
    m_ps = re.search(r"page size of (\d+) bytes", vm_out)
    page_size = int(m_ps.group(1)) if m_ps else 16384
    pages: Dict[str, int] = {}
    for line in vm_out.splitlines():
        if ":" in line:
            k, v = line.split(":", 1)
            v = v.strip().rstrip(".")
            if v.isdigit():
                pages[k.strip()] = int(v)

    active = pages.get("Pages active", 0)
    wired = pages.get("Pages wired down", 0)
    compressed = pages.get("Pages occupied by compressor", 0)
    used_bytes = (active + wired + compressed) * page_size
    used_gb = round(used_bytes / (1024 ** 3), 2)
    free_gb = round(max(0.0, total_gb - used_gb), 2)

    swap_out = subprocess.check_output(["/usr/sbin/sysctl", "-n", "vm.swapusage"], text=True)
    m_swap = re.search(r"used\s*=\s*([0-9.]+)([MG])", swap_out)
    swap_mb = 0.0
    if m_swap:
        val = float(m_swap.group(1))
        swap_mb = val * 1024.0 if m_swap.group(2) == "G" else val

    mp_res = subprocess.run(["/usr/bin/memory_pressure", "-Q"], capture_output=True, text=True)
    m_free_pct = re.search(r"System-wide memory free percentage:\s*(\d+)%", mp_res.stdout)
    free_pct = int(m_free_pct.group(1)) if m_free_pct else int(round((free_gb / max(total_gb, 0.1)) * 100))

    if free_pct < 25 or swap_mb >= 1024:
        pressure = "high"
    elif free_pct < 45 or swap_mb >= 256:
        pressure = "medium"
    else:
        pressure = "low"

    return {
        "total_gb": total_gb,
        "used_gb": used_gb,
        "free_gb": free_gb,
        "free_percent": free_pct,
        "swap_used_mb": round(swap_mb, 1),
        "pressure_level": pressure,
        "should_offload_medium": pressure != "low",
    }


def get_windows_metrics(host: str) -> Dict[str, Any]:
    ps = r"""
$cs = Get-CimInstance Win32_ComputerSystem
$os = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$totalGb = [math]::Round($cs.TotalPhysicalMemory / 1GB, 2)
$freeGb = [math]::Round(($os.FreePhysicalMemory * 1KB) / 1GB, 2)
$usedGb = [math]::Round($totalGb - $freeGb, 2)
$drives = @{}
foreach ($d in @('C','D','E')) {
  $drv = Get-PSDrive -Name $d -ErrorAction SilentlyContinue
  if ($drv) { $drives[$d] = [math]::Round($drv.Free / 1GB, 1) }
}
$wslList = (& wsl -l -v 2>&1 | Out-String)
$wslRunning = $wslList -match 'Ubuntu-24\.04\s+Running'
$obj = @{
  cpu_name = $cpu.Name
  cpu_load_percent = [int]($cpu.LoadPercentage)
  cores = [int]$cpu.NumberOfCores
  threads = [int]$cpu.NumberOfLogicalProcessors
  ram_total_gb = $totalGb
  ram_used_gb = $usedGb
  ram_free_gb = $freeGb
  drives_free_gb = $drives
  wsl_distro = 'Ubuntu-24.04'
  wsl_running = [bool]$wslRunning
  captured_epoch = [int][DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
}
$obj | ConvertTo-Json -Compress
"""
    res = ssh_exec_framed(host, "windows", ps, timeout=20)
    if res["exit_code"] != 0:
        raise RuntimeError(f"Windows telemetry failed: {res['stderr'] or res['stdout']}")
    data = json.loads(res["stdout"].strip().splitlines()[-1])
    update_state(lambda s: s.__setitem__("lastWindowsMetrics", data))
    return data


def get_integrations_status() -> Dict[str, Any]:
    ssh_key_ok = os.path.exists(SSH_KEY_DEFAULT)
    codex_ok = False
    if os.path.exists(CODEX_CONFIG_PATH):
        try:
            with open(CODEX_CONFIG_PATH, "r", encoding="utf-8") as fh:
                codex_ok = "mcp_servers.easytierlink_bridge" in fh.read()
        except OSError:
            pass
    agy_ok = False
    if os.path.exists(AGY_MCP_CONFIG_PATH):
        try:
            with open(AGY_MCP_CONFIG_PATH, "r", encoding="utf-8") as fh:
                cfg = json.load(fh)
            agy_ok = "easytierlink_bridge" in cfg.get("mcpServers", {})
        except Exception:
            pass
    return {
        "ssh_key_ready": ssh_key_ok,
        "helper_installed": is_helper_installed(),
        "codex_mcp_registered": codex_ok,
        "antigravity_mcp_registered": agy_ok,
    }


def _has_active_et_ssh() -> bool:
    state = load_state()
    et_host = state.get("easytierHost", "10.144.144.1")
    res = subprocess.run(["/bin/ps", "-eo", "comm=,args="], capture_output=True, text=True)
    if res.returncode != 0:
        return False
    for line in res.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) < 2:
            continue
        comm, full_args = parts[0], parts[1]
        if os.path.basename(comm) != "ssh":
            continue
        if (et_host and et_host in full_args) or "cm-etlink" in full_args or "cm-win-bridge" in full_args or "win-bridge" in full_args:
            return True
    return False


def check_idle_disconnect() -> Dict[str, Any]:
    state = load_state()
    if not state.get("autoDisconnectEnabled", True):
        return {"disconnected": False, "reason": "auto_disconnect_disabled"}
    if not state.get("startedByBridge", False):
        return {"disconnected": False, "reason": "not_started_by_bridge"}
    if not is_easytier_running():
        update_state(lambda s: s.__setitem__("startedByBridge", False))
        return {"disconnected": False, "reason": "not_running"}
    if state.get("activeJobs"):
        return {"disconnected": False, "reason": "active_jobs_present"}
    if list_tunnels():
        return {"disconnected": False, "reason": "active_tunnels_present"}
    if is_moonlight_running():
        return {"disconnected": False, "reason": "moonlight_running"}
    if _has_active_et_ssh():
        return {"disconnected": False, "reason": "active_ssh_session"}

    idle_sec = time.time() - float(state.get("lastActivityEpoch", 0.0))
    threshold_sec = int(state.get("idleDisconnectMinutes", 15)) * 60
    if idle_sec < threshold_sec:
        return {
            "disconnected": False,
            "reason": "within_idle_window",
            "idle_seconds": int(idle_sec),
            "threshold_seconds": threshold_sec,
        }

    res = subprocess.run(["/usr/bin/sudo", "-n", HELPER_PATH, "stop"], capture_output=True, text=True)
    if res.returncode == 0 and not is_easytier_running():
        update_state(lambda s: (s.__setitem__("startedByBridge", False), s.__setitem__("lastRoute", "offline")))
        return {"disconnected": True, "idle_seconds": int(idle_sec)}
    if res.returncode != 0:
        return {"disconnected": False, "reason": f"helper_stop_failed: {res.stderr.strip()}"}
    return {"disconnected": False, "reason": "easytier_still_running_after_stop"}


def full_status(include_windows: bool = True, ensure_connect: bool = False) -> Dict[str, Any]:
    mac = get_mac_metrics()
    state = load_state()
    if include_windows or ensure_connect:
        route_info = resolve_route(ensure_connect=ensure_connect)
    else:
        et_running = is_easytier_running()
        cached_route = state.get("lastRoute", "offline")
        if cached_route == "easytier" and not et_running:
            cached_route = "offline"
        elif cached_route == "offline" and et_running:
            cached_route = "easytier"
        host = state.get("lanHost") if cached_route == "lan" else (state.get("easytierHost") if cached_route == "easytier" else None)
        route_info = {
            "route": cached_route,
            "host": host,
            "port": int(state.get("sshPort", 22)),
            "rtt_ms": None,
            "auto_started": False,
        }
    win = None
    win_error = None
    if include_windows and route_info.get("host"):
        try:
            win = get_windows_metrics(route_info["host"])
        except Exception as exc:
            win_error = str(exc)

    state = load_state()
    tunnels = list_tunnels()
    return {
        "route": route_info,
        "mac": mac,
        "windows": win or state.get("lastWindowsMetrics"),
        "windows_live": win is not None,
        "windows_error": win_error,
        "easytier_running": is_easytier_running(),
        "integrations": get_integrations_status(),
        "settings": {
            "default_target": state.get("defaultTarget", "wsl"),
            "auto_connect_enabled": state.get("autoConnectEnabled", True),
            "auto_disconnect_enabled": state.get("autoDisconnectEnabled", True),
            "idle_disconnect_minutes": state.get("idleDisconnectMinutes", 15),
            "started_by_bridge": state.get("startedByBridge", False),
            "last_activity_epoch": state.get("lastActivityEpoch", 0),
        },
        "active_jobs": state.get("activeJobs", []),
        "recent_jobs": state.get("recentJobs", [])[:5],
        "active_tunnels": tunnels,
    }


def cmd_proxy() -> int:
    info = resolve_route(ensure_connect=True, max_wait_sec=18.0)
    host = info.get("host")
    if not host:
        sys.stderr.write("etlink: Windows 不可达（局域网与 EasyTier 均未连通，请检查是否已启用免密组件或对端是否在线）\n")
        return 1
    os.execvp("/usr/bin/nc", ["/usr/bin/nc", host, str(info["port"])])
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(prog="etlink", description="EasyTierLink Mac <-> Windows Compute Bridge")
    sub = parser.add_subparsers(dest="subcmd")

    sub.add_parser("proxy", help="SSH ProxyCommand helper (auto LAN / EasyTier P2P)")

    p_stat = sub.add_parser("status", help="Inspect route and dual-host telemetry")
    p_stat.add_argument("--json", action="store_true", dest="as_json")
    p_stat.add_argument("--local-only", action="store_true")
    p_stat.add_argument("--ensure-connect", action="store_true")

    sub.add_parser("connect", help="Ensure LAN or EasyTier P2P route is ready")
    p_disc = sub.add_parser("disconnect", help="Stop EasyTier if started by bridge (or --force)")
    p_disc.add_argument("--force", action="store_true")
    sub.add_parser("check-idle", help="Disconnect EasyTier if idle threshold exceeded")
    sub.add_parser("mark-manual", help="Mark EasyTier as manually started so idle reaper skips it")
    sub.add_parser("tunnel-close-all", help="Close all tracked SSH port tunnels")

    p_cfg = sub.add_parser("config", help="Update bridge configuration")
    p_cfg.add_argument("--auto-connect", choices=["true", "false"])
    p_cfg.add_argument("--auto-disconnect", choices=["true", "false"])
    p_cfg.add_argument("--idle-minutes", type=int)
    p_cfg.add_argument("--lan-host")
    p_cfg.add_argument("--easytier-host")
    p_cfg.add_argument("--ssh-user")

    p_exec = sub.add_parser("exec", help="Execute command on Windows/WSL2")
    p_exec.add_argument("--target", choices=["wsl", "windows"], default="wsl")
    p_exec.add_argument("--project")
    p_exec.add_argument("--cwd")
    p_exec.add_argument("--timeout", type=int, default=300)
    p_exec.add_argument("--bg", action="store_true")
    p_exec.add_argument("cmd", nargs=argparse.REMAINDER)

    p_push = sub.add_parser("push", help="Incremental sync Mac dir to Windows/WSL2")
    p_push.add_argument("local_dir")
    p_push.add_argument("project")
    p_push.add_argument("--target", choices=["wsl", "windows"], default="wsl")

    p_pull = sub.add_parser("pull", help="Pull files/dirs back from Windows/WSL2")
    p_pull.add_argument("project")
    p_pull.add_argument("local_dir")
    p_pull.add_argument("--target", choices=["wsl", "windows"], default="wsl")
    p_pull.add_argument("subpaths", nargs="+")

    args = parser.parse_args(argv)
    if not args.subcmd:
        parser.print_help()
        return 0

    if args.subcmd == "proxy":
        return cmd_proxy()
    if args.subcmd == "status":
        out = full_status(include_windows=not args.local_only, ensure_connect=args.ensure_connect)
        if args.as_json:
            print(json.dumps(out, ensure_ascii=False, indent=2))
        else:
            r = out["route"]
            m = out["mac"]
            print(f"Route: {r['route']} host={r['host']} rtt={r['rtt_ms']}ms")
            print(f"Mac: used={m['used_gb']}/{m['total_gb']}GB free={m['free_gb']}GB swap={m['swap_used_mb']}MB pressure={m['pressure_level']}")
            if out["windows"]:
                w = out["windows"]
                print(f"Win: RAM {w['ram_used_gb']}/{w['ram_total_gb']}GB (free {w['ram_free_gb']}GB) CPU={w['cpu_load_percent']}% WSL={w['wsl_running']}")
        return 0
    if args.subcmd == "connect":
        print(json.dumps(resolve_route(ensure_connect=True), ensure_ascii=False, indent=2))
        return 0
    if args.subcmd == "disconnect":
        if args.force and is_helper_installed():
            subprocess.run(["/usr/bin/sudo", "-n", HELPER_PATH, "stop"], check=False)
            update_state(lambda s: (s.__setitem__("startedByBridge", False), s.__setitem__("lastRoute", "offline")))
            print(json.dumps({"disconnected": True, "forced": True}))
        else:
            update_state(lambda s: s.__setitem__("lastActivityEpoch", 0.0))
            print(json.dumps(check_idle_disconnect()))
        return 0
    if args.subcmd == "check-idle":
        print(json.dumps(check_idle_disconnect(), ensure_ascii=False))
        return 0
    if args.subcmd == "mark-manual":
        update_state(lambda s: s.__setitem__("startedByBridge", False))
        print(json.dumps({"started_by_bridge": False}))
        return 0
    if args.subcmd == "tunnel-close-all":
        print(json.dumps({"closed": close_all_tunnels()}))
        return 0
    if args.subcmd == "config":
        def _mut(s: Dict[str, Any]) -> None:
            if args.auto_connect is not None:
                s["autoConnectEnabled"] = args.auto_connect == "true"
            if args.auto_disconnect is not None:
                s["autoDisconnectEnabled"] = args.auto_disconnect == "true"
            if args.idle_minutes is not None:
                s["idleDisconnectMinutes"] = max(1, min(args.idle_minutes, 240))
            if args.lan_host is not None:
                s["lanHost"] = args.lan_host.strip()
            if args.easytier_host is not None:
                s["easytierHost"] = args.easytier_host.strip()
            if args.ssh_user is not None:
                s["sshUser"] = args.ssh_user.strip()
        updated = update_state(_mut)
        print(json.dumps(updated, ensure_ascii=False, indent=2))
        return 0
    if args.subcmd == "exec":
        cmd_parts = list(args.cmd)
        if cmd_parts and cmd_parts[0] == "--":
            cmd_parts = cmd_parts[1:]
        command = " ".join(cmd_parts).strip()
        if not command:
            raise ValueError("Missing command after exec")
        res = exec_remote(command, project=args.project, target=args.target, cwd=args.cwd, timeout_sec=args.timeout, background=args.bg)
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return int(res.get("exit_code", 0) or 0)
    if args.subcmd == "push":
        res = sync_push(args.local_dir, args.project, target=args.target)
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0
    if args.subcmd == "pull":
        res = sync_pull(args.project, args.subpaths, args.local_dir, target=args.target)
        print(json.dumps(res, ensure_ascii=False, indent=2))
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
