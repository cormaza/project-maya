#!/usr/bin/env bash
# Register Project Maya models as selectable providers/profiles in installed
# CLI coding agents without replacing their default models.
#
# Supported apps: pi, gentle-shell, hermes, opencode, codex, claude-code
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MAYA_DIR="$SCRIPT_DIR"
MAYA_URL=""
API_KEY=""
API_KEY_EXPLICIT=0
PROVIDER="maya"
PROVIDER_NAME="Maya"
DRY_RUN=0
REMOVE_MODE=0
NO_PROBE=0
ALL_CATALOG=0
ONLY_APPS=""
SKIP_APPS=""
EXPLICIT_MODELS=()

usage() {
  cat <<'EOF'
Usage: configure-agents.sh [options]

Register Project Maya models as selectable providers/profiles in installed
coding agent CLIs without replacing any default models. Apps that are not
installed are automatically skipped.

Options:
  --url <url>             Maya server URL (default: auto-detect from maya-*.json,
                          else http://127.0.0.1:8080). Trailing / and /v1 stripped.
  --api-key <key>         API key for Maya server (default dummy "maya" for clients
                          that require a non-empty key).
  --provider <id>         Provider key/slug (default: maya).
                          Must match ^[a-z0-9][a-z0-9_-]*$.
  --provider-name <name>  Display name (default: Maya).
  --maya-dir <dir>        Project Maya directory to scan for maya-*.json
                          (default: directory containing this script).
  --model <id>            Add a model ID explicitly (repeatable).
  --all-catalog           Also include all known built-in Maya model IDs.
  --only <csv>            Only configure these apps (comma-separated).
  --skip <csv>            Skip these apps (comma-separated).
                          Apps: pi,gentle-shell,hermes,opencode,codex,claude-code
  --no-probe              Skip probing GET <url>/v1/models.
  --dry-run               Show planned actions without modifying any files.
  --remove                Remove managed entries/profiles/wrappers for <provider>.
  -h, --help              Show this help message.

Examples:
  ./configure-agents.sh
  ./configure-agents.sh --dry-run
  ./configure-agents.sh --url http://127.0.0.1:8081 --only pi,opencode
  ./configure-agents.sh --model qwen4-35b-a3b --all-catalog
  ./configure-agents.sh --remove
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --url)
      [[ $# -ge 2 ]] || die "--url requires a value"
      MAYA_URL="$2"
      shift 2
      ;;
    --api-key)
      [[ $# -ge 2 ]] || die "--api-key requires a value"
      API_KEY="$2"
      API_KEY_EXPLICIT=1
      shift 2
      ;;
    --provider)
      [[ $# -ge 2 ]] || die "--provider requires a value"
      PROVIDER="$2"
      shift 2
      ;;
    --provider-name)
      [[ $# -ge 2 ]] || die "--provider-name requires a value"
      PROVIDER_NAME="$2"
      shift 2
      ;;
    --maya-dir)
      [[ $# -ge 2 ]] || die "--maya-dir requires a value"
      MAYA_DIR="$2"
      shift 2
      ;;
    --model)
      [[ $# -ge 2 ]] || die "--model requires a value"
      EXPLICIT_MODELS+=("$2")
      shift 2
      ;;
    --all-catalog)
      ALL_CATALOG=1
      shift
      ;;
    --only)
      [[ $# -ge 2 ]] || die "--only requires a value"
      ONLY_APPS="$2"
      shift 2
      ;;
    --skip)
      [[ $# -ge 2 ]] || die "--skip requires a value"
      SKIP_APPS="$2"
      shift 2
      ;;
    --no-probe)
      NO_PROBE=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --remove)
      REMOVE_MODE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown option: $1 (try --help)"
      ;;
  esac
done

if [[ ! "$PROVIDER" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
  die "invalid --provider '$PROVIDER' (expected ^[a-z0-9][a-z0-9_-]*$)"
fi

if [[ "$API_KEY_EXPLICIT" -eq 0 ]]; then
  API_KEY="maya"
fi

# Locate Python interpreter (prefer one with PyYAML if hermes may be updated).
PYTHON_BIN=""
if command -v python3 >/dev/null 2>&1 && python3 -c "import yaml" >/dev/null 2>&1; then
  PYTHON_BIN="$(command -v python3)"
elif [[ -x "$MAYA_DIR/.venv/bin/python" ]] && "$MAYA_DIR/.venv/bin/python" -c "import yaml" >/dev/null 2>&1; then
  PYTHON_BIN="$MAYA_DIR/.venv/bin/python"
elif command -v python3 >/dev/null 2>&1; then
  PYTHON_BIN="$(command -v python3)"
elif [[ -x "$MAYA_DIR/.venv/bin/python" ]]; then
  PYTHON_BIN="$MAYA_DIR/.venv/bin/python"
else
  die "python3 is required (and was not found on PATH or in $MAYA_DIR/.venv/bin/python)"
fi

# Detect installed binaries cleanly via PATH (never by config directory alone).
HAS_PI=0;           command -v pi >/dev/null 2>&1 && HAS_PI=1
HAS_GENTLE_SHELL=0; command -v gentle-shell >/dev/null 2>&1 && HAS_GENTLE_SHELL=1
HAS_HERMES=0;       command -v hermes >/dev/null 2>&1 && HAS_HERMES=1
HAS_OPENCODE=0;     command -v opencode >/dev/null 2>&1 && HAS_OPENCODE=1
HAS_CODEX=0;        command -v codex >/dev/null 2>&1 && HAS_CODEX=1
HAS_CLAUDE=0;       command -v claude >/dev/null 2>&1 && HAS_CLAUDE=1

# Serialize explicit models newline-delimited.
EXPLICIT_MODELS_NL=""
if [[ ${#EXPLICIT_MODELS[@]} -gt 0 ]]; then
  EXPLICIT_MODELS_NL="$(printf '%s\n' "${EXPLICIT_MODELS[@]}")"
fi

export _MAYA_CFG_DIR="$MAYA_DIR"
export _MAYA_CFG_URL="$MAYA_URL"
export _MAYA_CFG_API_KEY="$API_KEY"
export _MAYA_CFG_API_KEY_EXPLICIT="$API_KEY_EXPLICIT"
export _MAYA_CFG_PROVIDER="$PROVIDER"
export _MAYA_CFG_PROVIDER_NAME="$PROVIDER_NAME"
export _MAYA_CFG_DRY_RUN="$DRY_RUN"
export _MAYA_CFG_REMOVE="$REMOVE_MODE"
export _MAYA_CFG_NO_PROBE="$NO_PROBE"
export _MAYA_CFG_ALL_CATALOG="$ALL_CATALOG"
export _MAYA_CFG_ONLY="$ONLY_APPS"
export _MAYA_CFG_SKIP="$SKIP_APPS"
export _MAYA_CFG_EXPLICIT_MODELS="$EXPLICIT_MODELS_NL"
export _MAYA_CFG_HAS_PI="$HAS_PI"
export _MAYA_CFG_HAS_GENTLE_SHELL="$HAS_GENTLE_SHELL"
export _MAYA_CFG_HAS_HERMES="$HAS_HERMES"
export _MAYA_CFG_HAS_OPENCODE="$HAS_OPENCODE"
export _MAYA_CFG_HAS_CODEX="$HAS_CODEX"
export _MAYA_CFG_HAS_CLAUDE="$HAS_CLAUDE"

"$PYTHON_BIN" - <<'PY'
from __future__ import annotations

import json
import os
import re
import shlex
import stat
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

ALL_APPS = ("pi", "gentle-shell", "hermes", "opencode", "codex", "claude-code")
CATALOG_MODELS = (
    "qwen4-35b-a3b",
    "glm-5.3-flash",
    "glm-5.3",
    "deepseek-v4.1-flash-1214",
    "deepseek-v4.1-flash",
    "minimax-m3.1-flash",
    "hy4-flash",
    "inkling-2-mini",
    "inkling-2-small",
    "ling-3.2-air",
    "nemochonk-nano-95b",
    "cyber-frost-3.8-ps",
    "qwen3.8-flash-next",
)
DEFAULT_CONTEXT = 131072
MANAGED_HEADER_PREFIX = "# Managed by Project Maya configure-agents.sh"

env = os.environ
maya_dir = Path(env["_MAYA_CFG_DIR"])
raw_url = env["_MAYA_CFG_URL"].strip()
api_key = env["_MAYA_CFG_API_KEY"]
api_key_explicit = env["_MAYA_CFG_API_KEY_EXPLICIT"] == "1"
provider = env["_MAYA_CFG_PROVIDER"]
provider_name = env["_MAYA_CFG_PROVIDER_NAME"]
dry_run = env["_MAYA_CFG_DRY_RUN"] == "1"
remove_mode = env["_MAYA_CFG_REMOVE"] == "1"
no_probe = env["_MAYA_CFG_NO_PROBE"] == "1"
all_catalog = env["_MAYA_CFG_ALL_CATALOG"] == "1"
only_raw = env["_MAYA_CFG_ONLY"].strip()
skip_raw = env["_MAYA_CFG_SKIP"].strip()
explicit_models = [line.strip() for line in env["_MAYA_CFG_EXPLICIT_MODELS"].splitlines() if line.strip()]

installed = {
    "pi": env["_MAYA_CFG_HAS_PI"] == "1",
    "gentle-shell": env["_MAYA_CFG_HAS_GENTLE_SHELL"] == "1",
    "hermes": env["_MAYA_CFG_HAS_HERMES"] == "1",
    "opencode": env["_MAYA_CFG_HAS_OPENCODE"] == "1",
    "codex": env["_MAYA_CFG_HAS_CODEX"] == "1",
    "claude-code": env["_MAYA_CFG_HAS_CLAUDE"] == "1",
}

home = Path.home()


def parse_csv(raw: str, flag_name: str) -> set[str]:
    if not raw:
        return set()
    items = {x.strip() for x in raw.split(",") if x.strip()}
    unknown = items - set(ALL_APPS)
    if unknown:
        print(f"error: unknown app(s) in {flag_name}: {', '.join(sorted(unknown))}", file=sys.stderr)
        print(f"valid apps: {', '.join(ALL_APPS)}", file=sys.stderr)
        sys.exit(1)
    return items


only_set = parse_csv(only_raw, "--only")
skip_set = parse_csv(skip_raw, "--skip")


def selected_apps() -> list[str]:
    out = []
    for app in ALL_APPS:
        if only_set and app not in only_set:
            continue
        if app in skip_set:
            continue
        out.append(app)
    return out


def normalize_base_root(url: str) -> str:
    u = url.strip().rstrip("/")
    if u.endswith("/v1"):
        u = u[:-3].rstrip("/")
    return u


def max_output_for(context_window: int) -> int:
    return min(32768, max(4096, context_window // 4))


def slugify(text: str) -> str:
    s = re.sub(r"[^a-zA-Z0-9_-]+", "-", text.strip().lower()).strip("-_")
    return s or "model"


def atomic_write(path: Path, content: str, default_mode: int = 0o600, make_exec: bool = False) -> str:
    data = content.encode("utf-8")
    existed = path.exists()
    existing_mode = stat.S_IMODE(path.stat().st_mode) if existed else default_mode
    if make_exec:
        existing_mode = 0o755
    if existed:
        old = path.read_bytes()
        if old == data:
            return "unchanged"
    action = "updated" if existed else "created"
    if dry_run:
        return f"dry-run ({action})"
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(tmp_name, existing_mode)
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return action


def remove_file(path: Path) -> str:
    if not path.exists():
        return "unchanged"
    if dry_run:
        return "dry-run (removed)"
    path.unlink()
    return "removed"


def read_json_object(path: Path) -> dict:
    if not path.exists():
        return {}
    text = path.read_text(encoding="utf-8").strip()
    if not text:
        return {}
    obj = json.loads(text)
    if not isinstance(obj, dict):
        raise ValueError(f"{path} does not contain a JSON object")
    return obj


def dump_json(obj: dict) -> str:
    return json.dumps(obj, indent=2, ensure_ascii=False) + "\n"


def extract_flag_value(args: list, flag: str) -> str | None:
    for i, tok in enumerate(args):
        if tok == flag and i + 1 < len(args):
            return str(args[i + 1])
        if isinstance(tok, str) and tok.startswith(flag + "="):
            return tok.split("=", 1)[1]
    return None


def scan_maya_configs(root: Path) -> tuple[list[dict], int | None]:
    found: list[dict] = []
    detected_port: int | None = None
    if not root.is_dir():
        return found, detected_port
    candidates = [
        p for p in root.glob("maya-*.json")
        if p.is_file() and not p.name.endswith(".shared-settings.json")
    ]
    candidates.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    for cfg_path in candidates:
        try:
            cfg = json.loads(cfg_path.read_text(encoding="utf-8"))
        except Exception as exc:
            print(f"warning: could not parse {cfg_path}: {exc}", file=sys.stderr)
            continue
        if not isinstance(cfg, dict):
            continue
        if detected_port is None and isinstance(cfg.get("port"), int):
            detected_port = cfg["port"]
        model_id = cfg.get("model_name")
        if not isinstance(model_id, str) or not model_id.strip():
            continue
        model_id = model_id.strip()
        args = cfg.get("args") if isinstance(cfg.get("args"), list) else []
        ctx_raw = extract_flag_value(args, "--max-context")
        ctx = DEFAULT_CONTEXT
        if ctx_raw is not None:
            try:
                parsed = int(ctx_raw)
                if parsed > 0:
                    ctx = parsed
            except ValueError:
                pass
        inst = cfg.get("installer") if isinstance(cfg.get("installer"), dict) else {}
        vision = ("--mmproj" in args) or bool(inst.get("vision"))
        found.append({
            "id": model_id,
            "context_window": ctx,
            "vision": vision,
            "reasoning": True,
            "source": "config",
        })
    return found, detected_port


def probe_live_models(base_root: str) -> list[dict]:
    url = f"{base_root}/v1/models"
    req = urllib.request.Request(url, method="GET")
    if api_key_explicit and api_key:
        req.add_header("Authorization", f"Bearer {api_key}")
    try:
        with urllib.request.urlopen(req, timeout=2.0) as resp:
            if resp.status != 200:
                return []
            payload = json.loads(resp.read().decode("utf-8"))
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError, ValueError):
        return []
    data = payload.get("data") if isinstance(payload, dict) else None
    if not isinstance(data, list):
        return []
    out: list[dict] = []
    for entry in data:
        if not isinstance(entry, dict):
            continue
        mid = entry.get("id")
        if not isinstance(mid, str) or not mid.strip():
            continue
        mid = mid.strip()
        ctx = entry.get("context_length")
        if not isinstance(ctx, int) or ctx <= 0:
            meta = entry.get("meta") if isinstance(entry.get("meta"), dict) else {}
            ctx = meta.get("n_ctx")
        if not isinstance(ctx, int) or ctx <= 0:
            ctx = None
        arch = entry.get("architecture") if isinstance(entry.get("architecture"), dict) else {}
        input_mods = arch.get("input_modalities")
        vision = None
        if isinstance(input_mods, list):
            vision = "image" in input_mods
        out.append({
            "id": mid,
            "context_window": ctx,
            "vision": vision,
            "reasoning": True,
            "source": "live",
        })
    return out


def discover_models() -> tuple[str, list[dict]]:
    cfg_models, detected_port = scan_maya_configs(maya_dir)
    if raw_url:
        base_root = normalize_base_root(raw_url)
    elif detected_port is not None:
        base_root = f"http://127.0.0.1:{detected_port}"
    else:
        base_root = "http://127.0.0.1:8080"

    if remove_mode:
        return base_root, []

    live_models = [] if no_probe else probe_live_models(base_root)

    # Merge by id, preserving live model(s) first (primary), then configs, then explicit, then catalog.
    merged: dict[str, dict] = {}
    order: list[str] = []

    def upsert(item: dict, overwrite_meta: bool = False) -> None:
        mid = item["id"]
        if mid not in merged:
            merged[mid] = {
                "id": mid,
                "context_window": DEFAULT_CONTEXT,
                "vision": False,
                "reasoning": True,
            }
            order.append(mid)
        cur = merged[mid]
        ctx = item.get("context_window")
        if isinstance(ctx, int) and ctx > 0 and (overwrite_meta or cur["context_window"] == DEFAULT_CONTEXT):
            cur["context_window"] = ctx
        vis = item.get("vision")
        if isinstance(vis, bool) and (overwrite_meta or (vis and not cur["vision"])):
            cur["vision"] = vis
        if isinstance(item.get("reasoning"), bool):
            cur["reasoning"] = item["reasoning"]

    # Seed with config metadata first? Keep order live -> config -> explicit -> catalog.
    # Insert live IDs first so running model is primary.
    cfg_by_id = {m["id"]: m for m in cfg_models}
    for m in live_models:
        if m["id"] in cfg_by_id:
            upsert(cfg_by_id[m["id"]], overwrite_meta=True)
        upsert(m, overwrite_meta=True)
    for m in cfg_models:
        if m["id"] not in merged:
            upsert(m, overwrite_meta=True)
    for mid in explicit_models:
        upsert({"id": mid, "context_window": None, "vision": None, "reasoning": True}, overwrite_meta=False)
    if all_catalog:
        for mid in CATALOG_MODELS:
            upsert({"id": mid, "context_window": None, "vision": None, "reasoning": True}, overwrite_meta=False)

    models = [merged[mid] for mid in order]
    for m in models:
        m["max_output_tokens"] = max_output_for(m["context_window"])
    return base_root, models


def build_pi_provider_block(base_openai_url: str, models: list[dict]) -> dict:
    return {
        "name": provider_name,
        "baseUrl": base_openai_url,
        "api": "openai-completions",
        "apiKey": api_key,
        "models": [
            {
                "id": m["id"],
                "name": f"{m['id']} ({provider_name})",
                "reasoning": bool(m["reasoning"]),
                "input": ["text", "image"] if m["vision"] else ["text"],
                "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
                "contextWindow": m["context_window"],
                "maxTokens": m["max_output_tokens"],
            }
            for m in models
        ],
    }


def sync_pi_models_file(path: Path, base_openai_url: str, models: list[dict], default_mode: int = 0o600) -> str:
    if remove_mode:
        if not path.exists():
            return "unchanged"
        data = read_json_object(path)
        providers = data.get("providers")
        if not isinstance(providers, dict) or provider not in providers:
            return "unchanged"
        del providers[provider]
        return atomic_write(path, dump_json(data), default_mode=default_mode)
    data = read_json_object(path)
    if "$schema" not in data:
        data["$schema"] = "https://pi.dev/schemas/models.schema.json"
    providers = data.get("providers")
    if not isinstance(providers, dict):
        providers = {}
        data["providers"] = providers
    providers[provider] = build_pi_provider_block(base_openai_url, models)
    return atomic_write(path, dump_json(data), default_mode=default_mode)


def configure_pi(base_root: str, models: list[dict]) -> tuple[str, str]:
    agent_dir = Path(env.get("PI_CODING_AGENT_DIR") or (home / ".pi" / "agent"))
    path = agent_dir / "models.json"
    status = sync_pi_models_file(path, f"{base_root}/v1", models, default_mode=0o600)
    return status, str(path)


def resolve_gentle_shell_agent_dir() -> Path | None:
    gs_home = Path(env.get("GENTLE_SHELL_HOME") or (home / ".local" / "share" / "gentle-shell"))
    inst_file = gs_home / "install" / "installation.json"
    if inst_file.is_file():
        try:
            inst = json.loads(inst_file.read_text(encoding="utf-8"))
            agent = inst.get("Agent") if isinstance(inst, dict) else None
            if isinstance(agent, str) and agent.strip():
                p = Path(agent.strip())
                if p.is_dir():
                    return p
        except Exception:
            pass
    fallback = gs_home / "install" / "agent"
    if fallback.is_dir():
        return fallback
    return None


def configure_gentle_shell(base_root: str, models: list[dict]) -> tuple[str, str]:
    agent_dir = resolve_gentle_shell_agent_dir()
    if agent_dir is None:
        return "skipped (agent dir not found)", ""
    # IMPORTANT: write <agent_dir>/models.json, NEVER install/config/models.json
    # (which holds gentle-ai role mappings) and NEVER install/agent/settings.json.
    path = agent_dir / "models.json"
    status = sync_pi_models_file(path, f"{base_root}/v1", models, default_mode=0o600)
    return status, str(path)


def configure_hermes(base_root: str, models: list[dict]) -> tuple[str, str]:
    try:
        import yaml
    except ImportError:
        return "error (PyYAML not available)", ""
    hermes_home = Path(env.get("HERMES_HOME") or (home / ".hermes"))
    path = hermes_home / "config.yaml"
    if remove_mode:
        if not path.exists():
            return "unchanged", str(path)
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
        if not isinstance(data, dict):
            return "unchanged", str(path)
        providers = data.get("providers")
        if not isinstance(providers, dict) or provider not in providers:
            return "unchanged", str(path)
        del providers[provider]
        content = yaml.safe_dump(data, sort_keys=False, allow_unicode=True)
        return atomic_write(path, content, default_mode=0o600), str(path)

    data = {}
    if path.exists():
        loaded = yaml.safe_load(path.read_text(encoding="utf-8"))
        if loaded is None:
            data = {}
        elif isinstance(loaded, dict):
            data = loaded
        else:
            raise ValueError(f"{path} does not contain a YAML mapping")
    providers = data.get("providers")
    if not isinstance(providers, dict):
        providers = {}
        data["providers"] = providers

    existing_entry = providers.get(provider) if isinstance(providers.get(provider), dict) else {}
    new_entry: dict = {
        "name": provider_name,
        "base_url": f"{base_root}/v1",
        "api_mode": "chat_completions",
        "model": models[0]["id"],
        "discover_models": True,
        "models": {
            m["id"]: {"context_length": m["context_window"]}
            for m in models
        },
    }
    if api_key_explicit:
        new_entry["api_key"] = api_key
    elif "api_key" in existing_entry:
        new_entry["api_key"] = existing_entry["api_key"]
    providers[provider] = new_entry
    content = yaml.safe_dump(data, sort_keys=False, allow_unicode=True)
    return atomic_write(path, content, default_mode=0o600), str(path)


def configure_opencode(base_root: str, models: list[dict]) -> tuple[str, str]:
    xdg_config = Path(env.get("XDG_CONFIG_HOME") or (home / ".config"))
    path = xdg_config / "opencode" / "opencode.json"
    if remove_mode:
        if not path.exists():
            return "unchanged", str(path)
        data = read_json_object(path)
        providers = data.get("providers")
        if not isinstance(providers, dict) or provider not in providers:
            return "unchanged", str(path)
        del providers[provider]
        return atomic_write(path, dump_json(data), default_mode=0o644), str(path)

    data = read_json_object(path)
    if "$schema" not in data:
        data["$schema"] = "https://opencode.ai/config.json"
    providers = data.get("providers")
    if not isinstance(providers, dict):
        providers = {}
        data["providers"] = providers

    providers[provider] = {
        "name": provider_name,
        "package": "@ai-sdk/openai-compatible",
        "settings": {
            "baseURL": f"{base_root}/v1",
            "apiKey": api_key,
        },
        "discovery": {
            "format": "openai",
            "path": "/v1/models",
        },
        "models": {
            m["id"]: {
                "name": f"{m['id']} ({provider_name})",
                "limit": {
                    "context": m["context_window"],
                    "output": m["max_output_tokens"],
                },
                "capabilities": {
                    "tools": True,
                    "temperature": True,
                    "input": ["text", "image"] if m["vision"] else ["text"],
                    "output": ["text"],
                    "reasoning": {"supported": bool(m["reasoning"])},
                },
            }
            for m in models
        },
    }
    return atomic_write(path, dump_json(data), default_mode=0o644), str(path)


def toml_str(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


def codex_profile_marker() -> str:
    return f"{MANAGED_HEADER_PREFIX} (provider: {provider})"


def strip_codex_managed_or_existing(text: str, prov: str) -> str:
    start_marker = f"# >>> project-maya:{prov} >>>"
    end_marker = f"# <<< project-maya:{prov} <<<"
    pattern = re.compile(
        rf"(?m)^[ \t]*{re.escape(start_marker)}\r?\n.*?^[ \t]*{re.escape(end_marker)}\r?\n?",
        re.DOTALL,
    )
    cleaned = pattern.sub("", text)

    # Also remove any unmanaged [model_providers.<prov>] (and subtables) so we don't duplicate.
    lines = cleaned.splitlines(keepends=True)
    out: list[str] = []
    skipping = False
    target_exact = f"model_providers.{prov}"
    target_prefix = f"model_providers.{prov}."
    header_re = re.compile(r"^\s*\[([^\]]+)\]\s*(?:#.*)?$")
    for line in lines:
        m = header_re.match(line.rstrip("\r\n"))
        if m:
            section = m.group(1).strip()
            if section == target_exact or section.startswith(target_prefix):
                skipping = True
                continue
            skipping = False
        if not skipping:
            out.append(line)
    result = "".join(out)
    # Collapse excessive trailing blank lines while preserving internal user layout.
    result = re.sub(r"\n{3,}", "\n\n", result)
    return result


def build_codex_block(base_root: str) -> str:
    start_marker = f"# >>> project-maya:{provider} >>>"
    end_marker = f"# <<< project-maya:{provider} <<<"
    lines = [
        start_marker,
        f"[model_providers.{provider}]",
        f"name = {toml_str(provider_name)}",
        f"base_url = {toml_str(base_root + '/v1')}",
        'wire_api = "responses"',
        "requires_openai_auth = false",
    ]
    if api_key_explicit and api_key:
        lines.append(f"http_headers = {{ Authorization = {toml_str('Bearer ' + api_key)} }}")
    lines.append(end_marker)
    return "\n".join(lines) + "\n"


def is_managed_codex_profile(path: Path) -> bool:
    try:
        first_line = path.read_text(encoding="utf-8").splitlines()[0]
    except Exception:
        return False
    return first_line.strip() == codex_profile_marker()


def configure_codex(base_root: str, models: list[dict]) -> tuple[str, str]:
    codex_home = Path(env.get("CODEX_HOME") or (home / ".codex"))
    config_path = codex_home / "config.toml"
    statuses: list[str] = []
    marker = codex_profile_marker()

    if remove_mode:
        if config_path.exists():
            orig = config_path.read_text(encoding="utf-8")
            updated = strip_codex_managed_or_existing(orig, provider)
            if updated != orig:
                statuses.append(atomic_write(config_path, updated, default_mode=0o600))
            else:
                statuses.append("unchanged")
        else:
            statuses.append("unchanged")
        if codex_home.is_dir():
            for p in sorted(codex_home.glob(f"{provider}*.config.toml")):
                if p.name == f"{provider}.config.toml" or p.name.startswith(f"{provider}-"):
                    if is_managed_codex_profile(p):
                        statuses.append(remove_file(p))
        final_status = _combine_statuses(statuses)
        return final_status, str(config_path)

    orig = config_path.read_text(encoding="utf-8") if config_path.exists() else ""
    base = strip_codex_managed_or_existing(orig, provider).rstrip("\n")
    block = build_codex_block(base_root)
    new_config = f"{base}\n\n{block}" if base else block
    statuses.append(atomic_write(config_path, new_config, default_mode=0o600))

    desired_profiles: dict[Path, str] = {
        codex_home / f"{provider}.config.toml": (
            f"{marker}\n"
            f"model_provider = {toml_str(provider)}\n"
            f"model = {toml_str(models[0]['id'])}\n"
        )
    }
    if len(models) > 1:
        for m in models:
            pf = codex_home / f"{provider}-{slugify(m['id'])}.config.toml"
            desired_profiles[pf] = (
                f"{marker}\n"
                f"model_provider = {toml_str(provider)}\n"
                f"model = {toml_str(m['id'])}\n"
            )
    for pf, content in desired_profiles.items():
        statuses.append(atomic_write(pf, content, default_mode=0o600))

    # Clean up stale managed profiles from earlier runs.
    if codex_home.is_dir():
        for p in sorted(codex_home.glob(f"{provider}-*.config.toml")):
            if p not in desired_profiles and is_managed_codex_profile(p):
                statuses.append(remove_file(p))

    return _combine_statuses(statuses), f"{config_path} (+ {len(desired_profiles)} profile(s))"


def build_claude_wrapper(settings_path: Path, models: list[dict]) -> str:
    marker = f"{MANAGED_HEADER_PREFIX} (provider: {provider})"
    model_lines = "\n".join(m["id"] for m in models)
    models_b64 = model_lines.replace("\\", "\\\\").replace("'", "'\"'\"'")
    settings_q = shlex.quote(str(settings_path))
    py_q = shlex.quote(sys.executable or "python3")
    flag_prefix = slugify(provider)
    return f"""#!/usr/bin/env bash
{marker}
set -euo pipefail

SETTINGS_FILE={settings_q}
PYTHON_BIN={py_q}
AVAILABLE_MODELS='{models_b64}'
OVERRIDE_MODEL=""
PASS_ARGS=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --list-{flag_prefix}-models)
      printf '%s\\n' "$AVAILABLE_MODELS"
      exit 0
      ;;
    --{flag_prefix}-model)
      if [[ $# -lt 2 ]]; then
        echo "error: --{flag_prefix}-model requires a model ID" >&2
        exit 1
      fi
      OVERRIDE_MODEL="$2"
      shift 2
      ;;
    --{flag_prefix}-model=*)
      OVERRIDE_MODEL="${{1#*=}}"
      shift
      ;;
    *)
      PASS_ARGS+=("$1")
      shift
      ;;
  esac
done

while IFS= read -r -d '' key && IFS= read -r -d '' val; do
  export "$key=$val"
done < <("$PYTHON_BIN" - "$SETTINGS_FILE" <<'PYLOAD'
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
for k, v in (data.get("env") or {{}}).items():
    sys.stdout.write(f"{{k}}\\0{{v}}\\0")
PYLOAD
)

if [[ -n "$OVERRIDE_MODEL" ]]; then
  export ANTHROPIC_MODEL="$OVERRIDE_MODEL"
  export ANTHROPIC_DEFAULT_SONNET_MODEL="$OVERRIDE_MODEL"
  export ANTHROPIC_DEFAULT_HAIKU_MODEL="$OVERRIDE_MODEL"
  export ANTHROPIC_DEFAULT_OPUS_MODEL="$OVERRIDE_MODEL"
fi

exec claude "${{PASS_ARGS[@]}}"
"""


def is_managed_claude_wrapper(path: Path) -> bool:
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except Exception:
        return False
    marker = f"{MANAGED_HEADER_PREFIX} (provider: {provider})"
    return len(lines) >= 2 and lines[1].strip() == marker


def configure_claude(base_root: str, models: list[dict]) -> tuple[str, str]:
    claude_dir = Path(env.get("CLAUDE_CONFIG_DIR") or (home / ".claude"))
    bin_dir = Path(env.get("XDG_BIN_HOME") or (home / ".local" / "bin"))
    settings_path = claude_dir / f"settings.{provider}.json"
    wrapper_path = bin_dir / f"claude-{provider}"

    if remove_mode:
        statuses = [remove_file(settings_path)]
        if wrapper_path.exists():
            if is_managed_claude_wrapper(wrapper_path):
                statuses.append(remove_file(wrapper_path))
            else:
                statuses.append("unchanged")
        else:
            statuses.append("unchanged")
        return _combine_statuses(statuses), f"{settings_path}, {wrapper_path}"

    primary = models[0]["id"]
    payload = {
        "env": {
            "ANTHROPIC_BASE_URL": base_root,
            "ANTHROPIC_AUTH_TOKEN": api_key,
            "ANTHROPIC_API_KEY": api_key,
            "ANTHROPIC_MODEL": primary,
            "ANTHROPIC_DEFAULT_SONNET_MODEL": primary,
            "ANTHROPIC_DEFAULT_HAIKU_MODEL": primary,
            "ANTHROPIC_DEFAULT_OPUS_MODEL": primary,
        }
    }
    s1 = atomic_write(settings_path, dump_json(payload), default_mode=0o600)
    s2 = atomic_write(wrapper_path, build_claude_wrapper(settings_path, models), default_mode=0o755, make_exec=True)
    return _combine_statuses([s1, s2]), f"{settings_path}, {wrapper_path}"


def _combine_statuses(statuses: list[str]) -> str:
    meaningful = [s for s in statuses if s]
    if not meaningful:
        return "unchanged"
    for key in ("dry-run", "created", "updated", "removed"):
        if any(s.startswith(key) for s in meaningful):
            return next(s for s in meaningful if s.startswith(key))
    return "unchanged"


HANDLERS = {
    "pi": configure_pi,
    "gentle-shell": configure_gentle_shell,
    "hermes": configure_hermes,
    "opencode": configure_opencode,
    "codex": configure_codex,
    "claude-code": configure_claude,
}

base_root, models = discover_models()
if not remove_mode and not models:
    print(
        f"error: no Project Maya models found in {maya_dir} or at {base_root}/v1/models.\n"
        "Start Maya, run ./setup.sh, or pass --model <id> / --all-catalog.",
        file=sys.stderr,
    )
    sys.exit(1)

if remove_mode:
    print(f"Removing managed provider '{provider}'...")
else:
    mode_tag = " (dry-run)" if dry_run else ""
    print(f"Project Maya provider '{provider}' ({provider_name}) -> {base_root}{mode_tag}")
    print(f"Models ({len(models)}): {', '.join(m['id'] for m in models)}")

exit_code = 0
for app in selected_apps():
    if not installed[app]:
        print(f"  [{app:<12}] skipped (not installed)")
        continue
    try:
        status, target = HANDLERS[app](base_root, models)
    except Exception as exc:
        print(f"  [{app:<12}] error: {exc}", file=sys.stderr)
        exit_code = 1
        continue
    if target:
        print(f"  [{app:<12}] {status}: {target}")
    else:
        print(f"  [{app:<12}] {status}")

sys.exit(exit_code)
PY
