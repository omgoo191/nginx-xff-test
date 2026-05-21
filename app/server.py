#!/usr/bin/env python3
"""
Тестовое приложение — показывает X-Forwarded-For и REMOTE_ADDR.
Порт 8000.
"""
import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class HeaderEchoHandler(BaseHTTPRequestHandler):

    def do_GET(self):
        xff    = self.headers.get("X-Forwarded-For", "")
        remote = self.client_address[0]

        # Полная цепочка: XFF (все промежуточные) + REMOTE_ADDR (последний nginx)
        if xff:
            full_chain = [ip.strip() for ip in xff.split(",")]
        else:
            full_chain = []
        full_chain.append(remote)

        payload = {
            "REMOTE_ADDR"        : remote,          # прямой отправитель (последний nginx)
            "X-Forwarded-For"    : xff or "(не задан)",
            "full_chain"         : " → ".join(full_chain),
            "chain_length"       : len(full_chain),
            "all_headers"        : dict(self.headers),
        }

        body = json.dumps(payload, indent=2, ensure_ascii=False).encode("utf-8")

        self.send_response(200)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt, *args):   # noqa: suppress default access log
        print(f"[app] {self.client_address[0]}:{self.client_address[1]} {args[0]}")


if __name__ == "__main__":
    server = HTTPServer(("0.0.0.0", 8000), HeaderEchoHandler)
    print("[app] Listening on :8000")
    server.serve_forever()
