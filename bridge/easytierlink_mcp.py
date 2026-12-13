#!/usr/bin/python3
"""Zero-dependency MCP stdio server for EasyTierLink Mac <-> Windows Compute Bridge.

Compatible with macOS system Python 3.9+ using stdlib only.
"""
from __future__ import annotations

import json
import os
import sys
import traceback
from typing import Any, Dict, List, Optional

BRIDGE_DIR = os.path.dirname(os.path.abspath(__file__))
if BRIDGE_DIR not in sys.path:
    sys.path.insert(0, BRIDGE_DIR)

import etlink  # noqa: E402

SERVER_INFO = {
    "name": "easytierlink-bridge",
    "version": "2.0.0",
}

TOOLS: List[Dict[str, Any]] = [
    {
        "name": "bridge_status",
        "description": (
            "Inspect Mac (16GB) memory pressure, Windows (12600KF, 32GB, WSL2 Ubuntu-24.04) load, "
            "current SSH route (lan / easytier / offline), active jobs, and offload recommendation. "
            "Always call this before deciding whether to keep a task on Mac or offload to Windows."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "include_windows": {
                    "type": "boolean",
                    "description": "Whether to query live Windows & WSL2 CPU/RAM telemetry (default true).",
                    "default": True,
                }
            },
        },
    },
    {
        "name": "bridge_connect",
        "description": (
            "Ensure Mac <-> Windows connectivity: uses direct LAN if on the same network, "
            "otherwise automatically starts EasyTier P2P via the passwordless helper."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {},
        },
    },
    {
        "name": "bridge_sync_push",
        "description": (
            "Incrementally push a local Mac project directory to an isolated remote workspace on Windows "
            "(WSL2 /root/remote-work/<project> by default, or E:\\RemoteWork\\<project> for target='windows'). "
            "Automatically skips .git, node_modules, .venv, target, build, dist, etc."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "local_dir": {"type": "string", "description": "Absolute path to local Mac project directory."},
                "project": {"type": "string", "description": "Remote workspace folder name (A-Za-z0-9._-)."},
                "target": {
                    "type": "string",
                    "enum": ["wsl", "windows"],
                    "default": "wsl",
                    "description": "Execution environment: 'wsl' (default Ubuntu-24.04) or 'windows' (PowerShell).",
                },
                "excludes": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "Extra directory/file names or *.ext patterns to skip.",
                },
                "clean_deleted": {
                    "type": "boolean",
                    "default": True,
                    "description": "Delete files remotely that were removed locally since last push.",
                },
            },
            "required": ["local_dir", "project"],
        },
    },
    {
        "name": "bridge_exec",
        "description": (
            "Execute a build, test, Docker, or compute command on Windows (WSL2 Ubuntu-24.04 by default, "
            "or native Windows PowerShell for GPU/.NET/Windows-native tasks). Automatically routes via LAN or "
            "auto-starts EasyTier P2P. Supports background=true for long-running jobs."
        ),
        "inputSchema": {
            "type": "object",
            "properties": {
                "command": {"type": "string", "description": "Shell command (wsl) or PowerShell script (windows)."},
                "project": {"type": "string", "description": "Optional synced project name to use as working directory."},
                "target": {
                    "type": "string",
                    "enum": ["wsl", "windows"],
                    "default": "wsl",
                    "description": "Execution environment ('wsl' default, or 'windows').",
                },
                "cwd": {"type": "string", "description": "Optional explicit remote working directory override."},
                "timeout_sec": {"type": "integer", "default": 300, "description": "Timeout for foreground execution."},
                "background": {"type": "boolean", "default": False, "description": "Run detached and return job_id."},
            },
            "required": ["command"],
        },
    },
    {
        "name": "bridge_job_status",
        "description": "Check status, exit code, and log tail for a background job started with bridge_exec.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "job_id": {"type": "string", "description": "Job ID returned by bridge_exec(background=true)."},
                "tail_lines": {"type": "integer", "default": 80, "description": "Number of log lines to return."},
            },
            "required": ["job_id"],
        },
    },
    {
        "name": "bridge_sync_pull",
        "description": "Pull build artifacts, test reports, or generated files back from the remote project workspace to Mac.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "project": {"type": "string", "description": "Remote workspace folder name."},
                "remote_subpaths": {
                    "type": "array",
                    "items": {"type": "string"},
                    "description": "Relative paths inside the remote workspace to pull back (e.g. ['dist', 'report.json']).",
                },
                "local_dir": {"type": "string", "description": "Local destination directory on Mac."},
                "target": {
                    "type": "string",
                    "enum": ["wsl", "windows"],
                    "default": "wsl",
                },
            },
            "required": ["project", "remote_subpaths", "local_dir"],
        },
    },
    {
        "name": "bridge_tunnel",
        "description": "Manage SSH port forwarding tunnels from Windows services (dev server, DB, API) to Mac localhost.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "action": {
                    "type": "string",
                    "enum": ["open", "list", "close_all"],
                    "description": "Tunnel action.",
                },
                "remote_port": {"type": "integer", "description": "Port on Windows/WSL2 (required for action='open')."},
                "local_port": {"type": "integer", "description": "Port on Mac 127.0.0.1 (required for action='open')."},
            },
            "required": ["action"],
        },
    },
]


