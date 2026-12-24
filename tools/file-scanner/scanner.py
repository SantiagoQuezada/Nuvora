"""Private, fail-closed scanner. Bind to loopback behind an authenticated TLS proxy."""
import hashlib
import hmac
import io
import json
import logging
import multiprocessing
import os
import socket
import struct
from http.server import BaseHTTPRequestHandler, HTTPServer

from PIL import Image
import pikepdf

MAX_BYTES = 10 * 1024 * 1024
MAX_PIXELS = 20_000_000
IMAGE_FORMATS = {"image/jpeg": "JPEG", "image/png": "PNG", "image/webp": "WEBP"}
ACTIVE_KEYS = {"/AA", "/OpenAction", "/JS", "/JavaScript", "/Launch", "/EmbeddedFiles",
               "/EmbeddedFile", "/RichMedia", "/XFA", "/SubmitForm", "/ImportData"}
ACTIVE_ACTIONS = {"/JavaScript", "/Launch", "/SubmitForm", "/ImportData", "/URI", "/GoToR",
                  "/GoToE", "/Rendition", "/Sound", "/Movie", "/ResetForm", "/GoTo3DView"}


def clamav(data):
    with socket.create_connection((os.getenv("CLAMD_HOST", "127.0.0.1"),
                                   int(os.getenv("CLAMD_PORT", "3310"))), timeout=20) as connection:
        connection.sendall(b"zINSTREAM\0")
        for offset in range(0, len(data), 65536):
            part = data[offset:offset + 65536]
            connection.sendall(struct.pack(">I", len(part)) + part)
        connection.sendall(b"\0" * 4)
        reply = bytearray()
        while len(reply) < 4096 and b"\0" not in reply:
            chunk = connection.recv(1024)
            if not chunk:
                break
            reply.extend(chunk)
        result = bytes(reply).rstrip(b"\0\r\n")
        if result == b"stream: OK":
            return "clean"
        if result.endswith(b" FOUND"):
            return "infected"
        return "unavailable"


def validate_structure(data, mime):
    if mime in IMAGE_FORMATS:
        Image.MAX_IMAGE_PIXELS = MAX_PIXELS
        with Image.open(io.BytesIO(data)) as image:
            if (image.format != IMAGE_FORMATS[mime] or image.width * image.height > MAX_PIXELS
                    or getattr(image, "n_frames", 1) != 1):
                return False
            image.verify()
        with Image.open(io.BytesIO(data)) as image:
            image.load()
        return True
    if mime != "application/pdf":
        return False
    with pikepdf.Pdf.open(io.BytesIO(data), attempt_recovery=False) as pdf:
        if pdf.is_encrypted or not 1 <= len(pdf.pages) <= 100 or len(pdf.objects) > 20000:
            return False
        if pdf.check_pdf_syntax():
            return False
        pending = list(pdf.objects)
        visited = set()
        budget = 100000
        while pending:
            budget -= 1
            if budget < 0:
                return False
            obj = pending.pop()
            if isinstance(obj, (pikepdf.Dictionary, pikepdf.Stream, pikepdf.Array)):
                identity = obj.objgen
                if identity != (0, 0):
                    if identity in visited:
                        continue
                    visited.add(identity)
                if isinstance(obj, pikepdf.Array):
                    pending.extend(obj)
                    continue
                if any(str(key) in ACTIVE_KEYS for key in obj.keys()):
                    return False
                if str(obj.get("/S", "")) in ACTIVE_ACTIONS:
                    return False
                pending.extend(value for _, value in obj.items())
        return True


def _validate_worker(data, mime, sender):
    try:
        import resource
        resource.setrlimit(resource.RLIMIT_AS, (512 * 1024 * 1024,) * 2)
        resource.setrlimit(resource.RLIMIT_CPU, (8, 8))
        result = validate_structure(data, mime)
        sender.send(result)
    except Exception:
        sender.send(False)
    finally:
        sender.close()


def bounded_validation(data, mime):
    receiver, sender = multiprocessing.Pipe(duplex=False)
    worker = multiprocessing.Process(target=_validate_worker, args=(data, mime, sender))
    worker.start()
    sender.close()
    try:
        return receiver.poll(10) and receiver.recv() is True
    except (EOFError, OSError):
        return False
    finally:
        receiver.close()
        if worker.is_alive():
            worker.terminate()
        worker.join(2)
        if worker.is_alive():
            worker.kill()
            worker.join()


def inspect(data, mime, expected_hash):
    digest = hashlib.sha256(data).hexdigest()
    if not data or len(data) > MAX_BYTES or not hmac.compare_digest(digest, expected_hash):
        return "rejected", digest
    try:
        verdict = clamav(data)
    except OSError:
        verdict = "unavailable"
    if verdict != "clean":
        return verdict, digest
    return ("clean" if bounded_validation(data, mime) else "rejected"), digest


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(15)

    def log_message(self, *_):
        pass

    def respond(self, status, verdict, digest=None):
        payload = json.dumps({"verdict": verdict, "sha256": digest, "engine": "clamav"}).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
        logging.info("file_scan verdict=%s", verdict)

    def do_POST(self):
        key = os.environ["SCANNER_TOKEN"]
        if self.path != "/scan" or not hmac.compare_digest(self.headers.get("Authorization", ""), "Bearer " + key):
            return self.respond(403, "rejected")
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if self.headers.get("Transfer-Encoding") or not 0 < size <= MAX_BYTES:
                return self.respond(413, "rejected")
            data = self.rfile.read(size)
            if len(data) != size:
                return self.respond(400, "rejected")
            verdict, digest = inspect(data, self.headers.get("X-File-Mime", ""),
                                      self.headers.get("X-File-Sha256", ""))
            status = {"clean": 200, "infected": 422, "rejected": 422, "unavailable": 503}[verdict]
            self.respond(status, verdict, digest)
        except (ValueError, OSError):
            self.respond(503, "unavailable")


if __name__ == "__main__":
    if len(os.getenv("SCANNER_TOKEN", "")) < 32:
        raise SystemExit("SCANNER_TOKEN must have at least 32 characters")
    logging.basicConfig(level=logging.INFO)
    HTTPServer((os.getenv("SCANNER_BIND", "127.0.0.1"),
                int(os.getenv("SCANNER_PORT", "8789"))), Handler).serve_forever()
