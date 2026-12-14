"""Hosted catalog: public metadata, authenticated bundles, private GAR credentials.

The Cloud Run service account needs Artifact Registry Reader on the private
repository. MN_CATALOG_DOWNLOAD_TOKEN comes from Secret Manager at deployment.
"""

import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import re
import threading
import time
from urllib.error import HTTPError
from urllib.parse import quote
from urllib.request import HTTPRedirectHandler, Request, build_opener

MAX_CATALOG = 4 << 20
MAX_BUNDLE = 256 << 20
ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,127}")
RELEASE = re.compile(r"v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)")
TEMPORARY_DOWNLOAD_TOKEN = json.loads(
    Path(__file__).with_name("access.json").read_text()
)["temporary_download_token"]


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Store:
    def __init__(self):
        self.project = os.environ["MN_CATALOG_GAR_PROJECT"]
        self.location = os.environ.get("MN_CATALOG_GAR_LOCATION", "us-central1")
        self.repository = os.environ.get(
            "MN_CATALOG_GAR_REPOSITORY", "mirrorneuron-blueprints-private"
        )
        self.release = os.environ["MN_CATALOG_RELEASE"]
        self.download_token = os.environ["MN_CATALOG_DOWNLOAD_TOKEN"].strip()
        self.temporary_download_token = os.environ.get(
            "MN_CATALOG_TEMP_DOWNLOAD_TOKEN", TEMPORARY_DOWNLOAD_TOKEN
        ).strip()
        if not RELEASE.fullmatch(self.release) or len(self.download_token) < 32:
            raise ValueError(
                "A release version and a download secret of at least 32 characters are required"
            )
        for value in (self.project, self.location, self.repository):
            if not re.fullmatch(r"[A-Za-z0-9_-]+", value):
                raise ValueError("Invalid GAR location")
        self._credential = None
        self._lock = threading.Lock()
        self._catalog = None
        self.http = build_opener(NoRedirect())

    def credential(self):
        with self._lock:
            if self._credential is None or self._credential[1] <= time.monotonic():
                request = Request(
                    "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token",
                    headers={"Metadata-Flavor": "Google"},
                )
                with self.http.open(request, timeout=10) as response:
                    doc = json.loads(response.read(16385))
                self._credential = (
                    doc["access_token"],
                    time.monotonic() + max(0, doc["expires_in"] - 60),
                )
            return self._credential[0]

    def read(self, name, limit):
        file = quote(f"mn-blueprints:{self.release}:{name}", safe="")
        url = (
            f"https://artifactregistry.googleapis.com/download/v1/projects/{self.project}"
            f"/locations/{self.location}/repositories/{self.repository}/files/{file}:download?alt=media"
        )
        request = Request(url, headers={"Authorization": f"Bearer {self.credential()}"})
        with self.http.open(request, timeout=60) as response:
            data = response.read(limit + 1)
        if len(data) > limit:
            raise ValueError("Artifact exceeds limit")
        return data

    def catalog(self):
        # The release is immutable. Load only after the entire manifest is verified.
        if self._catalog is None:
            data = self.read("catalog.json", MAX_CATALOG)
            checksum = self.read("catalog.json.sha256", 128).decode().strip()
            if not hmac.compare_digest(hashlib.sha256(data).hexdigest(), checksum):
                raise ValueError("Catalog checksum mismatch")
            doc = json.loads(data)
            if (
                doc["schema_version"] != 1
                or doc["release"] != self.release
                or not isinstance(doc["items"], list)
            ):
                raise ValueError("Invalid catalog")
            ids = set()
            for row in doc["items"]:
                name, artifact = row["id"], row["artifact"]
                if (
                    not ID.fullmatch(name)
                    or name in ids
                    or artifact["file"] != f"{name}.zip"
                    or not re.fullmatch(r"[0-9a-f]{64}", artifact["sha256"])
                    or not 0 < artifact["size_bytes"] <= MAX_BUNDLE
                ):
                    raise ValueError("Invalid catalog entry")
                ids.add(name)
            self._catalog = doc
        return self._catalog

    def bundle(self, row):
        artifact = row["artifact"]
        data = self.read(artifact["file"], artifact["size_bytes"])
        if len(data) != artifact["size_bytes"] or not hmac.compare_digest(
            hashlib.sha256(data).hexdigest(), artifact["sha256"]
        ):
            raise ValueError("Bundle checksum mismatch")
        return data


def handler(store):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass  # Never log headers, secrets, request paths or upstream errors.

        def send(self, status, data, content_type="application/json"):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            try:
                if self.path == "/healthz":
                    return self.send(200, b'{"ok":true}')
                if self.path == "/v1/catalog":
                    return self.send(200, json.dumps(store.catalog()).encode())
                prefix = f"/v1/releases/{store.release}/bundles/"
                if self.path.startswith(prefix):
                    auth = self.headers.get("Authorization", "")
                    if not any(
                        token and hmac.compare_digest(auth, f"Bearer {token}")
                        for token in (
                            store.download_token,
                            store.temporary_download_token,
                        )
                    ):
                        return self.send(
                            401, b'{"error":"download_authorization_required"}'
                        )
                    file = self.path[len(prefix) :]
                    for row in store.catalog()["items"]:
                        if file == row["artifact"]["file"]:
                            return self.send(200, store.bundle(row), "application/zip")
                self.send(404, b'{"error":"not_found"}')
            except (HTTPError, OSError, ValueError, KeyError, TypeError):
                self.send(503, b'{"error":"catalog_unavailable"}')

    return Handler


if __name__ == "__main__":
    ThreadingHTTPServer(
        ("0.0.0.0", int(os.environ.get("PORT", "8080"))), handler(Store())
    ).serve_forever()