def _text_result(payload: Any, is_error: bool = False) -> Dict[str, Any]:
    text = payload if isinstance(payload, str) else json.dumps(payload, ensure_ascii=False, indent=2)
    return {
        "content": [{"type": "text", "text": text}],
        "isError": is_error,
    }


def handle_tool_call(name: str, args: Dict[str, Any]) -> Dict[str, Any]:
    if name == "bridge_status":
        include_win = bool(args.get("include_windows", True))
        return _text_result(etlink.full_status(include_windows=include_win, ensure_connect=False))

    if name == "bridge_connect":
        route = etlink.resolve_route(ensure_connect=True, max_wait_sec=18.0)
        if not route.get("host"):
            return _text_result(
                {
                    "connected": False,
                    "route": route,
                    "error": "Windows 不可达（局域网与 EasyTier 均未连通）",
                },
                is_error=True,
            )
        return _text_result({"connected": True, "route": route})

    if name == "bridge_sync_push":
        res = etlink.sync_push(
            local_dir=str(args["local_dir"]),
            project=str(args["project"]),
            target=str(args.get("target", "wsl")),
            excludes=args.get("excludes"),
            clean_deleted=bool(args.get("clean_deleted", True)),
        )
        return _text_result(res)

    if name == "bridge_exec":
        res = etlink.exec_remote(
            command=str(args["command"]),
            project=args.get("project"),
            target=str(args.get("target", "wsl")),
            cwd=args.get("cwd"),
            timeout_sec=int(args.get("timeout_sec", 300)),
            background=bool(args.get("background", False)),
        )
        is_err = (not args.get("background", False)) and int(res.get("exit_code", 0)) != 0
        return _text_result(res, is_error=is_err)

    if name == "bridge_job_status":
        res = etlink.get_job_status(
            job_id=str(args["job_id"]),
            tail_lines=int(args.get("tail_lines", 80)),
        )
        return _text_result(res)

    if name == "bridge_sync_pull":
        res = etlink.sync_pull(
            project=str(args["project"]),
            remote_subpaths=[str(p) for p in args["remote_subpaths"]],
            local_dir=str(args["local_dir"]),
            target=str(args.get("target", "wsl")),
        )
        return _text_result(res)

    if name == "bridge_tunnel":
        action = str(args["action"])
        if action == "list":
            return _text_result({"tunnels": etlink.list_tunnels()})
        if action == "close_all":
            return _text_result({"closed": etlink.close_all_tunnels()})
        if action == "open":
            if "remote_port" not in args or "local_port" not in args:
                return _text_result("remote_port and local_port are required for action='open'", is_error=True)
            rec = etlink.open_tunnel(int(args["remote_port"]), int(args["local_port"]))
            return _text_result(rec)
        return _text_result(f"Unsupported tunnel action: {action}", is_error=True)

    return _text_result(f"Unknown tool: {name}", is_error=True)


def write_message(msg: Dict[str, Any]) -> None:
    line = json.dumps(msg, ensure_ascii=False, separators=(",", ":"))
    sys.stdout.write(line + "\n")
    sys.stdout.flush()


def handle_request(req: Dict[str, Any]) -> Optional[Dict[str, Any]]:
    req_id = req.get("id")
    method = req.get("method")
    params = req.get("params") or {}

    # Notifications have no id
    if req_id is None:
        return None

    if method == "initialize":
        client_ver = params.get("protocolVersion")
        proto = client_ver if isinstance(client_ver, str) and client_ver else "2024-11-05"
        return {
            "jsonrpc": "2.0",
            "id": req_id,
            "result": {
                "protocolVersion": proto,
                "capabilities": {
                    "tools": {"listChanged": False},
                },
                "serverInfo": SERVER_INFO,
            },
        }

    if method == "ping":
        return {"jsonrpc": "2.0", "id": req_id, "result": {}}

    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}}

    if method == "tools/call":
        tool_name = params.get("name", "")
        arguments = params.get("arguments") or {}
        try:
            result = handle_tool_call(tool_name, arguments)
        except Exception as exc:
            sys.stderr.write(traceback.format_exc() + "\n")
            result = _text_result(f"Tool error ({tool_name}): {exc}", is_error=True)
        return {"jsonrpc": "2.0", "id": req_id, "result": result}

    return {
        "jsonrpc": "2.0",
        "id": req_id,
        "error": {"code": -32601, "message": f"Method not found: {method}"},
    }


def read_messages() -> Any:
    """Support both newline-delimited JSON and Content-Length framed JSON-RPC."""
    while True:
        line = sys.stdin.readline()
        if not line:
            return
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.lower().startswith("content-length:"):
            try:
                length = int(stripped.split(":", 1)[1].strip())
            except ValueError:
                continue
            while True:
                hdr = sys.stdin.readline()
                if not hdr or hdr.strip() == "":
                    break
            body = sys.stdin.read(length)
            if body:
                yield body
        else:
            yield stripped


def main() -> int:
    for raw in read_messages():
        try:
            req = json.loads(raw)
        except json.JSONDecodeError as exc:
            sys.stderr.write(f"Invalid JSON input: {exc}\n")
            continue
        if not isinstance(req, dict):
            continue
        resp = handle_request(req)
        if resp is not None:
            write_message(resp)
    return 0


if __name__ == "__main__":
    sys.exit(main())
