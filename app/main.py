"""Minimal Flask application for the STDE202 end-term project."""
from __future__ import annotations

import os
import time
from datetime import datetime, timezone

from flask import Flask, jsonify, render_template_string

APP_NAME = os.getenv("APP_NAME", "stde202-webapp")
APP_ENV = os.getenv("APP_ENV", "development")
APP_VERSION = os.getenv("APP_VERSION", "1.0.0")

START_MONOTONIC = time.monotonic()
STARTED_AT = datetime.now(timezone.utc)

app = Flask(__name__)

INDEX_TEMPLATE = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <title>{{ app_name }}</title>
</head>
<body>
  <h1>{{ app_name }}</h1>
  <p>Status: <strong>running</strong> ({{ app_env }}, v{{ app_version }})</p>
  <p>Health endpoint: <a href="/health">/health</a></p>
</body>
</html>
"""


@app.get("/")
def index() -> str:
    return render_template_string(
        INDEX_TEMPLATE,
        app_name=APP_NAME,
        app_env=APP_ENV,
        app_version=APP_VERSION,
    )


@app.get("/health")
def health():
    uptime_seconds = int(time.monotonic() - START_MONOTONIC)
    return jsonify(
        status="ok",
        app=APP_NAME,
        version=APP_VERSION,
        environment=APP_ENV,
        uptime_seconds=uptime_seconds,
        started_at=STARTED_AT.isoformat(),
        timestamp=datetime.now(timezone.utc).isoformat(),
    )
