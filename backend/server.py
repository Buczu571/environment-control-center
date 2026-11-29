"""Local read-only status API for the Environment Control Center demo."""

from __future__ import annotations

import json
import os
import subprocess
from concurrent.futures import ThreadPoolExecutor
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse


ROOT = Path(__file__).resolve().parents[1]
FRONTEND = ROOT / "frontend"
REGION = os.environ.get("AWS_REGION", "eu-north-1")
PROFILE = os.environ.get("AWS_PROFILE", "dev-profile")
ENVIRONMENTS = {
    "dev": "environment-control-dev-t5-15-5712",
    "stage": "environment-control-stage-t5-15-5712",
    "prod": "environment-control-prod-t5-15-5712",
}


def aws_json(*args: str) -> dict:
    command = [
        "aws",
        *args,
        "--profile",
        PROFILE,
        "--region",
        REGION,
        "--output",
        "json",
    ]
    result = subprocess.run(command, capture_output=True, text=True, timeout=15, check=False)
    if result.returncode:
        message = result.stderr.strip() or "AWS CLI command failed"
        raise RuntimeError(message.splitlines()[-1])
    return json.loads(result.stdout or "{}")


def bucket_status(environment: str, bucket: str) -> dict:
    status = {
        "environment": environment,
        "bucket": bucket,
        "reachable": False,
        "versioning": "unknown",
        "publicAccessBlocked": None,
        "abacEnabled": None,
        "role": f"environment-control-{environment}-role",
        "error": None,
    }
    try:
        # Read-only calls: the dashboard never writes to S3.
        aws_json("s3api", "head-bucket", "--bucket", bucket)
        status["reachable"] = True
        versioning = aws_json("s3api", "get-bucket-versioning", "--bucket", bucket)
        status["versioning"] = versioning.get("Status", "Disabled")
        abac = aws_json("s3api", "get-bucket-abac", "--bucket", bucket)
        status["abacEnabled"] = abac.get("AbacStatus", {}).get("Status") == "Enabled"
        try:
            block = aws_json("s3api", "get-public-access-block", "--bucket", bucket)
            config = block.get("PublicAccessBlockConfiguration", {})
            status["publicAccessBlocked"] = all(
                config.get(key) is True
                for key in (
                    "BlockPublicAcls",
                    "IgnorePublicAcls",
                    "BlockPublicPolicy",
                    "RestrictPublicBuckets",
                )
            )
        except RuntimeError as error:
            status["publicAccessBlocked"] = False
            status["error"] = str(error)
    except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError, RuntimeError) as error:
        status["error"] = str(error)
    return status


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(FRONTEND), **kwargs)

    def do_GET(self):
        if urlparse(self.path).path == "/api/status":
            with ThreadPoolExecutor(max_workers=3) as pool:
                statuses = list(pool.map(lambda item: bucket_status(*item), ENVIRONMENTS.items()))
            payload = json.dumps(
                {"region": REGION, "profile": PROFILE, "environments": statuses}
            ).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(payload)
            return
        if urlparse(self.path).path == "/":
            self.path = "/index.html"
        super().do_GET()

    def log_message(self, format, *args):
        print(f"[{self.log_date_time_string()}] {format % args}")


if __name__ == "__main__":
    address = os.environ.get("HOST", "127.0.0.1")
    port = int(os.environ.get("PORT", "8000"))
    server = ThreadingHTTPServer((address, port), Handler)
    print(f"Environment Control Center: http://{address}:{port}")
    print(f"AWS profile: {PROFILE} | region: {REGION}")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nStopping server...")
    finally:
        server.server_close()
