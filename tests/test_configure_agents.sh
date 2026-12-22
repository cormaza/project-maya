#!/usr/bin/env bash
# Automated test suite for configure-agents.sh
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_ROOT/configure-agents.sh"

# Ensure tests are hermetically isolated from host XDG / agent env vars.
unset XDG_CONFIG_HOME XDG_BIN_HOME HERMES_HOME PI_CODING_AGENT_DIR GENTLE_SHELL_HOME CODEX_HOME CLAUDE_CONFIG_DIR

FAILS=0
PASSES=0

pass() {
  echo "PASS: $1"
  PASSES=$((PASSES + 1))
}

fail() {
  echo "FAIL: $1" >&2
  FAILS=$((FAILS + 1))
}

assert_eq() {
  local label="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$label"
  else
    fail "$label (expected '$expected', got '$actual')"
  fi
}

assert_contains() {
  local label="$1" needle="$2" haystack="$3"
  if grep -qF -- "$needle" <<<"$haystack"; then
    pass "$label"
  else
    fail "$label (missing '$needle')"
  fi
}

assert_not_exists() {
  local label="$1" path="$2"
  if [[ ! -e "$path" ]]; then
    pass "$label"
  else
    fail "$label (expected '$path' not to exist)"
  fi
}

assert_exists() {
  local label="$1" path="$2"
  if [[ -e "$path" ]]; then
    pass "$label"
  else
    fail "$label (expected '$path' to exist)"
  fi
}

assert_mode() {
  local label="$1" expected="$2" path="$3"
  local actual
  actual="$(stat -c '%a' "$path")"
  assert_eq "$label" "$expected" "$actual"
}

TMP_BASE="$(mktemp -d)"
trap 'rm -rf "$TMP_BASE"' EXIT

# Helper: create a minimal PATH dir containing python3 + basic utils (without any agent CLIs).
make_empty_path() {
  local bin_dir="$1"
  mkdir -p "$bin_dir"
  ln -s "$(command -v python3)" "$bin_dir/python3"
  ln -s "$(command -v bash)" "$bin_dir/bash"
  ln -s "$(command -v env)" "$bin_dir/env"
  ln -s "$(command -v dirname)" "$bin_dir/dirname"
}

# Helper: create fake agent binaries.
make_all_bins() {
  local bin_dir="$1"
  make_empty_path "$bin_dir"
  for app in pi gentle-shell hermes opencode codex claude; do
    cat >"$bin_dir/$app" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$bin_dir/$app"
  done
}

# Helper: create a synthetic Maya dir with one config.
make_maya_dir() {
  local dir="$1"
  mkdir -p "$dir"
  cat >"$dir/maya-qwen4.json" <<'EOF'
{
  "model_name": "qwen4-35b-a3b",
  "port": 18080,
  "args": ["--serve", "--max-context", "131072", "--mmproj", "/tmp/mmproj.gguf"],
  "installer": {"vision": "F16"}
}
EOF
}

# Helper: seed pre-existing user defaults in a sandbox HOME.
seed_home() {
  local h="$1"
  mkdir -p \
    "$h/.pi/agent" \
    "$h/.local/share/gentle-shell/install/agent" \
    "$h/.local/share/gentle-shell/install/config" \
    "$h/.hermes" \
    "$h/.config/opencode" \
    "$h/.codex" \
    "$h/.claude" \
    "$h/.local/bin"

  cat >"$h/.pi/agent/settings.json" <<'EOF'
{
  "defaultProvider": "anthropic",
  "defaultModel": "claude-sonnet-4"
}
EOF
  cat >"$h/.pi/agent/models.json" <<'EOF'
{
  "$schema": "https://pi.dev/schemas/models.schema.json",
  "providers": {
    "other": {
      "baseUrl": "http://localhost:9999/v1",
      "api": "openai-completions",
      "models": [{"id": "other-model"}]
    }
  }
}
EOF

  cat >"$h/.local/share/gentle-shell/install/installation.json" <<EOF
{"Agent": "$h/.local/share/gentle-shell/install/agent"}
EOF
  cat >"$h/.local/share/gentle-shell/install/agent/settings.json" <<'EOF'
{
  "defaultProvider": "antigravity-acp",
  "defaultModel": "gemini-4-neon"
}
EOF
  cat >"$h/.local/share/gentle-shell/install/config/models.json" <<'EOF'
{
  "orchestrator": {"model": "antigravity-acp/gemini-4-neon"}
}
EOF

  cat >"$h/.hermes/config.yaml" <<'EOF'
model:
  default: anthropic/claude-sonnet-4
  provider: anthropic
  base_url: ''
providers:
  other:
    name: Other
    base_url: http://localhost:9000/v1
    model: other-model
EOF
  chmod 600 "$h/.hermes/config.yaml"

  cat >"$h/.config/opencode/opencode.json" <<'EOF'
{
  "$schema": "https://opencode.ai/config.json",
  "model": "anthropic/claude-sonnet-4",
  "update": "disable",
  "providers": {
    "other": {
      "name": "Other",
      "package": "@ai-sdk/openai-compatible",
      "settings": {"baseURL": "http://localhost:9000/v1"}
    }
  }
}
EOF

  cat >"$h/.codex/config.toml" <<'EOF'
model = "gpt-5"
model_provider = "openai"

[model_providers.other]
name = "Other"
base_url = "http://localhost:9000/v1"
wire_api = "responses"

[model_providers.maya]
name = "Old Maya"
base_url = "http://localhost:7777/v1"
wire_api = "responses"

[model_providers.maya.http_headers]
X-Old = "1"
EOF

  cat >"$h/.claude/settings.json" <<'EOF'
{
  "permissions": {"allow": ["mcp__codegraph__*"]},
  "hooks": {"UserPromptSubmit": []}
}
EOF
}

