#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$SCRIPT_DIR/maya-qwen4-fitq-4.0bpw.json"
BACKUP="$SCRIPT_DIR/maya-qwen4-fitq-4.0bpw.json.bak-original"
RUNNER="$SCRIPT_DIR/run-maya-qwen4-fitq-4.0bpw.sh"

if [[ -x "$SCRIPT_DIR/.venv/bin/python" ]]; then
  PYTHON="$SCRIPT_DIR/.venv/bin/python"
else
  PYTHON="$(command -v python3)"
fi

usage() {
  cat <<'EOF'
Uso: ./maya-ctx-restore.sh [--dry-run] [--restart] [-h|--help]

Restaura la configuración original de 128K (desde maya-qwen4-fitq-4.0bpw.json.bak-original
si existe; en caso contrario, aplica --max-context 131072, --kv q8, --reserve-gb 3.0 y
quita MAYA_Q4_SNAPSHOT_MIB de env).

Opciones:
  --dry-run   Muestra los cambios propuestos sin modificar ningún archivo.
  --restart   Envía SIGTERM al servidor actual, espera a que termine (máx. 25 s) y relanza.
  -h, --help  Muestra esta ayuda.
EOF
}

DRY_RUN=0
RESTART=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      ;;
    --restart)
      RESTART=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: argumento desconocido '$1'." >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

if [[ ! -f "$CONFIG" ]]; then
  echo "Error: no se encontró el archivo de configuración: $CONFIG" >&2
  exit 1
fi

if [[ -z "$PYTHON" || ! -x "$PYTHON" ]]; then
  echo "Error: no se encontró un intérprete de Python ejecutable." >&2
  exit 1
fi

"$PYTHON" - "$CONFIG" "$BACKUP" "$DRY_RUN" <<'PYEOF'
import json
import os
import sys
from pathlib import Path

config_path = Path(sys.argv[1])
backup_path = Path(sys.argv[2])
dry_run = sys.argv[3] == "1"

KV_FLAGS_WITH_VALUE = {"--kv", "--k", "-k", "--v", "-v", "--kv-tail", "--kv-tail-tokens"}

def get_flag_value(args, flag):
    for i in range(len(args) - 1):
        if args[i] == flag:
            return args[i + 1]
    return "(no definido)"

def get_kv_flags(args):
    found = []
    i = 0
    while i < len(args):
        if args[i] in KV_FLAGS_WITH_VALUE:
            found.append(args[i])
            if i + 1 < len(args):
                found.append(args[i + 1])
                i += 2
                continue
        i += 1
    return " ".join(found) if found else "(ninguno)"

def summarize(cfg):
    args = [str(x) for x in (cfg.get("args") or [])]
    env = dict(cfg.get("env") or {})
    return (
        get_flag_value(args, "--max-context"),
        get_kv_flags(args),
        get_flag_value(args, "--reserve-gb"),
        json.dumps(env, ensure_ascii=False) if env else "(vacío)",
    )

cur_cfg = json.loads(config_path.read_text(encoding="utf-8-sig"))
cur_ctx, cur_kv, cur_res, cur_env = summarize(cur_cfg)

if backup_path.exists():
    mode = f"backup ({backup_path.name})"
    raw_out = backup_path.read_text(encoding="utf-8-sig")
    new_cfg = json.loads(raw_out)
    new_ctx, new_kv, new_res, new_env = summarize(new_cfg)
    raw_to_write = backup_path.read_bytes()
else:
    mode = "valores originales por defecto (sin backup)"
    new_cfg = json.loads(json.dumps(cur_cfg))
    old_args = [str(x) for x in (new_cfg.get("args") or [])]
    new_args = []
    i = 0
    while i < len(old_args):
        if old_args[i] in KV_FLAGS_WITH_VALUE:
            i += 2 if i + 1 < len(old_args) else 1
            continue
        new_args.append(old_args[i])
        i += 1

    if "--max-context" in new_args[:-1]:
        idx = new_args.index("--max-context")
        new_args[idx + 1] = "131072"
        new_args[idx + 2 : idx + 2] = ["--kv", "q8"]
    else:
        new_args.extend(["--max-context", "131072", "--kv", "q8"])

    if "--reserve-gb" in new_args[:-1]:
        idx = new_args.index("--reserve-gb")
        new_args[idx + 1] = "3.0"
    else:
        new_args.extend(["--reserve-gb", "3.0"])

    new_cfg["args"] = new_args
    env = new_cfg.get("env")
    if isinstance(env, dict):
        env.pop("MAYA_Q4_SNAPSHOT_MIB", None)
        if not env:
            new_cfg.pop("env", None)

    new_ctx, new_kv, new_res, new_env = summarize(new_cfg)
    raw_to_write = (json.dumps(new_cfg, indent=1, ensure_ascii=False) + "\n").encode("utf-8")

