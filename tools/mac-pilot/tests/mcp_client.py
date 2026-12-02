"""Minimal MCP stdio client used for mac-pilot acceptance tests."""
import json, subprocess, sys, base64, os, time

class MCP:
    def __init__(self, cmd):
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=sys.stderr, text=True, bufsize=1)
        self.n = 0
        r = self.req("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "acceptance", "version": "1"}})
        self.server = r["serverInfo"]
        self.note("notifications/initialized")
    def note(self, m, params=None):
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "method": m, "params": params or {}}) + "\n"); self.p.stdin.flush()
    def req(self, m, params=None):
        self.n += 1
        self.p.stdin.write(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": m, "params": params or {}}) + "\n"); self.p.stdin.flush()
        while True:
            line = self.p.stdout.readline()
            if not line: raise RuntimeError("server closed")
            msg = json.loads(line)
            if msg.get("id") == self.n:
                if "error" in msg: raise RuntimeError(msg["error"])
                return msg["result"]
    def call(self, tool, **args):
        t = time.time()
        r = self.req("tools/call", {"name": tool, "arguments": args})
        text = r["content"][0]["text"]
        head, _, rest = text.partition("\n")
        j = json.loads(head)
        j["_lines"] = rest.split("\n") if rest else []
        j["_images"] = [c for c in r["content"] if c["type"] == "image"]
        j["_isError"] = r.get("isError")
        j["_wall"] = round(time.time() - t, 2)
        return j
    def close(self):
        self.p.stdin.close(); self.p.wait(5)