# ============================================================================
# Test 1: Uninstalled apps are skipped (even when ~/.codex and ~/.claude exist)
# ============================================================================
T1="$TMP_BASE/t1"
T1_HOME="$T1/home"
T1_BIN="$T1/bin"
T1_MAYA="$T1/maya"
make_empty_path "$T1_BIN"
make_maya_dir "$T1_MAYA"
mkdir -p "$T1_HOME/.codex" "$T1_HOME/.claude" "$T1_HOME/.pi/agent" "$T1_HOME/.hermes" "$T1_HOME/.config/opencode"

OUT1="$(HOME="$T1_HOME" PATH="$T1_BIN" bash "$SCRIPT" --maya-dir "$T1_MAYA" --no-probe)"
for app in pi gentle-shell hermes opencode codex claude-code; do
  assert_contains "t1 skips $app" "[$app" "$OUT1"
done
assert_not_exists "t1 no pi models.json" "$T1_HOME/.pi/agent/models.json"
assert_not_exists "t1 no hermes config.yaml" "$T1_HOME/.hermes/config.yaml"
assert_not_exists "t1 no opencode.json" "$T1_HOME/.config/opencode/opencode.json"
assert_not_exists "t1 no codex config.toml" "$T1_HOME/.codex/config.toml"
assert_not_exists "t1 no claude settings.maya.json" "$T1_HOME/.claude/settings.maya.json"
assert_not_exists "t1 no claude-maya wrapper" "$T1_HOME/.local/bin/claude-maya"

# ============================================================================
# Test 2: All 6 apps configured, defaults preserved, permissions kept
# ============================================================================
T2="$TMP_BASE/t2"
T2_HOME="$T2/home"
T2_BIN="$T2/bin"
T2_MAYA="$T2/maya"
make_all_bins "$T2_BIN"
make_maya_dir "$T2_MAYA"
seed_home "$T2_HOME"

# Capture hashes of files that must NEVER be touched
ORIG_PI_SETTINGS_SHA="$(sha256sum "$T2_HOME/.pi/agent/settings.json" | awk '{print $1}')"
ORIG_GS_SETTINGS_SHA="$(sha256sum "$T2_HOME/.local/share/gentle-shell/install/agent/settings.json" | awk '{print $1}')"
ORIG_GS_CONFIG_MODELS_SHA="$(sha256sum "$T2_HOME/.local/share/gentle-shell/install/config/models.json" | awk '{print $1}')"
ORIG_CLAUDE_SETTINGS_SHA="$(sha256sum "$T2_HOME/.claude/settings.json" | awk '{print $1}')"

HOME="$T2_HOME" PATH="$T2_BIN" bash "$SCRIPT" --maya-dir "$T2_MAYA" --no-probe >/dev/null

# Untouched files
assert_eq "t2 pi settings.json untouched" "$ORIG_PI_SETTINGS_SHA" "$(sha256sum "$T2_HOME/.pi/agent/settings.json" | awk '{print $1}')"
assert_eq "t2 gentle-shell agent/settings.json untouched" "$ORIG_GS_SETTINGS_SHA" "$(sha256sum "$T2_HOME/.local/share/gentle-shell/install/agent/settings.json" | awk '{print $1}')"
assert_eq "t2 gentle-shell config/models.json untouched" "$ORIG_GS_CONFIG_MODELS_SHA" "$(sha256sum "$T2_HOME/.local/share/gentle-shell/install/config/models.json" | awk '{print $1}')"
assert_eq "t2 claude settings.json untouched" "$ORIG_CLAUDE_SETTINGS_SHA" "$(sha256sum "$T2_HOME/.claude/settings.json" | awk '{print $1}')"

