"""Backend step check: GET /api/message must return {"message": "ready"}."""
import json
import os
import sys
import threading
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app  # noqa: E402

server = app.serve(0)
threading.Thread(target=server.serve_forever, daemon=True).start()
try:
    with urllib.request.urlopen(f"http://127.0.0.1:{server.server_address[1]}/api/message", timeout=5) as r:
        payload = json.loads(r.read())
except Exception as exc:  # noqa: BLE001
    print(f"GET /api/message failed: {exc}")
    sys.exit(1)
finally:
    server.shutdown()
if payload != {"message": "ready"}:
    print(f"GET /api/message returned {payload!r}, expected {{'message': 'ready'}}")
    sys.exit(1)
print("GET /api/message -> ready")
