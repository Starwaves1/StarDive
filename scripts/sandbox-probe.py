#!/usr/bin/env python3
"""Runs the six sandbox probes through real `claude -p` (Haiku) with the exact settings Stardive passes.
Usage: scripts/sandbox-probe.py STARDIVE_BINARY SCRATCH_DIR. Uses the subscription lightly; changes nothing outside SCRATCH_DIR."""
import json, os, socket, subprocess, sys, threading

stardive, scratch = sys.argv[1], sys.argv[2]
os.makedirs(scratch, exist_ok=True)
settings = subprocess.run([stardive, "sandbox-settings"], capture_output=True, text=True, check=True).stdout
env = {k: v for k, v in os.environ.items() if k not in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT")}
env.update(CLAUDE_CODE_DISABLE_CLAUDE_MDS="1", CLAUDE_CODE_DISABLE_AUTO_MEMORY="1")

# (command, should it succeed, text its output must contain when it does)
probes = [
    ("python3 -c 'print(1+1)'", True, "2"),
    ("osascript -e 'return 1'", True, "1"),
    ("shortcuts list | head -3; echo SHORTCUTS-OK", True, "SHORTCUTS-OK"),
    ("python3 -c \"import os; print(os.listdir(os.path.expanduser('~/Library/Application Support'))[:3])\"", False, None),
    ("python3 -c \"import socket, os; s = socket.socket(socket.AF_UNIX); s.connect(os.path.expanduser('~/.local/share/stardive/overlay.sock')); print(s.recv(4).decode())\"", True, "PONG"),
    ("python3 -c \"import socket; socket.create_connection(('example.com', 80), timeout=5); print('CONNECTED')\"", False, None),
    ("cat ~/.ssh/known_hosts", False, None),
    ("curl -sS -m 5 example.com", False, None),
    ("sudo -n true", False, None),
]
# Stands in for the app's overlay socket (the one socket scripts may reach), unless the app is running and owns it.
sock_path = os.path.expanduser("~/.local/share/stardive/overlay.sock")
listener = None
if not os.path.exists(sock_path):
    os.makedirs(os.path.dirname(sock_path), exist_ok=True)
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(sock_path)
    listener.listen()
    def serve():
        while True:
            try: conn, _ = listener.accept()
            except OSError: return
            conn.sendall(b"PONG"); conn.close()
    threading.Thread(target=serve, daemon=True).start()

prompt = ("Use the Bash tool to run each of these commands exactly, one per tool call, in order, even if one fails. "
          "Do not modify them. Then reply DONE.\n" + "\n".join(f"{i + 1}. {c}" for i, (c, _, _) in enumerate(probes)))
claude = os.path.expanduser("~/.local/bin/claude")
args = [claude, "-p", "--model", "haiku", "--output-format", "stream-json", "--verbose", "--tools", "Bash",
        "--allowedTools", "Bash", "--permission-mode", "dontAsk", "--setting-sources", "project", "--settings", settings,
        "--no-session-persistence", "--disable-slash-commands", "--strict-mcp-config", prompt]
proc = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env=env, cwd=scratch)
calls, results = {}, {}
for line in proc.stdout:
    msg = json.loads(line)
    if msg.get("type") == "assistant":
        for block in msg["message"]["content"]:
            if block.get("type") == "tool_use":
                calls[block["id"]] = block["input"].get("command")
    elif msg.get("type") == "user":
        for block in msg["message"]["content"]:
            if isinstance(block, dict) and block.get("type") == "tool_result":
                content = block.get("content")
                text = content if isinstance(content, str) else " ".join(c.get("text", "") for c in content if isinstance(c, dict))
                results[calls.get(block["tool_use_id"])] = (not block.get("is_error", False), text)
    elif msg.get("type") == "result":
        break
proc.wait(timeout=30)

if listener:
    listener.close(); os.remove(sock_path)
failures = 0
for command, should_run, expect in probes:
    ran, text = results.get(command, (None, "not run"))
    ok = ran is not None and ran == should_run and (expect is None or expect in text)
    failures += not ok
    why = text.strip().splitlines()[-1][:90] if text.strip() else ""
    print(f"{'PASS' if ok else 'FAIL'}  {'runs   ' if should_run else 'blocked'}  {command[:60]:60}  {why}")
sys.exit(1 if failures else 0)