print(f"Origen de restauración: {mode}")
print(f"Config: {config_path}")
print(f"  --max-context: {cur_ctx}  ->  {new_ctx}")
print(f"  KV flags:      {cur_kv}  ->  {new_kv}")
print(f"  --reserve-gb:  {cur_res}  ->  {new_res}")
print(f"  env:           {cur_env}  ->  {new_env}")

if dry_run:
    print("[dry-run] No se modificó ningún archivo.")
    sys.exit(0)

tmp_path = config_path.with_name(f"{config_path.name}.tmp.{os.getpid()}")
tmp_path.write_bytes(raw_to_write)
os.replace(tmp_path, config_path)
print("Configuración restaurada correctamente.")
PYEOF

restart_server() {
  local config_path="$1"
  local runner_path="$2"

  if [[ ! -x "$runner_path" ]]; then
    echo "Error: no se encontró el launcher ejecutable: $runner_path" >&2
    exit 1
  fi

  local pids=()
  while IFS= read -r pid; do
    [[ -n "$pid" ]] && pids+=("$pid")
  done < <("$PYTHON" - "$config_path" <<'PYEOF'
import os
import sys
from pathlib import Path

config_path = sys.argv[1]
proc_dir = Path("/proc")
targets = set()
children_of = {}
cmdlines = {}

for entry in proc_dir.iterdir():
    if not entry.name.isdigit():
        continue
    pid = int(entry.name)
    try:
        raw_cmd = (entry / "cmdline").read_bytes()
        if not raw_cmd:
            continue
        cmd = " ".join(p.decode("utf-8", errors="ignore") for p in raw_cmd.split(b"\0") if p)
        cmdlines[pid] = cmd
        stat = (entry / "stat").read_text(encoding="utf-8", errors="ignore")
        rparen = stat.rfind(")")
        if rparen != -1:
            fields = stat[rparen + 2 :].split()
            ppid = int(fields[1])
            children_of.setdefault(ppid, []).append(pid)
    except OSError:
        continue

for pid, cmd in cmdlines.items():
    if ("serve/server.py" in cmd or "maya.py" in cmd) and config_path in cmd:
        targets.add(pid)
        for ppid, ch in children_of.items():
            if pid in ch and "maya.py" in cmdlines.get(ppid, ""):
                targets.add(ppid)

my_pid = os.getpid()
targets.discard(my_pid)

for pid in sorted(targets):
    print(pid)
PYEOF
)

  if [[ "${#pids[@]}" -gt 0 ]]; then
    echo "Enviando SIGTERM a PID(s): ${pids[*]}"
    kill -TERM "${pids[@]}" 2>/dev/null || true
  else
    echo "No se encontraron procesos activos de maya.py/server.py para esta configuración."
  fi

  local waited=0
  local max_wait=25
  while [[ "$waited" -lt "$max_wait" ]]; do
    local alive
    alive="$("$PYTHON" - <<'PYEOF'
from pathlib import Path
needle = "Qwen4-35B-A3B-FITQ-4.0bpw"
for entry in Path("/proc").iterdir():
    if not entry.name.isdigit():
        continue
    try:
        cmd = (entry / "cmdline").read_bytes().decode("utf-8", errors="ignore")
    except OSError:
        continue
    if "maya-qwen4moe" in cmd and needle in cmd:
        print(entry.name)
PYEOF
)"
    if [[ -z "$alive" ]]; then
      break
    fi
    sleep 1
    waited=$((waited + 1))
  done

  if [[ "$waited" -ge "$max_wait" ]]; then
    echo "Error: maya-qwen4moe sigue activo tras ${max_wait} s. Abortando reinicio para no matarlo a la fuerza." >&2
    exit 1
  fi

  echo "Iniciando servidor con: $runner_path"
  exec "$runner_path"
}

if [[ "$DRY_RUN" -eq 0 ]]; then
  if [[ "$RESTART" -eq 1 ]]; then
    restart_server "$CONFIG" "$RUNNER"
  else
    echo ""
    echo "Para aplicar la restauración:"
    echo "  1) Detén la terminal donde corre Maya (Ctrl+C) y ejecuta: ./run-maya-qwen4-fitq-4.0bpw.sh"
    echo "  2) O bien ejecuta: ./maya-ctx-restore.sh --restart"
  fi
fi
