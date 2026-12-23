"""WSGI entry point for Gunicorn: gunicorn app.wsgi:app."""
from app.main import app  # noqa: F401
