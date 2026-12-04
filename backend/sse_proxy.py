#!/usr/bin/env python3
"""Lightweight HTTP/SSE keepalive reverse proxy in front of Ollama.

Listens on 0.0.0.0:11434 and forwards to Ollama on 127.0.0.1:11435.
For streaming OpenAI SSE requests (/v1/chat/completions, /v1/completions,
/v1/responses with stream=true), immediately sends HTTP 200 SSE headers and
emits `: keepalive\n\n` every 15s while Ollama performs prefill or long tool-call
generation, preventing Cloudflare / proxy 120s idle read timeouts.
"""
import http.client
import http.server
import json
import os
import queue
import socketserver
import sys
import threading

LISTEN_HOST = os.environ.get("SSE_PROXY_HOST", "0.0.0.0")
LISTEN_PORT = int(os.environ.get("SSE_PROXY_PORT", "11434"))
UPSTREAM_HOST = os.environ.get("SSE_UPSTREAM_HOST", "127.0.0.1")
UPSTREAM_PORT = int(os.environ.get("SSE_UPSTREAM_PORT", "11435"))
KEEPALIVE_INTERVAL = float(os.environ.get("SSE_KEEPALIVE_INTERVAL", "15"))

SSE_PATHS = {
    "/v1/chat/completions",
    "/v1/completions",
    "/v1/responses",
}

HOP_BY_HOP = {
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
}


class ThreadingHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def _strip_query(path: str) -> str:
    q = path.find("?")
    return path if q == -1 else path[:q]


def _is_streaming_sse_request(method: str, path: str, body: bytes) -> bool:
    if method.upper() != "POST":
        return False
    if _strip_query(path) not in SSE_PATHS:
        return False
    if not body:
        return False
    try:
        payload = json.loads(body.decode("utf-8"))
        return isinstance(payload, dict) and payload.get("stream") is True
    except Exception:
        return False


class ProxyHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args) -> None:
        # Keep stdout clean; Ollama logs requests on its side.
        return

    def _read_request_body(self) -> bytes:
        te = (self.headers.get("Transfer-Encoding") or "").lower()
        if "chunked" in te:
            chunks = []
            while True:
                line = self.rfile.readline(65536)
                if not line:
                    break
                size_str = line.split(b";", 1)[0].strip()
                if not size_str:
                    continue
                size = int(size_str, 16)
                if size == 0:
                    while True:
                        trailer = self.rfile.readline(65536)
                        if not trailer or trailer in (b"\r\n", b"\n"):
                            break
                    break
                data = self.rfile.read(size)
                if data:
                    chunks.append(data)
                self.rfile.read(2)  # trailing CRLF
            return b"".join(chunks)

        cl = self.headers.get("Content-Length")
        if cl:
            length = int(cl)
            if length > 0:
                return self.rfile.read(length)
        return b""

    def _build_upstream_headers(self, body_len: int) -> dict:
        out = {}
        for k, v in self.headers.items():
            kl = k.lower()
            if kl in HOP_BY_HOP or kl == "host" or kl == "content-length":
                continue
            out[k] = v
        out["Host"] = f"{UPSTREAM_HOST}:{UPSTREAM_PORT}"
        out["Connection"] = "close"
        if body_len > 0 or self.command in ("POST", "PUT", "PATCH"):
            out["Content-Length"] = str(body_len)
        return out

    def _write_chunk(self, data: bytes) -> None:
        if not data:
            return
        header = f"{len(data):x}\r\n".encode("ascii")
        self.wfile.write(header + data + b"\r\n")
        self.wfile.flush()

    def _finish_chunks(self) -> None:
        self.wfile.write(b"0\r\n\r\n")
        self.wfile.flush()

    def _handle_sse(self, body: bytes) -> None:
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Cache-Control", "no-cache")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header("Transfer-Encoding", "chunked")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True

        # Flush an initial SSE comment immediately so upstream proxy sees TTFB < 100ms.
        try:
            self._write_chunk(b": keepalive\n\n")
        except (BrokenPipeError, ConnectionResetError, OSError):
            return

        data_q: "queue.Queue[tuple[str, bytes]]" = queue.Queue(maxsize=64)
        abort_event = threading.Event()
        conn_holder = {"conn": None}
        conn_lock = threading.Lock()

        def close_upstream() -> None:
            with conn_lock:
                c = conn_holder["conn"]
                conn_holder["conn"] = None
            if c is not None:
                try:
                    if c.sock is not None:
                        c.sock.close()
                except Exception:
                    pass
                try:
                    c.close()
                except Exception:
                    pass

        def upstream_worker() -> None:
            conn = None
            try:
                conn = http.client.HTTPConnection(UPSTREAM_HOST, UPSTREAM_PORT, timeout=None)
                with conn_lock:
                    if abort_event.is_set():
                        conn.close()
                        return
                    conn_holder["conn"] = conn

                headers = self._build_upstream_headers(len(body))
                conn.request(self.command, self.path, body=body, headers=headers)
                resp = conn.getresponse()

                if resp.status >= 400:
                    err_body = resp.read()
                    try:
                        err_text = err_body.decode("utf-8", errors="replace")
                    except Exception:
                        err_text = repr(err_body)
                    sse_err = json.dumps(
                        {
                            "error": {
                                "message": f"Upstream HTTP {resp.status}: {err_text[:500]}",
                                "type": "upstream_error",
                                "code": resp.status,
                            }
                        }
                    )
                    data_q.put(("data", f"data: {sse_err}\n\ndata: [DONE]\n\n".encode("utf-8")))
                    return

                # Stream raw chunks from Ollama response
                while not abort_event.is_set():
                    chunk = resp.read1(8192)
                    if not chunk:
                        break
                    data_q.put(("data", chunk))
            except Exception as exc:
                if not abort_event.is_set():
                    sse_err = json.dumps(
                        {
                            "error": {
                                "message": f"Proxy upstream error: {exc}",
                                "type": "proxy_error",
                            }
                        }
                    )
                    try:
                        data_q.put(("data", f"data: {sse_err}\n\ndata: [DONE]\n\n".encode("utf-8")), timeout=2)
                    except Exception:
                        pass
            finally:
                close_upstream()
                try:
                    data_q.put(("eof", b""), timeout=2)
                except Exception:
                    pass

        worker = threading.Thread(target=upstream_worker, daemon=True)
        worker.start()

        try:
            while True:
                try:
                    kind, payload = data_q.get(timeout=KEEPALIVE_INTERVAL)
                except queue.Empty:
                    self._write_chunk(b": keepalive\n\n")
                    continue
                if kind == "eof":
                    self._finish_chunks()
                    break
                if payload:
                    self._write_chunk(payload)
        except (BrokenPipeError, ConnectionResetError, OSError):
            abort_event.set()
            close_upstream()
        finally:
            abort_event.set()
            close_upstream()
            worker.join(timeout=2)

    def _handle_transparent(self, body: bytes) -> None:
        conn = None
        try:
            conn = http.client.HTTPConnection(UPSTREAM_HOST, UPSTREAM_PORT, timeout=None)
            headers = self._build_upstream_headers(len(body))
            conn.request(self.command, self.path, body=body, headers=headers)
            resp = conn.getresponse()

            self.send_response(resp.status, resp.reason)
            has_cl = False
            for k, v in resp.getheaders():
                kl = k.lower()
                if kl in HOP_BY_HOP:
                    continue
                if kl == "content-length":
                    has_cl = True
                self.send_header(k, v)
            if not has_cl and self.command != "HEAD":
                self.send_header("Transfer-Encoding", "chunked")
                chunked = True
            else:
                chunked = False
            self.send_header("Connection", "close")
            self.end_headers()
            self.close_connection = True

            if self.command != "HEAD":
                while True:
                    chunk = resp.read1(16384)
                    if not chunk:
                        break
                    if chunked:
                        self._write_chunk(chunk)
                    else:
                        self.wfile.write(chunk)
                        self.wfile.flush()
                if chunked:
                    self._finish_chunks()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        except Exception as exc:
            try:
                msg = json.dumps({"error": f"Proxy upstream error: {exc}"}).encode("utf-8")
                self.send_response(502)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(msg)))
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(msg)
                self.wfile.flush()
            except Exception:
                pass
        finally:
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass

    def _dispatch(self) -> None:
        body = self._read_request_body()
        if _is_streaming_sse_request(self.command, self.path, body):
            self._handle_sse(body)
        else:
            self._handle_transparent(body)

    def do_GET(self) -> None:
        self._dispatch()

    def do_POST(self) -> None:
        self._dispatch()

    def do_PUT(self) -> None:
        self._dispatch()

    def do_DELETE(self) -> None:
        self._dispatch()

    def do_HEAD(self) -> None:
        self._dispatch()

    def do_OPTIONS(self) -> None:
        self._dispatch()

    def do_PATCH(self) -> None:
        self._dispatch()


def main() -> int:
    server = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), ProxyHandler)
    print(
        f"sse_proxy listening on {LISTEN_HOST}:{LISTEN_PORT} -> {UPSTREAM_HOST}:{UPSTREAM_PORT} "
        f"(keepalive={KEEPALIVE_INTERVAL}s)",
        flush=True,
    )
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
