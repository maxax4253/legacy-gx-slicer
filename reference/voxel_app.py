#!/usr/bin/env python3
"""Voxel Send: a small local app for a Monoprice Voxel. Run: python3 voxel_app.py"""
import json, re, socket, struct, threading, webbrowser, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

PRINTER_PORT, APP_PORT, CHUNK = 8899, 8765, 4096
lock = threading.Lock()          # the printer handles one conversation at a time
progress = {"percent": 0}

class Printer:
    def __init__(self, ip):
        self.ip = ip
    def __enter__(self):
        try:
            self.s = socket.create_connection((self.ip, PRINTER_PORT), timeout=8)
        except OSError as e:
            raise RuntimeError(f"Can't reach {self.ip}:{PRINTER_PORT} ({e})")
        self.s.settimeout(30)
        try:
            self.cmd("M601 S1")
        except Exception:
            self.s.close()
            raise
        return self
    def __exit__(self, *exc):
        try:
            self.cmd("M602")
        except Exception:
            pass
        self.s.close()
    def cmd(self, text):
        self.s.sendall(f"~{text}\r\n".encode())
        reply = b""
        while not re.search(rb"(^|\n)ok\r?\n", reply):
            part = self.s.recv(1024)
            if not part:
                break
            reply += part
        out = reply.decode(errors="replace").strip()
        if not re.search(r"(^|\n)ok$", out) or re.search("error|failed", out, re.I):
            raise RuntimeError(f"Printer refused {text.split()[0]}: {out or 'no reply'}")
        return out
    def upload(self, name, data):
        self.cmd(f"M28 {len(data)} 0:/user/{name}")
        for n, i in enumerate(range(0, len(data), CHUNK)):
            block = data[i:i + CHUNK]
            head = b"\x5a\x5a\xa5\xa5" + struct.pack(">III", n, len(block), zlib.crc32(block))
            self.s.sendall(head + block.ljust(CHUNK, b"\0"))
            reply = self.s.recv(1024)
            if not reply or b"error" in reply.lower():
                raise RuntimeError(f"Upload failed at block {n}")
            progress["percent"] = min(i + CHUNK, len(data)) * 100 // len(data)
        self.cmd("M29")

PAGE = """<!doctype html><meta charset=utf-8><title>Voxel Send</title>
<style>:root{color-scheme:light dark}body{font:16px -apple-system,sans-serif;max-width:480px;margin:40px auto;padding:0 16px}
input,button{font:inherit;padding:8px 12px;margin:4px 4px 4px 0}pre{white-space:pre-wrap;border:1px solid #8886;border-radius:8px;padding:12px}
progress{width:100%}</style>
<h2>Voxel Send</h2>
<p>Printer IP <input id=ip value="10.10.100.254"></p>
<p><button onclick="act('status')">Check printer</button></p>
<p><input type=file id=file accept=".gx,.g"><br>
<button onclick="send(0)">Upload only</button><button onclick="send(1)">Upload and print</button></p>
<progress id=bar max=100 value=0></progress>
<p><button onclick="act('pause')">Pause</button><button onclick="act('resume')">Resume</button><button onclick="if(confirm('Cancel the print?'))act('cancel')">Cancel print</button></p>
<pre id=out>Ready.</pre>
<script>
const $=id=>document.getElementById(id);
$('ip').value=localStorage.ip||$('ip').value;
async function call(path,body){
  localStorage.ip=$('ip').value;
  const r=await fetch(path,{method:'POST',headers:{'X-Voxel':'1'},body});
  return r.json();
}
async function act(a){$('out').textContent='Working...';
  try{$('out').textContent=(await call('/'+a+'?ip='+encodeURIComponent($('ip').value))).message}
  catch(e){$('out').textContent='App is not running. Start it again in Terminal.'}}
async function send(go){
  const f=$('file').files[0];
  if(!f){$('out').textContent='Choose a .gx file first.';return}
  if(go&&!confirm('Is the bed clear? Printing starts right away.'))return;
  $('out').textContent='Uploading...';$('bar').value=0;
  const t=setInterval(async()=>$('bar').value=(await call('/progress')).percent,500);
  try{$('out').textContent=(await call('/send?ip='+encodeURIComponent($('ip').value)+'&start='+go+'&name='+encodeURIComponent(f.name),f)).message}
  catch(e){$('out').textContent='Upload was interrupted.'}
  clearInterval(t);$('bar').value=(await call('/progress')).percent;
}
</script>"""

def run(action, q, body):
    ip = q.get("ip", "").strip()
    if not re.fullmatch(r"\d{1,3}(\.\d{1,3}){3}", ip):
        raise RuntimeError("Enter the printer's IP address, like 10.10.100.254")
    if action == "send":
        name = re.sub(r"[^A-Za-z0-9._-]", "_", q.get("name", ""))
        if not name.lower().endswith((".gx", ".g")) or not body:
            raise RuntimeError("Choose a sliced .gx file, not an STL.")
    elif action not in ("status", "pause", "resume", "cancel"):
        raise RuntimeError("Unknown action")
    if not lock.acquire(blocking=False):
        raise RuntimeError("Busy talking to the printer. Try again in a moment.")
    try:
        with Printer(ip) as p:
            if action == "status":
                return "\n\n".join(p.cmd(c) for c in ("M119", "M105", "M27"))
            if action == "send":
                progress["percent"] = 0
                p.upload(name, body)
                if q.get("start") == "1":
                    p.cmd(f"M23 0:/user/{name}")
                    return f"Sent {name} and told the printer to start. Watch the first layer."
                return f"Uploaded {name}."
            p.cmd({"pause": "M25", "resume": "M24", "cancel": "M26"}[action])
            return f"Sent {action}."
    finally:
        lock.release()

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass
    def reply(self, code, kind, data):
        self.send_response(code)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def local(self):
        return self.headers.get("Host") in (f"127.0.0.1:{APP_PORT}", f"localhost:{APP_PORT}")
    def do_GET(self):
        if not self.local() or self.path != "/":
            return self.reply(404, "text/plain", b"Not found")
        self.reply(200, "text/html; charset=utf-8", PAGE.encode())
    def do_POST(self):
        size = int(self.headers.get("Content-Length") or 0)
        # only this app's own page may control the printer
        if not self.local() or self.headers.get("X-Voxel") != "1" or size > 200_000_000:
            return self.reply(403, "text/plain", b"Refused")
        body = self.rfile.read(size)
        url = urlparse(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/progress":
            out = progress
        else:
            try:
                out = {"message": run(url.path[1:], q, body)}
            except (RuntimeError, OSError) as e:
                out = {"message": str(e)}
        self.reply(200, "application/json", json.dumps(out).encode())

if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", APP_PORT), Handler)
    print(f"Voxel Send is running at http://127.0.0.1:{APP_PORT}  (Ctrl+C to quit)")
    threading.Timer(0.5, webbrowser.open, [f"http://127.0.0.1:{APP_PORT}"]).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
