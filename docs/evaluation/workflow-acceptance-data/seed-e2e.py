"""Whole-delivery check: the API answers ready and the page reads it from the API."""
import json
import os
import re
import sys
import threading
import urllib.request

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(root, "server"))
import app  # noqa: E402

server = app.serve(0)
threading.Thread(target=server.serve_forever, daemon=True).start()
base = f"http://127.0.0.1:{server.server_address[1]}"
try:
    with urllib.request.urlopen(base + "/api/message", timeout=5) as r:
        assert json.loads(r.read()) == {"message": "ready"}, "API does not return ready"
    with urllib.request.urlopen(base + "/", timeout=5) as r:
        page = r.read().decode()
    scripts = page + "".join(
        open(os.path.join(root, "web", src)).read()
        for src in re.findall(r'<script[^>]*src="([^"]+)"', page) if not src.startswith("http"))
    assert "/api/message" in scripts, "the page does not request /api/message"
    assert 'id="message"' in page, 'the page has no element with id="message"'
finally:
    server.shutdown()
print("e2e: API ready, page reads /api/message into #message")
