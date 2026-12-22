"""Load a local device .env; DEVICE_PROFILE=7p selects the rootless phone."""
import os
from pathlib import Path
import shlex


def device_env_path():
    profile = os.environ.get("DEVICE_PROFILE", "5s")
    profiles = {"5s": "iphone5s-ios12", "7p": "iphone7p-ios15"}
    if profile not in profiles:
        raise SystemExit("DEVICE_PROFILE must be 5s or 7p")
    return Path(os.environ.get("DEVICE_ENV_FILE", str(Path(__file__).resolve().parents[1] /
                "devices" / profiles[profile] / ".env")))


def load_device_env():
    path = device_env_path()
    if not path.is_file():
        return
    for line in path.read_text(encoding="utf-8-sig").splitlines():
        line = line.strip()
        if line.startswith("export "):
            line = line[7:]
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = line.split("=", 1)
        if key.strip() not in {"DEVICE_IP", "DEVICE_PORT", "DEVICE_USER", "DEVICE_PASS"}:
            continue
        parts = shlex.split(value, comments=True)
        os.environ.setdefault(key.strip(), " ".join(parts))


def require_device(host):
    if not host:
        raise SystemExit("Set DEVICE_IP in %s (see .env.example), or pass a device address." % device_env_path())


load_device_env()
