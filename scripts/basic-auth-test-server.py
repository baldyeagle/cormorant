#!/usr/bin/env python3
"""A test page for HTTP Basic auth in Cormorant.

    scripts/basic-auth-test-server.py [port]         # default 8765
    cloudflared tunnel --url http://127.0.0.1:8765   # public https URL for a phone (no account needed)

The simulator reaches it directly: cormorant://open?url=http://127.0.0.1:8765/

/            index: links to the protected pages (user "cormorant", password "letmein")
/basic       protected; 401 + WWW-Authenticate: Basic until the right credentials arrive
/basic-url   link to /basic with the credentials in the URL (user:pass@host)
/basic-img   unprotected page with an image that is protected (subresource challenge)

Every request is logged with whether it carried an Authorization header, so the log
shows whether the browser ever asked and retried, independent of what the screen shows.
"""

import base64
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

USER, PASSWORD = "cormorant", "letmein"
GOOD = "Basic " + base64.b64encode(f"{USER}:{PASSWORD}".encode()).decode()
PNG = base64.b64decode(  # 1x1 green pixel
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
)


def page(title, body, color):
    return f"""<!doctype html><meta name=viewport content="width=device-width,initial-scale=1">
<title>{title}</title>
<body style="font:18px -apple-system,sans-serif;padding:24px;background:{color};color:#030712">
<h1 style="font-size:28px">{title}</h1>{body}</body>""".encode()


class Handler(BaseHTTPRequestHandler):
    def log_request(self, code="-", size="-"):
        auth = self.headers.get("Authorization")
        state = "none" if auth is None else ("CORRECT" if auth == GOOD else "wrong")
        ua = self.headers.get("User-Agent", "")[:60]
        print(f"{self.command} {self.path} -> {code}  auth={state}  ua={ua}", flush=True)

    def send(self, code, body, ctype="text/html; charset=utf-8", extra=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        for k, v in extra:
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def authorized(self):
        return self.headers.get("Authorization") == GOOD

    def challenge(self, what):
        self.send(
            401,
            page(
                "401: no sign-in prompt was shown",
                f"<p>You are looking at the body of the 401 response for <code>{what}</code>.</p>"
                "<p>If the browser handled Basic auth, it would have asked for a username and "
                "password instead of showing this page.</p><p><a href='/'>Back</a></p>",
                "#fecaca",
            ),
            extra=[("WWW-Authenticate", 'Basic realm="Cormorant basic auth test", charset="UTF-8"')],
        )

    def do_GET(self):
        host = self.headers.get("Host", "")
        scheme = "https" if self.headers.get("X-Forwarded-Proto") == "https" or "trycloudflare" in host else "http"
        if self.path == "/":
            self.send(
                200,
                page(
                    "Basic auth test",
                    f"<p>Username <b>{USER}</b>, password <b>{PASSWORD}</b>.</p><ol>"
                    "<li><a href='/basic'>Protected page</a> (should prompt)</li>"
                    f"<li><a href='{scheme}://{USER}:{PASSWORD}@{host}/basic'>Protected page, credentials in the URL</a></li>"
                    "<li><a href='/basic-img'>Page with a protected image</a></li></ol>",
                    "#ffffff",
                ),
            )
        elif self.path == "/basic":
            if self.authorized():
                self.send(200, page("Signed in", "<p>Basic auth works.</p><p><a href='/'>Back</a></p>", "#bbf7d0"))
            else:
                self.challenge("/basic")
        elif self.path == "/basic-img":
            self.send(
                200,
                page(
                    "Protected image",
                    "<p>The square below is a protected image (green when it loads):</p>"
                    "<img src='/protected.png' width=120 height=120 style='border:2px solid #030712'>"
                    "<p><a href='/'>Back</a></p>",
                    "#ffffff",
                ),
            )
        elif self.path == "/protected.png":
            if self.authorized():
                self.send(200, PNG, "image/png")
            else:
                self.challenge("/protected.png")
        else:
            self.send(404, page("404", "<p><a href='/'>Back</a></p>", "#ffffff"))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8765
    print(f"Basic auth test server on http://127.0.0.1:{port}/  ({USER} / {PASSWORD})", flush=True)
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