# Permissions preserved
assert_mode "t2 hermes config.yaml mode 600" "600" "$T2_HOME/.hermes/config.yaml"
assert_mode "t2 gentle-shell agent/models.json mode 600" "600" "$T2_HOME/.local/share/gentle-shell/install/agent/models.json"
assert_mode "t2 claude-maya wrapper mode 755" "755" "$T2_HOME/.local/bin/claude-maya"

# Validate contents of all 6 configs
python3 - "$T2_HOME" <<'PY'
import json, pathlib, sys, tomllib, yaml

h = pathlib.Path(sys.argv[1])

pi = json.loads((h / ".pi/agent/models.json").read_text())
assert "other" in pi["providers"], "pi lost other provider"
m = pi["providers"]["maya"]
assert m["baseUrl"] == "http://127.0.0.1:18080/v1"
assert m["models"][0]["id"] == "qwen4-35b-a3b"
assert m["models"][0]["input"] == ["text", "image"]
assert m["models"][0]["contextWindow"] == 131072
assert m["models"][0]["maxTokens"] == 32768

gs = json.loads((h / ".local/share/gentle-shell/install/agent/models.json").read_text())
assert gs["providers"]["maya"]["models"][0]["id"] == "qwen4-35b-a3b"

hm = yaml.safe_load((h / ".hermes/config.yaml").read_text())
assert hm["model"]["default"] == "anthropic/claude-sonnet-4"
assert hm["model"]["provider"] == "anthropic"
assert "other" in hm["providers"]
assert hm["providers"]["maya"]["base_url"] == "http://127.0.0.1:18080/v1"
assert hm["providers"]["maya"]["api_mode"] == "chat_completions"
assert "qwen4-35b-a3b" in hm["providers"]["maya"]["models"]
assert "api_key" not in hm["providers"]["maya"]

oc = json.loads((h / ".config/opencode/opencode.json").read_text())
assert oc["model"] == "anthropic/claude-sonnet-4"
assert "other" in oc["providers"]
om = oc["providers"]["maya"]
assert om["package"] == "@ai-sdk/openai-compatible"
assert om["settings"]["baseURL"] == "http://127.0.0.1:18080/v1"
assert om["models"]["qwen4-35b-a3b"]["limit"]["context"] == 131072
assert om["models"]["qwen4-35b-a3b"]["capabilities"]["input"] == ["text", "image"]

cx = tomllib.loads((h / ".codex/config.toml").read_text())
assert cx["model"] == "gpt-5"
assert cx["model_provider"] == "openai"
assert "other" in cx["model_providers"]
assert cx["model_providers"]["maya"]["base_url"] == "http://127.0.0.1:18080/v1"
assert cx["model_providers"]["maya"]["wire_api"] == "responses"
assert cx["model_providers"]["maya"]["requires_openai_auth"] is False
assert "http_headers" not in cx["model_providers"]["maya"]

cp = tomllib.loads((h / ".codex/maya.config.toml").read_text())
assert cp["model_provider"] == "maya"
assert cp["model"] == "qwen4-35b-a3b"

cl = json.loads((h / ".claude/settings.maya.json").read_text())
assert cl["env"]["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:18080"
assert cl["env"]["ANTHROPIC_MODEL"] == "qwen4-35b-a3b"
print("ALL PYTHON ASSERTIONS PASSED (T2)")
PY
pass "t2 all 6 configs valid and preserve defaults"

# ============================================================================
# Test 3: Idempotency
# ============================================================================
HASH_FILES=(
  "$T2_HOME/.pi/agent/models.json"
  "$T2_HOME/.local/share/gentle-shell/install/agent/models.json"
  "$T2_HOME/.hermes/config.yaml"
  "$T2_HOME/.config/opencode/opencode.json"
  "$T2_HOME/.codex/config.toml"
  "$T2_HOME/.codex/maya.config.toml"
  "$T2_HOME/.claude/settings.maya.json"
  "$T2_HOME/.local/bin/claude-maya"
)
BEFORE_HASHES="$(sha256sum "${HASH_FILES[@]}")"
OUT3="$(HOME="$T2_HOME" PATH="$T2_BIN" bash "$SCRIPT" --maya-dir "$T2_MAYA" --no-probe)"
AFTER_HASHES="$(sha256sum "${HASH_FILES[@]}")"

assert_eq "t3 hashes identical on second run" "$BEFORE_HASHES" "$AFTER_HASHES"
for app in pi gentle-shell hermes opencode codex claude-code; do
  if grep -E "^\s*\[$app\s*\]\s+unchanged" <<<"$OUT3" >/dev/null; then
    pass "t3 $app reported unchanged"
  else
    fail "t3 $app did not report unchanged"
  fi
done

# ============================================================================
# Test 4: --dry-run writes nothing
# ============================================================================
T4="$TMP_BASE/t4"
T4_HOME="$T4/home"
T4_BIN="$T4/bin"
T4_MAYA="$T4/maya"
make_all_bins "$T4_BIN"
make_maya_dir "$T4_MAYA"
mkdir -p "$T4_HOME/.local/share/gentle-shell/install/agent"

OUT4="$(HOME="$T4_HOME" PATH="$T4_BIN" bash "$SCRIPT" --maya-dir "$T4_MAYA" --no-probe --dry-run)"
assert_contains "t4 output says dry-run" "dry-run" "$OUT4"
assert_not_exists "t4 no pi models.json" "$T4_HOME/.pi/agent/models.json"
assert_not_exists "t4 no hermes config.yaml" "$T4_HOME/.hermes/config.yaml"
assert_not_exists "t4 no opencode.json" "$T4_HOME/.config/opencode/opencode.json"
assert_not_exists "t4 no codex config.toml" "$T4_HOME/.codex/config.toml"
assert_not_exists "t4 no claude settings.maya.json" "$T4_HOME/.claude/settings.maya.json"

# ============================================================================
# Test 5: Multiple models + --model + --all-catalog
# ============================================================================
HOME="$T2_HOME" PATH="$T2_BIN" bash "$SCRIPT" --maya-dir "$T2_MAYA" --no-probe --model custom-test-model --all-catalog >/dev/null
assert_exists "t5 codex per-model profile created" "$T2_HOME/.codex/maya-custom-test-model.config.toml"
assert_exists "t5 codex catalog profile created" "$T2_HOME/.codex/maya-glm-5-3-flash.config.toml"
MODELS_LIST="$(HOME="$T2_HOME" PATH="$T2_BIN" "$T2_HOME/.local/bin/claude-maya" --list-maya-models)"
assert_contains "t5 claude-maya lists qwen4-35b-a3b" "qwen4-35b-a3b" "$MODELS_LIST"
assert_contains "t5 claude-maya lists custom-test-model" "custom-test-model" "$MODELS_LIST"
assert_contains "t5 claude-maya lists glm-5.3-flash" "glm-5.3-flash" "$MODELS_LIST"

# ============================================================================
# Test 6: --remove cleans up managed entries/profiles/wrappers only
# ============================================================================
HOME="$T2_HOME" PATH="$T2_BIN" bash "$SCRIPT" --maya-dir "$T2_MAYA" --remove >/dev/null
assert_not_exists "t6 codex primary profile removed" "$T2_HOME/.codex/maya.config.toml"
assert_not_exists "t6 codex per-model profile removed" "$T2_HOME/.codex/maya-custom-test-model.config.toml"
assert_not_exists "t6 claude settings.maya.json removed" "$T2_HOME/.claude/settings.maya.json"
assert_not_exists "t6 claude-maya wrapper removed" "$T2_HOME/.local/bin/claude-maya"

python3 - "$T2_HOME" <<'PY'
import json, pathlib, sys, tomllib, yaml

h = pathlib.Path(sys.argv[1])
pi = json.loads((h / ".pi/agent/models.json").read_text())
assert "maya" not in pi["providers"] and "other" in pi["providers"]

gs = json.loads((h / ".local/share/gentle-shell/install/agent/models.json").read_text())
assert "maya" not in gs.get("providers", {})

hm = yaml.safe_load((h / ".hermes/config.yaml").read_text())
assert "maya" not in hm["providers"] and "other" in hm["providers"]
assert hm["model"]["default"] == "anthropic/claude-sonnet-4"

oc = json.loads((h / ".config/opencode/opencode.json").read_text())
assert "maya" not in oc["providers"] and "other" in oc["providers"]
assert oc["model"] == "anthropic/claude-sonnet-4"

cx = tomllib.loads((h / ".codex/config.toml").read_text())
assert "maya" not in cx["model_providers"] and "other" in cx["model_providers"]
assert cx["model"] == "gpt-5"
print("ALL PYTHON ASSERTIONS PASSED (T6)")
PY
pass "t6 --remove cleanly removes maya while preserving defaults and other providers"

echo ""
echo "Summary: $PASSES passed, $FAILS failed"
[[ "$FAILS" -eq 0 ]]
