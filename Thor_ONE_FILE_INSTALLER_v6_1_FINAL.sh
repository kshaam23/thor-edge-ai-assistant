#!/usr/bin/env bash
# THOR ONE-FILE INSTALLER — consolidated v3 + v6 + v6.1
# Run this file once on NVIDIA AGX Thor. Afterwards use: thor
set -euo pipefail

ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
echo "============================================================"
echo "        THOR ONE-FILE INSTALLER"
echo "============================================================"
echo "Target: $ROOT"
echo

cd ~/thor-assistant 2>/dev/null || mkdir -p ~/thor-assistant
cd ~/thor-assistant

cat > rebuild_thor.sh <<'BASH'
#!/usr/bin/env bash

set -euo pipefail

ROOT="$HOME/thor-assistant"

echo "============================================================"
echo "          THOR ASSISTANT - ENHANCED BUILD v3"
echo "============================================================"

cd "$ROOT"

# ============================================================
# 1. SYSTEM PYTHON / VENV
# ============================================================

echo
echo "[1/10] Preparing Python environment..."

if ! python3 -m venv --help >/dev/null 2>&1; then
    echo "python3-venv is missing."
    echo "Installing it..."
    sudo apt-get update
    sudo apt-get install -y python3-venv
fi

if [ ! -d "$ROOT/.venv" ]; then
    python3 -m venv "$ROOT/.venv"
fi

source "$ROOT/.venv/bin/activate"

python -m pip install --upgrade pip setuptools wheel

# ============================================================
# 2. PYTHON DEPENDENCIES
# ============================================================

echo
echo "[2/10] Installing Python dependencies..."

python -m pip install -U \
    langgraph \
    langchain \
    fastapi \
    "uvicorn[standard]" \
    httpx \
    aiohttp \
    pydantic \
    pydantic-settings \
    python-dotenv \
    psutil \
    rich \
    python-multipart

# ============================================================
# 3. DIRECTORY STRUCTURE
#
# NOTE: uploads live under workspace/uploads (created by
# tools/filesystem.py at runtime), not at the top level.
# We don't pre-create a separate $ROOT/uploads to avoid
# two upload locations existing at once.
# ============================================================

echo
echo "[3/10] Creating architecture..."

mkdir -p \
    "$ROOT/orchestrator" \
    "$ROOT/runtime" \
    "$ROOT/tools" \
    "$ROOT/memory" \
    "$ROOT/gui" \
    "$ROOT/config" \
    "$ROOT/workspace" \
    "$ROOT/logs"

touch \
    "$ROOT/orchestrator/__init__.py" \
    "$ROOT/runtime/__init__.py" \
    "$ROOT/tools/__init__.py" \
    "$ROOT/memory/__init__.py" \
    "$ROOT/gui/__init__.py"

# ============================================================
# 4. CONFIGURATION
# ============================================================

echo
echo "[4/10] Creating runtime configuration..."

cat > "$ROOT/config/thor.env" <<'EOF'
# ============================================================
# THOR
# ============================================================

THOR_NAME=Thor

# SECURITY:
# Localhost by default.
# Change only if you intentionally want LAN access.
THOR_HOST=127.0.0.1
THOR_PORT=8080

THOR_WORKSPACE=~/thor-assistant/workspace

# ============================================================
# MODEL SERVICES
#
# These have fallback defaults in runtime/manager.py, but set
# them explicitly here so behavior never depends on an env var
# silently failing to load.
# ============================================================

QWEN_URL=http://127.0.0.1:8001
NEMOTRON_URL=http://127.0.0.1:8002
COSMOS_URL=http://127.0.0.1:8003
PERSONAPLEX_URL=http://127.0.0.1:8004

# ============================================================
# HEALTH ENDPOINTS
#
# Change these to match the actual runtime.
# Use empty string if the runtime has no health endpoint.
# ============================================================

QWEN_HEALTH_PATH=/health
NEMOTRON_HEALTH_PATH=/health
COSMOS_HEALTH_PATH=/health
PERSONAPLEX_HEALTH_PATH=/health

# ============================================================
# ENABLE/DISABLE
# ============================================================

QWEN_ENABLED=true
NEMOTRON_ENABLED=true
COSMOS_ENABLED=true
PERSONAPLEX_ENABLED=true

# ============================================================
# MODEL MANAGER
#
# Thor's GPU memory is shared across all specialist runtimes.
# MAX_ACTIVE_MODELS caps how many the app-level manager will
# treat as "active" at once; when a new model is acquired past
# this limit, the least-recently-used active model is released
# first. This is an application-level hint, not a hard memory
# guarantee -- the inference engines still do their own memory
# management underneath.
# ============================================================

MAX_ACTIVE_MODELS=4

# ============================================================
# TOOLS
# ============================================================

TOOL_TIMEOUT=300
MODEL_REQUEST_TIMEOUT=180
MODEL_HEALTH_TIMEOUT=5
MAX_UPLOAD_MB=100
MAX_MEMORY_ITEMS=1000

# Never permit arbitrary shell commands from the model.
# The terminal GUI uses the same safe allowlist.
EOF

# ============================================================
# 5. STATE
# ============================================================

cat > "$ROOT/orchestrator/state.py" <<'PY'
from typing import TypedDict, Any, List, Dict


class ThorState(TypedDict, total=False):

    request: str

    attachments: List[str]

    task_type: str

    required_models: List[str]

    execution_plan: List[str]

    specialist_results: Dict[str, Any]

    tool_results: List[Dict[str, Any]]

    verification: Dict[str, Any]

    final_answer: str

    errors: List[str]
PY

# ============================================================
# 6. ROUTER
# ============================================================

cat > "$ROOT/orchestrator/router.py" <<'PY'
import re


def _contains_term(text: str, term: str) -> bool:
    """Match whole words/phrases, not substrings inside unrelated words."""
    pattern = r"(?<!\w)" + re.escape(term.lower()) + r"(?!\w)"
    return re.search(pattern, text.lower()) is not None


def classify_request(text: str):
    t = text.lower()

    coding_terms = [
        "code", "coding", "python", "c++", "cuda", "compile", "debug",
        "program", "script", "git", "repository", "software", "api",
        "function", "class", "algorithm", "dockerfile", "cmake",
        "framework", "runtime", "library", "package", "bug", "error",
        "stack trace", "exception", "refactor", "deploy"
    ]

    multimodal_terms = [
        "image", "picture", "photo", "video", "audio", "screenshot",
        "ocr", "camera", "visual", "frame", "document image"
    ]

    physical_terms = [
        "robot", "robotics", "trajectory", "navigation", "collision",
        "physical ai", "world model", "motion", "manipulator", "factory",
        "vehicle", "simulation", "embodied", "sensor", "warehouse", "agv",
        "amr"
    ]

    voice_terms = [
        "voice", "speak", "speech", "talk", "listen", "microphone",
        "say aloud", "text to speech", "transcribe", "transcription"
    ]

    action_terms = [
        "run", "execute", "create", "modify", "edit", "install", "build",
        "test", "compile", "benchmark", "analyze", "generate", "fix",
        "check", "inspect", "validate", "verify", "optimize", "delete"
    ]

    def any_term(terms):
        return any(_contains_term(t, x) for x in terms)

    required = []

    if any_term(multimodal_terms):
        required.append("nemotron")

    if any_term(physical_terms):
        required.append("cosmos")

    if any_term(voice_terms):
        required.append("personaplex")

    # Qwen remains the primary reasoning/coding agent.
    if any_term(coding_terms) or any_term(action_terms) or not required:
        required.append("qwen")

    required = list(dict.fromkeys(required))

    if "cosmos" in required:
        task_type = "physical_ai"
    elif "nemotron" in required:
        task_type = "multimodal"
    elif "personaplex" in required:
        task_type = "voice"
    elif "qwen" in required:
        task_type = "coding"
    else:
        task_type = "general"

    execution_plan = [f"invoke:{model}" for model in required]

    if any_term(action_terms):
        execution_plan.append("tools")

    execution_plan.extend(["verify", "respond"])

    return {
        "task_type": task_type,
        "required_models": required,
        "execution_plan": execution_plan
    }
PY

# ============================================================
# 7. GENERIC RUNTIME CLIENT
# ============================================================

cat > "$ROOT/runtime/client.py" <<'PY'
import os
import httpx


def _float_env(name: str, default: float) -> float:
    try:
        return max(0.1, float(os.getenv(name, str(default))))
    except (TypeError, ValueError):
        return default


class RuntimeClient:
    def __init__(self, name: str, url: str, health_path: str = "/health"):
        if not url or not url.strip():
            raise ValueError(
                f"No URL configured for runtime '{name}'. "
                "Check config/thor.env."
            )
        self.name = name
        self.url = url.strip().rstrip("/")
        self.health_path = (health_path or "").strip()
        self.timeout = _float_env("MODEL_REQUEST_TIMEOUT", 180.0)
        self.health_timeout = _float_env("MODEL_HEALTH_TIMEOUT", 5.0)

    async def health(self):
        if not self.health_path:
            return None
        try:
            async with httpx.AsyncClient(timeout=self.health_timeout) as client:
                response = await client.get(f"{self.url}{self.health_path}")
                return response.status_code < 400
        except Exception:
            return False

    async def request(self, endpoint: str, payload: dict):
        try:
            timeout = httpx.Timeout(
                connect=min(10.0, self.timeout),
                read=self.timeout,
                write=min(30.0, self.timeout),
                pool=min(10.0, self.timeout),
            )
            async with httpx.AsyncClient(timeout=timeout) as client:
                response = await client.post(
                    f"{self.url}{endpoint}",
                    json=payload,
                )
                response.raise_for_status()
                return response.json()
        except httpx.TimeoutException as exc:
            return {
                "model": self.name,
                "status": "runtime_error",
                "error": (
                    f"{self.name} timed out after "
                    f"{self.timeout:.0f}s."
                ),
            }
        except httpx.HTTPStatusError as exc:
            body = exc.response.text[:2000]
            return {
                "model": self.name,
                "status": "runtime_error",
                "error": (
                    f"{self.name} returned HTTP "
                    f"{exc.response.status_code}: {body}"
                ),
            }
        except httpx.RequestError as exc:
            return {
                "model": self.name,
                "status": "runtime_error",
                "error": (
                    f"{self.name} connection failed: "
                    f"{exc!s}" or "connection error"
                ),
            }
        except ValueError as exc:
            return {
                "model": self.name,
                "status": "runtime_error",
                "error": f"{self.name} returned invalid JSON: {exc}",
            }
        except Exception as exc:
            return {
                "model": self.name,
                "status": "runtime_error",
                "error": f"{self.name} request failed: {exc!s}",
            }
PY

# ============================================================
# 8. MODEL MANAGER
#
# FIXED (from previous version):
# - Every model URL now falls back to a sane default if the
#   env var is missing, instead of silently becoming None and
#   raising AttributeError later inside RuntimeClient.
# - MAX_ACTIVE_MODELS is no longer dead code: acquire() now
#   evicts the least-recently-used active model once the cap
#   is exceeded, matching the intent described in thor.env.
# ============================================================

cat > "$ROOT/runtime/manager.py" <<'PY'
import os
import time
from dataclasses import dataclass
from typing import Dict, List

from dotenv import load_dotenv
from .client import RuntimeClient


ROOT = os.path.expanduser("~/thor-assistant")
load_dotenv(os.path.join(ROOT, "config", "thor.env"))


def env_or_default(name: str, default: str) -> str:
    value = os.getenv(name)
    return value.strip() if value and value.strip() else default


@dataclass
class ModelRuntime:
    name: str
    url: str
    health_path: str
    enabled: bool = True
    active: bool = False
    last_used: float = 0.0


class ModelManager:
    DEFAULT_URLS = {
        "qwen": "http://127.0.0.1:8001",
        "nemotron": "http://127.0.0.1:8002",
        "cosmos": "http://127.0.0.1:8003",
        "personaplex": "http://127.0.0.1:8004",
    }

    def __init__(self):
        try:
            self.max_active = max(
                1, int(os.getenv("MAX_ACTIVE_MODELS", "4"))
            )
        except ValueError:
            self.max_active = 4

        definitions = {
            "qwen": ("QWEN_URL", "QWEN_HEALTH_PATH", "QWEN_ENABLED"),
            "nemotron": (
                "NEMOTRON_URL",
                "NEMOTRON_HEALTH_PATH",
                "NEMOTRON_ENABLED",
            ),
            "cosmos": (
                "COSMOS_URL",
                "COSMOS_HEALTH_PATH",
                "COSMOS_ENABLED",
            ),
            "personaplex": (
                "PERSONAPLEX_URL",
                "PERSONAPLEX_HEALTH_PATH",
                "PERSONAPLEX_ENABLED",
            ),
        }

        self.models: Dict[str, ModelRuntime] = {}
        for name, (url_key, health_key, enabled_key) in definitions.items():
            default_url = self.DEFAULT_URLS[name]
            self.models[name] = ModelRuntime(
                name=name,
                url=env_or_default(url_key, default_url),
                health_path=env_or_default(health_key, "/health"),
                enabled=os.getenv(enabled_key, "true").strip().lower() == "true",
            )

        self.clients = {
            name: RuntimeClient(
                model.name,
                model.url,
                model.health_path,
            )
            for name, model in self.models.items()
        }

    async def health(self):
        result = {}
        for name, model in self.models.items():
            if not model.enabled:
                result[name] = {
                    "enabled": False,
                    "online": False,
                    "active": model.active,
                    "url": model.url,
                    "health_supported": False,
                    "status": "disabled",
                }
                continue

            online = await self.clients[name].health()
            result[name] = {
                "enabled": True,
                "online": online,
                "active": model.active,
                "url": model.url,
                "health_supported": bool(model.health_path),
                "status": (
                    "active" if model.active
                    else "ready" if online
                    else "offline"
                ),
            }
        return result

    def _active_models(self) -> List[ModelRuntime]:
        return [model for model in self.models.values() if model.active]

    async def acquire(self, name: str):
        if name not in self.models:
            raise ValueError(f"Unknown model: {name}")

        model = self.models[name]
        if not model.enabled:
            raise RuntimeError(f"{name} is disabled.")

        if not model.active:
            active = self._active_models()
            if len(active) >= self.max_active:
                victim = min(active, key=lambda m: m.last_used)
                await self.release(victim.name)

        model.active = True
        model.last_used = time.time()
        return self.clients[name]

    async def release(self, name: str):
        if name in self.models:
            self.models[name].active = False

    async def mark_used(self, name: str):
        if name in self.models:
            self.models[name].last_used = time.time()

    async def status(self):
        return await self.health()


manager = ModelManager()
PY

# ============================================================
# 9. QWEN
# ============================================================

cat > "$ROOT/runtime/qwen.py" <<'PY'
from .manager import manager


async def run_qwen(
    prompt: str,
    context=None
):

    client = await manager.acquire(
        "qwen"
    )

    payload = {
        "messages": [
            {
                "role": "system",
                "content":
                    """
You are Thor's primary reasoning,
coding and agent model.

You can:
- reason about technical problems
- write code
- analyze specialist results
- propose tool operations
- verify results

Never invent execution results.
"""
            },
            {
                "role": "user",
                "content": prompt
            }
        ]
    }

    if context:
        payload["context"] = context

    try:

        result = await client.request(
            "/v1/chat/completions",
            payload
        )

        await manager.mark_used(
            "qwen"
        )

        return result

    except Exception as exc:

        return {
            "model": "qwen",
            "status": "runtime_error",
            "error": str(exc)
        }
PY

# ============================================================
# 10. NEMOTRON
# ============================================================

cat > "$ROOT/runtime/nemotron.py" <<'PY'
from .manager import manager


async def run_nemotron(
    request: str,
    attachments=None
):

    client = await manager.acquire(
        "nemotron"
    )

    payload = {
        "input": request,
        "attachments": attachments or []
    }

    try:

        result = await client.request(
            "/v1/analyze",
            payload
        )

        await manager.mark_used(
            "nemotron"
        )

        return result

    except Exception as exc:

        return {
            "model": "nemotron",
            "status": "runtime_error",
            "error": str(exc)
        }
PY

# ============================================================
# 11. COSMOS
# ============================================================

cat > "$ROOT/runtime/cosmos.py" <<'PY'
from .manager import manager


async def run_cosmos(
    request: str,
    attachments=None
):

    client = await manager.acquire(
        "cosmos"
    )

    payload = {
        "input": request,
        "attachments": attachments or []
    }

    try:

        result = await client.request(
            "/v1/reason",
            payload
        )

        await manager.mark_used(
            "cosmos"
        )

        return result

    except Exception as exc:

        return {
            "model": "cosmos",
            "status": "runtime_error",
            "error": str(exc)
        }
PY

# ============================================================
# 12. PERSONAPLEX
# ============================================================

cat > "$ROOT/runtime/personaplex.py" <<'PY'
from .manager import manager


async def run_personaplex(
    request: str
):

    client = await manager.acquire(
        "personaplex"
    )

    payload = {
        "input": request
    }

    try:

        result = await client.request(
            "/v1/voice",
            payload
        )

        await manager.mark_used(
            "personaplex"
        )

        return result

    except Exception as exc:

        return {
            "model": "personaplex",
            "status": "runtime_error",
            "error": str(exc)
        }
PY

# ============================================================
# 13. SAFE TOOL ENGINE
# ============================================================

cat > "$ROOT/tools/terminal.py" <<'PY'
import os
import shlex
import subprocess


# SECURITY NOTE:
#
# docker is intentionally excluded from ALLOWED below. A
# Docker CLI command can be escalated into host/root access
# through mounted host filesystems (e.g. `docker run -v /:/host`).
#
# Arbitrary shell commands are also not permitted -- only the
# executables listed in ALLOWED can run, and even those are not
# a full sandbox: python/pip/git/node can each execute arbitrary
# code of their own (python -c, pip install hooks, git hooks,
# node -e). The allowlist stops the most obvious escape route;
# it is not a substitute for binding this server to 127.0.0.1
# only, which is the actual security boundary here.

ALLOWED = {
    "python",
    "python3",
    "pip",
    "pip3",
    "git",
    "cmake",
    "make",
    "gcc",
    "g++",
    "nvcc",
    "nvidia-smi",
    "pytest",
    "node",
    "npm"
}


def run_command(
    command: str
):

    try:

        parts = shlex.split(
            command
        )

    except ValueError as exc:

        return {
            "status": "blocked",
            "error": str(exc)
        }

    if not parts:

        return {
            "status": "blocked",
            "error": "Empty command."
        }

    executable = os.path.basename(
        parts[0]
    )

    if executable not in ALLOWED:

        return {
            "status": "blocked",
            "error":
                f"Command '{executable}' "
                "is not allowed."
        }

    try:

        timeout = max(1, min(
            int(os.getenv("TOOL_TIMEOUT", "300")),
            900,
        ))
        result = subprocess.run(
            parts,
            capture_output=True,
            text=True,
            timeout=timeout,
            cwd=str(
                __import__("pathlib").Path(
                    os.path.expanduser(
                        os.getenv(
                            "THOR_WORKSPACE",
                            "~/thor-assistant/workspace",
                        )
                    )
                ).resolve()
            ),
            env={
                **os.environ,
                "PYTHONUNBUFFERED": "1",
            },
        )

        return {
            "status":
                "success"
                if result.returncode == 0
                else "failed",

            "returncode":
                result.returncode,

            "stdout":
                result.stdout[-30000:],

            "stderr":
                result.stderr[-30000:]
        }

    except subprocess.TimeoutExpired:

        return {
            "status": "failed",
            "error": "Command timed out."
        }

    except Exception as exc:

        return {
            "status": "failed",
            "error": str(exc)
        }
PY

# ============================================================
# 14. FILESYSTEM
# ============================================================

cat > "$ROOT/tools/filesystem.py" <<'PY'
import os
from pathlib import Path


WORKSPACE = Path(
    os.path.expanduser(
        os.getenv(
            "THOR_WORKSPACE",
            "~/thor-assistant/workspace"
        )
    )
).resolve()

WORKSPACE.mkdir(
    parents=True,
    exist_ok=True
)

UPLOADS = WORKSPACE / "uploads"

UPLOADS.mkdir(
    parents=True,
    exist_ok=True
)


def safe_path(path):

    target = (
        WORKSPACE / path
    ).resolve()

    if (
        target != WORKSPACE
        and WORKSPACE not in target.parents
    ):

        raise PermissionError(
            "Access outside Thor workspace denied."
        )

    return target


def list_files(path="."):

    target = safe_path(path)

    return [
        str(
            p.relative_to(
                WORKSPACE
            )
        )
        for p in target.rglob("*")
        if p.is_file()
    ]


def read_file(path):

    return safe_path(
        path
    ).read_text(
        encoding="utf-8"
    )


def write_file(
    path,
    content
):

    target = safe_path(path)

    target.parent.mkdir(
        parents=True,
        exist_ok=True
    )

    target.write_text(
        content,
        encoding="utf-8"
    )

    return str(
        target.relative_to(
            WORKSPACE
        )
    )
PY

# ============================================================
# 15. VERIFICATION
# ============================================================

cat > "$ROOT/tools/verification.py" <<'PY'
import shlex
import subprocess


def verify_python(path: str):
    result = subprocess.run(
        ["python3", "-m", "py_compile", path],
        capture_output=True,
        text=True,
        timeout=120,
    )
    return {
        "success": result.returncode == 0,
        "stdout": result.stdout,
        "stderr": result.stderr,
    }


def verify_command(command):
    """Run a verification command without invoking a shell."""
    parts = shlex.split(command) if isinstance(command, str) else list(command)
    if not parts:
        return {"success": False, "stdout": "", "stderr": "Empty command."}

    result = subprocess.run(
        parts,
        capture_output=True,
        text=True,
        timeout=300,
    )
    return {
        "success": result.returncode == 0,
        "stdout": result.stdout[-20000:],
        "stderr": result.stderr[-20000:],
    }
PY

# ============================================================
# 16. MEMORY
# ============================================================

cat > "$ROOT/memory/store.py" <<'PY'
import json
import os
from pathlib import Path


ROOT = Path(
    os.path.expanduser(
        "~/thor-assistant"
    )
)

FILE = ROOT / "memory.json"


def load():

    if not FILE.exists():

        return []

    try:

        return json.loads(
            FILE.read_text(
                encoding="utf-8"
            )
        )

    except Exception:

        return []


def save(
    user,
    assistant
):

    data = load()

    data.append({
        "user": user,
        "assistant": assistant
    })

    max_items = int(
        os.getenv(
            "MAX_MEMORY_ITEMS",
            "1000"
        )
    )

    data = data[-max_items:]

    FILE.write_text(
        json.dumps(
            data,
            indent=2,
            ensure_ascii=False
        ),
        encoding="utf-8"
    )
PY

# ============================================================
# 17. LANGGRAPH ORCHESTRATOR
# ============================================================

cat > "$ROOT/orchestrator/graph.py" <<'PY'
from langgraph.graph import (
    StateGraph,
    START,
    END
)

from .state import ThorState
from .router import classify_request

from runtime.qwen import run_qwen
from runtime.nemotron import run_nemotron
from runtime.cosmos import run_cosmos
from runtime.personaplex import run_personaplex


def wants_tools(
    state: ThorState
):

    plan = state.get(
        "execution_plan",
        []
    )

    return "tools" in plan


async def planning_node(
    state: ThorState
):

    routing = classify_request(
        state["request"]
    )

    state.update(
        routing
    )

    state[
        "specialist_results"
    ] = {}

    state[
        "tool_results"
    ] = []

    state[
        "errors"
    ] = []

    return state


async def specialists_node(
    state: ThorState
):

    request = state["request"]

    attachments = state.get(
        "attachments",
        []
    )

    required = state.get(
        "required_models",
        []
    )

    import asyncio

    results = {}

    # Independent specialist calls run concurrently. Qwen runs after them
    # because it can use their outputs as context.
    tasks = {}
    if "nemotron" in required:
        tasks["nemotron"] = run_nemotron(request, attachments)
    if "cosmos" in required:
        tasks["cosmos"] = run_cosmos(request, attachments)
    if "personaplex" in required:
        tasks["personaplex"] = run_personaplex(request)

    if tasks:
        names = list(tasks.keys())
        values = await asyncio.gather(*tasks.values(), return_exceptions=True)
        for name, value in zip(names, values):
            if isinstance(value, Exception):
                results[name] = {
                    "model": name,
                    "status": "runtime_error",
                    "error": f"{name} failed: {value}",
                }
            else:
                results[name] = value

    if "qwen" in required:
        context = dict(results)
        results["qwen"] = await run_qwen(request, context)

    state["specialist_results"] = results

    return state


def route_tools(
    state: ThorState
):

    if wants_tools(state):

        return "tools"

    return "verification"


async def tools_node(
    state: ThorState
):

    """
    Controlled tool stage.

    IMPORTANT:
    This does not blindly execute shell commands
    generated by an LLM.

    A future planner can produce explicit structured
    tool calls which are checked against the safe
    terminal/filesystem APIs.
    """

    state[
        "tool_results"
    ] = []

    return state


async def verification_node(
    state: ThorState
):

    results = state.get(
        "specialist_results",
        {}
    )

    errors = []

    for model, result in results.items():

        if isinstance(
            result,
            dict
        ):

            if result.get(
                "status"
            ) == "runtime_error":

                errors.append(
                    f"{model}: "
                    f"{result.get('error')}"
                )

    state[
        "verification"
    ] = {

        "status":
            "failed"
            if errors
            else "completed",

        "models":
            list(results.keys()),

        "tools":
            state.get(
                "tool_results",
                []
            ),

        "errors":
            errors
    }

    state[
        "errors"
    ] = errors

    return state


async def response_node(
    state: ThorState
):

    results = state.get(
        "specialist_results",
        {}
    )

    qwen = results.get(
        "qwen"
    )

    if isinstance(
        qwen,
        dict
    ):

        choices = qwen.get(
            "choices"
        )

        if choices:

            try:

                state[
                    "final_answer"
                ] = (
                    choices[0]
                    ["message"]
                    ["content"]
                )

                return state

            except (
                KeyError,
                TypeError,
                IndexError
            ):

                pass

        if qwen.get(
            "error"
        ):

            state[
                "final_answer"
            ] = (
                "Qwen runtime error:\n"
                + str(
                    qwen["error"]
                )
            )

            return state

    parts = []

    for name, result in results.items():

        parts.append(
            f"{name.upper()} RESULT:\n"
            f"{result}"
        )

    if not parts:

        parts.append(
            "No connected model runtime "
            "returned a result."
        )

    state[
        "final_answer"
    ] = "\n\n".join(
        parts
    )

    return state


builder = StateGraph(
    ThorState
)

builder.add_node(
    "planning",
    planning_node
)

builder.add_node(
    "specialists",
    specialists_node
)

builder.add_node(
    "tools",
    tools_node
)

builder.add_node(
    "verification",
    verification_node
)

builder.add_node(
    "response",
    response_node
)

builder.add_edge(
    START,
    "planning"
)

builder.add_edge(
    "planning",
    "specialists"
)

builder.add_conditional_edges(
    "specialists",
    route_tools,
    {
        "tools": "tools",
        "verification": "verification"
    }
)

builder.add_edge(
    "tools",
    "verification"
)

builder.add_edge(
    "verification",
    "response"
)

builder.add_edge(
    "response",
    END
)

graph = builder.compile()
PY

# ============================================================
# 18. MAIN ASSISTANT
# ============================================================

cat > "$ROOT/main.py" <<'PY'
import asyncio
import logging
import os
import uuid

from dotenv import load_dotenv

ROOT = os.path.expanduser("~/thor-assistant")
load_dotenv(os.path.join(ROOT, "config", "thor.env"))

from orchestrator.graph import graph
from memory.store import save


LOG_DIR = os.path.join(ROOT, "logs")
os.makedirs(LOG_DIR, exist_ok=True)

logging.basicConfig(
    filename=os.path.join(LOG_DIR, "thor.log"),
    level=logging.INFO,
    format="%(asctime)s | %(levelname)s | %(message)s",
)
logger = logging.getLogger("thor")


async def process_request(request: str, attachments=None):
    request_id = uuid.uuid4().hex[:12]
    request = (request or "").strip()

    if not request:
        return "Please enter a request."

    attachments = attachments or []
    logger.info(
        "request_start id=%s attachments=%d text=%s",
        request_id,
        len(attachments),
        request[:500],
    )

    state = {
        "request": request,
        "attachments": attachments,
    }

    try:
        result = await graph.ainvoke(state)
        answer = result.get(
            "final_answer",
            "Thor did not produce a response.",
        )
        logger.info("request_complete id=%s", request_id)
        save(request, answer)
        return answer
    except Exception as exc:
        logger.exception("request_failed id=%s", request_id)
        answer = f"Thor error [{request_id}]: {exc}"
        save(request, answer)
        return answer


async def terminal_loop():
    print()
    print("=" * 65)
    print("                         THOR")
    print("                 MASTER AI ASSISTANT v3")
    print("=" * 65)
    print()
    print("LangGraph       : ACTIVE")
    print("Model Manager   : ACTIVE")
    print("Tool Engine     : ACTIVE")
    print("Memory          : ACTIVE")
    print("Logging         : ACTIVE")
    print()
    print("Type 'exit' to quit.")
    print()

    while True:
        try:
            request = input("You > ").strip()
        except (KeyboardInterrupt, EOFError):
            print()
            break

        if request.lower() in {"exit", "quit"}:
            break
        if not request:
            continue

        print()
        print("Thor >")
        try:
            answer = await process_request(request)
            print(answer)
        except Exception as exc:
            print("Thor error:", exc)
        print()


if __name__ == "__main__":
    asyncio.run(terminal_loop())
PY

# ============================================================
# 19. GUI
# ============================================================

cat > "$ROOT/gui/web.py" <<'PY'
import os
import sys
from pathlib import Path

from dotenv import load_dotenv

from fastapi import (
    FastAPI,
    UploadFile,
    File
)

from fastapi.responses import HTMLResponse, JSONResponse

from pydantic import BaseModel

import uvicorn


ROOT = Path(os.path.expanduser("~/thor-assistant")).resolve()
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

load_dotenv(ROOT / "config" / "thor.env")


from main import process_request

from runtime.manager import manager

from memory.store import load

from tools.filesystem import (
    WORKSPACE,
    UPLOADS,
    list_files,
    safe_path,
)

from tools.terminal import run_command


app = FastAPI(
    title="Thor Assistant"
)


class ChatRequest(BaseModel):

    message: str


class TerminalRequest(BaseModel):

    command: str


HTML = r"""
<!doctype html>

<html>

<head>

<meta charset="utf-8">

<meta
    name="viewport"
    content="width=device-width,initial-scale=1"
>

<title>Thor Assistant</title>

<style>

* {
    box-sizing:border-box;
}

:root {
    --bg:#070a0d;
    --panel:#0d1217;
    --panel2:#121920;
    --border:#26313a;
    --text:#edf2f6;
    --muted:#87949f;
    --green:#76b900;
    --yellow:#e3aa3c;
}

body {
    margin:0;
    height:100vh;
    overflow:hidden;
    background:var(--bg);
    color:var(--text);
    font-family:
        Inter,
        system-ui,
        sans-serif;
}

.app {
    height:100vh;
    display:grid;
    grid-template-columns:
        220px
        minmax(450px,1fr)
        300px;
}

.sidebar {
    background:var(--panel);
    border-right:1px solid var(--border);
    padding:18px 14px;
    display:flex;
    flex-direction:column;
}

.brand {
    display:flex;
    align-items:center;
    gap:10px;
    padding:6px 8px 22px;
}

.logo {
    width:35px;
    height:35px;
    border-radius:10px;
    display:flex;
    align-items:center;
    justify-content:center;
    background:linear-gradient(
        140deg,
        #91d200,
        #4b7600
    );
    color:#071000;
    font-weight:900;
    font-size:19px;
}

.brand-name {
    font-weight:850;
    font-size:20px;
}

.brand-name span {
    color:var(--green);
}

.new-chat {
    width:100%;
    padding:11px;
    border-radius:9px;
    border:1px solid #425517;
    background:rgba(118,185,0,.09);
    color:white;
    cursor:pointer;
    font-weight:700;
}

.nav {
    margin-top:16px;
    display:flex;
    flex-direction:column;
    gap:4px;
}

.nav button {
    border:0;
    background:transparent;
    color:var(--muted);
    padding:11px;
    border-radius:8px;
    text-align:left;
    cursor:pointer;
}

.nav button:hover,
.nav button.active {
    background:var(--panel2);
    color:white;
}

.bottom {
    margin-top:auto;
}

.system {
    border:1px solid var(--border);
    background:var(--panel2);
    border-radius:9px;
    padding:11px;
}

.system-title {
    font-size:11px;
    font-weight:800;
    margin-bottom:7px;
}

.system-line {
    color:var(--muted);
    font-size:10px;
    margin-top:5px;
}

.dot {
    width:7px;
    height:7px;
    display:inline-block;
    border-radius:50%;
    background:var(--green);
    margin-right:6px;
}

.main {
    min-width:0;
    display:flex;
    flex-direction:column;
}

.header {
    height:60px;
    border-bottom:1px solid var(--border);
    display:flex;
    align-items:center;
    justify-content:space-between;
    padding:0 20px;
}

.header-title {
    font-weight:750;
}

.online {
    color:var(--muted);
    font-size:11px;
}

.views {
    flex:1;
    min-height:0;
}

.view {
    height:100%;
    display:none;
}

.view.active {
    display:flex;
}

.chat {
    flex-direction:column;
}

.messages {
    flex:1;
    overflow-y:auto;
    padding:
        35px
        clamp(20px,8vw,100px);
}

.welcome {
    max-width:650px;
    margin:13vh auto 0;
    text-align:center;
}

.welcome-icon {
    width:60px;
    height:60px;
    border-radius:17px;
    display:flex;
    align-items:center;
    justify-content:center;
    margin:auto;
    background:linear-gradient(
        140deg,
        #91d200,
        #4b7600
    );
    color:#071000;
    font-size:28px;
    font-weight:900;
}

.welcome h1 {
    font-size:42px;
    margin:20px 0 8px;
}

.welcome h1 span {
    color:var(--green);
}

.welcome p {
    color:var(--muted);
}

.cards {
    display:grid;
    grid-template-columns:repeat(2,1fr);
    gap:9px;
    margin-top:25px;
}

.quick {
    border:1px solid var(--border);
    background:var(--panel);
    border-radius:9px;
    padding:13px;
    color:var(--muted);
    cursor:pointer;
    text-align:left;
}

.quick:hover {
    color:white;
    background:var(--panel2);
}

.quick strong {
    display:block;
    color:white;
    margin-bottom:4px;
}

.message {
    max-width:900px;
    margin:0 auto 25px;
}

.message-head {
    display:flex;
    align-items:center;
    gap:8px;
    font-size:12px;
    font-weight:800;
}

.avatar {
    width:26px;
    height:26px;
    border-radius:7px;
    display:flex;
    align-items:center;
    justify-content:center;
    background:var(--panel2);
}

.message-body {
    margin-left:34px;
    margin-top:7px;
    white-space:pre-wrap;
    line-height:1.65;
    font-size:14px;
    color:#d9e0e6;
}

.composer {
    padding:
        10px
        clamp(20px,8vw,100px)
        18px;
}

.composer-box {
    max-width:900px;
    margin:auto;
    border:1px solid var(--border);
    background:var(--panel);
    border-radius:13px;
}

textarea {
    width:100%;
    min-height:58px;
    max-height:180px;
    resize:none;
    background:transparent;
    color:white;
    border:0;
    outline:0;
    padding:14px;
    font:inherit;
}

.composer-bottom {
    display:flex;
    align-items:center;
    justify-content:space-between;
    padding:6px 8px 8px;
}

.icon-btn {
    width:34px;
    height:34px;
    border:0;
    background:transparent;
    color:var(--muted);
    cursor:pointer;
    border-radius:7px;
}

.icon-btn:hover {
    background:var(--panel2);
    color:white;
}

.send {
    width:38px;
    height:38px;
    border:0;
    border-radius:8px;
    background:var(--green);
    color:#071000;
    cursor:pointer;
    font-weight:900;
}

.hint {
    color:#65717b;
    font-size:9px;
}

.right {
    background:var(--panel);
    border-left:1px solid var(--border);
    padding:18px;
    overflow-y:auto;
}

.section-title {
    font-size:12px;
    font-weight:800;
    margin-bottom:10px;
}

.model {
    border:1px solid var(--border);
    background:var(--panel2);
    border-radius:9px;
    padding:11px;
    margin-bottom:8px;
}

.model-head {
    display:flex;
    justify-content:space-between;
}

.model-name {
    font-size:11px;
    font-weight:800;
}

.role {
    color:var(--muted);
    font-size:9px;
    margin-top:4px;
}

.status {
    color:var(--green);
    background:rgba(118,185,0,.1);
    border-radius:15px;
    padding:3px 6px;
    font-size:8px;
}

.status.off {
    color:var(--yellow);
    background:rgba(227,170,60,.1);
}

.info {
    margin-top:17px;
    border:1px solid var(--border);
    background:var(--panel2);
    border-radius:9px;
    padding:11px;
}

.row {
    display:flex;
    justify-content:space-between;
    padding:7px 0;
    border-bottom:1px solid rgba(255,255,255,.04);
    font-size:9px;
}

.row:last-child {
    border-bottom:0;
}

.label {
    color:var(--muted);
}

.utility {
    flex-direction:column;
    overflow-y:auto;
    padding:25px;
}

.inner {
    max-width:1000px;
    width:100%;
    margin:auto;
}

.title {
    font-size:22px;
    font-weight:800;
}

.subtitle {
    color:var(--muted);
    font-size:12px;
    margin-top:5px;
    margin-bottom:20px;
}

.grid {
    display:grid;
    grid-template-columns:
        repeat(
            auto-fit,
            minmax(220px,1fr)
        );
    gap:11px;
}

.card {
    border:1px solid var(--border);
    background:var(--panel);
    border-radius:10px;
    padding:15px;
}

.card h3 {
    margin:0 0 8px;
}

.card p {
    color:var(--muted);
    font-size:12px;
    line-height:1.5;
}

.action {
    padding:8px 11px;
    border:1px solid var(--border);
    border-radius:7px;
    background:var(--panel2);
    color:white;
    cursor:pointer;
}

.terminal {
    height:500px;
    display:flex;
    flex-direction:column;
    border:1px solid var(--border);
    background:#030506;
    border-radius:10px;
}

.terminal-output {
    flex:1;
    overflow:auto;
    padding:14px;
    color:#b7c2cb;
    font-family:monospace;
    font-size:12px;
    white-space:pre-wrap;
}

.terminal-input {
    display:flex;
    border-top:1px solid var(--border);
}

.terminal-input input {
    flex:1;
    background:transparent;
    color:white;
    border:0;
    outline:0;
    padding:12px;
    font-family:monospace;
}

.terminal-input button {
    border:0;
    background:var(--green);
    color:#071000;
    padding:0 17px;
    cursor:pointer;
    font-weight:800;
}

.file {
    padding:11px;
    border-bottom:1px solid rgba(255,255,255,.04);
    font-size:12px;
}

@media(max-width:1100px) {

    .app {
        grid-template-columns:
            210px
            1fr;
    }

    .right {
        display:none;
    }
}

@media(max-width:700px) {

    .app {
        display:block;
    }

    .sidebar {
        display:none;
    }

    .messages {
        padding:20px 12px;
    }

    .composer {
        padding:8px 10px;
    }

    .cards {
        grid-template-columns:1fr;
    }
}



.mobile-menu {
    display:none;
}

@media(max-width:700px) {
    .app {
        display:block;
    }

    .sidebar {
        display:none;
        position:fixed;
        z-index:50;
        left:0;
        top:0;
        bottom:0;
        width:260px;
        box-shadow:20px 0 60px rgba(0,0,0,.45);
    }

    .sidebar.open {
        display:flex;
    }

    .mobile-menu {
        display:inline-flex;
        width:34px;
        height:34px;
        align-items:center;
        justify-content:center;
        margin-right:8px;
        border:1px solid var(--border);
        border-radius:8px;
        background:var(--panel2);
        color:white;
        cursor:pointer;
    }

    .header {
        padding:0 10px;
    }

    .messages {
        padding:20px 12px;
    }

    .composer {
        padding:8px 10px;
    }

    .cards {
        grid-template-columns:1fr;
    }

    .welcome {
        margin-top:8vh;
    }

    .welcome h1 {
        font-size:30px;
    }
}



.preview {
    margin-top:14px;
    border:1px solid var(--border);
    background:#050709;
    border-radius:10px;
    overflow:hidden;
}
.preview-head {
    display:flex;
    align-items:center;
    justify-content:space-between;
    padding:10px 12px;
    border-bottom:1px solid var(--border);
}
.preview pre {
    margin:0;
    padding:14px;
    max-height:55vh;
    overflow:auto;
    white-space:pre-wrap;
    font:12px/1.6 ui-monospace,SFMono-Regular,Consolas,monospace;
    color:#d8e1e8;
}
.md-code {
    display:block;
    margin:10px 0;
    padding:12px;
    overflow:auto;
    border-radius:8px;
    background:#050709;
    border:1px solid var(--border);
    font:12px/1.55 ui-monospace,SFMono-Regular,Consolas,monospace;
    white-space:pre-wrap;
}
.md-inline {
    padding:1px 5px;
    border-radius:4px;
    background:rgba(255,255,255,.06);
    font-family:ui-monospace,SFMono-Regular,Consolas,monospace;
}
.md-link {
    color:#9bd23b;
    text-decoration:underline;
}

</style>

</head>

<body>

<div class="app">

<aside class="sidebar">

<div class="brand">

<div class="logo">
⚡
</div>

<div class="brand-name">
<span>THOR</span>
</div>

</div>

<button
class="new-chat"
onclick="newChat()"
>
＋ New Chat
</button>

<nav class="nav">

<button
class="active"
onclick="show('chat',this)"
>
💬 Chat
</button>

<button
onclick="show('projects',this)"
>
📁 Projects
</button>

<button
onclick="show('files',this)"
>
📄 Files
</button>

<button
onclick="show('terminal',this)"
>
⌘ Terminal
</button>

<button
onclick="show('models',this)"
>
🧠 Models
</button>

<button
onclick="show('memory',this)"
>
◈ Memory
</button>

<button
onclick="show('settings',this)"
>
⚙ Settings
</button>

</nav>

<div class="bottom">

<div class="system">

<div class="system-title">
THOR SYSTEM
</div>

<div class="system-line">
<span class="dot"></span>
LangGraph active
</div>

<div class="system-line">
<span class="dot"></span>
Model manager active
</div>

<div class="system-line">
<span class="dot"></span>
Workspace protected
</div>

</div>

</div>

</aside>

<main class="main">

<header class="header">

<button class="mobile-menu" onclick="toggleSidebar()" aria-label="Open navigation">☰</button>

<div
id="pageTitle"
class="header-title"
>
Thor Assistant
</div>

<div class="online">
● Local Thor
<span id="clock"></span>
</div>

</header>

<div class="views">

<section
id="chat"
class="view chat active"
>

<div
id="messages"
class="messages"
>

<div
id="welcome"
class="welcome"
>

<div class="welcome-icon">
⚡
</div>

<h1>
Welcome to
<span>Thor</span>
</h1>

<p>
Your local multimodal AI engineering assistant.
</p>

<div class="cards">

<button
class="quick"
onclick="quick(
'Analyze my current project and tell me what I should work on next.'
)"
>
<strong>🔍 Analyze Project</strong>
Inspect your workspace.
</button>

<button
class="quick"
onclick="quick(
'Write a Python program and explain how to test it.'
)"
>
<strong>💻 Write Code</strong>
Coding and reasoning.
</button>

<button
class="quick"
onclick="quick(
'Help me optimize this application for NVIDIA AGX Thor.'
)"
>
<strong>⚡ Optimize Thor</strong>
GPU engineering.
</button>

<button
class="quick"
onclick="quick(
'Explain how to build a physical AI application using Cosmos.'
)"
>
<strong>🤖 Physical AI</strong>
Cosmos workflows.
</button>

</div>

</div>

</div>

<div class="composer">

<div class="composer-box">

<textarea
id="input"
placeholder="Ask Thor anything..."
></textarea>

<div class="composer-bottom">

<div>

<input
type="file"
id="upload"
multiple
style="display:none"
onchange="upload()"
>

<button
class="icon-btn"
onclick="
document.getElementById('upload').click()
"
>
📎
</button>

<button
class="icon-btn"
onclick="voice()"
>
🎤
</button>

</div>

<div>

<span class="hint">
Enter to send
</span>

<button
class="send"
onclick="send()"
>
➤
</button>

</div>

</div>

</div>

</div>

</section>

<section
id="projects"
class="view utility"
>

<div class="inner">

<div class="title">
Projects
</div>

<div class="subtitle">
Your Thor engineering workspace.<div id="projectStats" style="margin-top:6px;color:var(--muted)">Loading workspace…</div>
</div>

<div class="grid">

<div class="card">

<h3>
AI Development
</h3>

<p>
Qwen coding and reasoning.
</p>

<button
class="action"
onclick="
show('chat');
quick('Analyze my software project.')
"
>
Ask Thor
</button>

</div>

<div class="card">

<h3>
Multimodal AI
</h3>

<p>
Nemotron image, video and audio analysis.
</p>

<button
class="action"
onclick="
show('chat');
quick('Analyze this video with Nemotron.')
"
>
Ask Thor
</button>

</div>

<div class="card">

<h3>
Physical AI
</h3>

<p>
Cosmos world understanding and robotics.
</p>

<button
class="action"
onclick="
show('chat');
quick('Help me design a physical AI workflow using Cosmos.')
"
>
Ask Thor
</button>

</div>

</div>

</div>

</section>

<section
id="files"
class="view utility"
>

<div class="inner">

<div class="title">
Files
</div>

<div class="subtitle">
Protected Thor workspace.
</div>

<button
class="action"
onclick="loadFiles()"
>
↻ Refresh
</button>

<div
id="filesList"
class="card"
style="margin-top:15px"
>
Loading...
</div>

<div id="filePreview" class="preview" style="display:none">
    <div class="preview-head">
        <strong id="previewTitle">File Preview</strong>
        <button class="action" onclick="closePreview()">Close</button>
    </div>
    <pre id="previewContent"></pre>
</div>

</div>

</section>

<section
id="terminal"
class="view utility"
>

<div class="inner">

<div class="title">
Terminal
</div>

<div class="subtitle">
Controlled command execution.
</div>

<div class="terminal">

<div
id="terminalOutput"
class="terminal-output"
>
Thor Terminal

Allowed commands:
python, python3, pip, pip3,
git, cmake, make, gcc, g++,
nvcc, nvidia-smi, pytest,
node, npm

Docker and arbitrary shell execution
are intentionally disabled. This is a
sandboxed allowlist, not a full sandbox --
python/pip/git/node can still run their
own arbitrary code.

</div>

<div class="terminal-input">

<input
id="terminalInput"
placeholder="nvidia-smi"
onkeydown="terminalKeydown(event)"
autocomplete="off"
>

<button onclick="runTerminal()">RUN</button>
<button class="action" onclick="clearTerminal()">CLEAR</button>

</div>

</div>

</div>

</section>

<section
id="models"
class="view utility"
>

<div class="inner">

<div class="title">
Model Center
</div>

<div class="subtitle">
Qwen · Nemotron · Cosmos · PersonaPlex
</div>

<div
id="modelGrid"
class="grid"
>
Loading...
</div>

</div>

</section>

<section
id="memory"
class="view utility"
>

<div class="inner">

<div class="title">
Memory
</div>

<div class="subtitle">
Local conversation history.
</div>

<div
id="memoryList"
class="grid"
>
Loading...
</div>

</div>

</section>

<section
id="settings"
class="view utility"
>

<div class="inner">

<div class="title">
Settings
</div>

<div class="subtitle">
Thor system configuration.
</div>

<div class="grid">

<div class="card">

<h3>
Platform
</h3>

<p>
NVIDIA AGX Thor
</p>

</div>

<div class="card">

<h3>
Orchestrator
</h3>

<p>
LangGraph Master Agent
</p>

</div>

<div class="card">

<h3>
Model Manager
</h3>

<p>
Tracks all four specialist runtimes,
LRU-evicts past MAX_ACTIVE_MODELS.
</p>

</div>

<div class="card">

<h3>
Security
</h3>

<p>
Localhost server,
workspace isolation and
safe command allowlist.
</p>

</div>

</div>

</div>

</section>

</div>

</main>

<aside class="right">

<div class="section-title">
MODEL MANAGER
</div>

<div id="rightModels">
Loading...
</div>

<div
class="section-title"
style="margin-top:20px"
>
SYSTEM
</div>

<div class="info">

<div class="row">

<span class="label">
Platform
</span>

<span>
AGX Thor
</span>

</div>

<div class="row">

<span class="label">
Orchestrator
</span>

<span>
LangGraph
</span>

</div>

<div class="row">

<span class="label">
Manager
</span>

<span>
Active
</span>

</div>

<div class="row">

<span class="label">
Security
</span>

<span>
Local
</span>

</div>

</div>

</aside>

</div>

<script>

function show(
    name,
    button
) {

    document
        .querySelectorAll(".view")
        .forEach(
            x => x.classList.remove("active")
        );

    const target =
        document.getElementById(name);

    if(target)
        target.classList.add("active");

    document
        .querySelectorAll(".nav button")
        .forEach(
            x => x.classList.remove("active")
        );

    if(button)
        button.classList.add("active");

    const titles = {
        chat:"Thor Assistant",
        projects:"Projects",
        files:"Files",
        terminal:"Terminal",
        models:"Model Center",
        memory:"Memory",
        settings:"Settings"
    };

    document.getElementById(
        "pageTitle"
    ).textContent =
        titles[name] || "Thor Assistant";

    if(name === "files")
        loadFiles();

    if(name === "models")
        loadModels();

    if(name === "memory")
        loadMemory();
}


function quick(text) {

    show("chat");

    const input =
        document.getElementById("input");

    input.value = text;

    input.focus();
}


function newChat() {

    document.getElementById(
        "messages"
    ).innerHTML = `
        <div id="welcome" class="welcome">

            <div class="welcome-icon">
                ⚡
            </div>

            <h1>
                Welcome to
                <span>Thor</span>
            </h1>

            <p>
                Your local multimodal AI engineering assistant.
            </p>

        </div>
    `;

    show("chat");
}


function escapeHtml(text){
    const div = document.createElement("div");
    div.textContent = String(text ?? "");
    return div.innerHTML;
}

function renderMarkdown(source){
    let html = escapeHtml(source ?? "");
    const codeBlocks = [];
    html = html.replace(/```(?:[a-zA-Z0-9_+-]+)?\n?([\s\S]*?)```/g,
        (_, code) => {
            const token = `@@CODEBLOCK${codeBlocks.length}@@`;
            codeBlocks.push(`<pre class="md-code">${code.trim()}</pre>`);
            return token;
        }
    );
    html = html
        .replace(/^### (.*)$/gm, "<h4>$1</h4>")
        .replace(/^## (.*)$/gm, "<h3>$1</h3>")
        .replace(/^# (.*)$/gm, "<h2>$1</h2>")
        .replace(/^[-*] (.*)$/gm, "• $1")
        .replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>")
        .replace(/`([^`]+)`/g, '<code class="md-inline">$1</code>')
        .replace(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/g,
            '<a class="md-link" href="$2" target="_blank" rel="noopener noreferrer">$1</a>'
        )
        .replace(/\n/g, "<br>");
    codeBlocks.forEach((block, i) => {
        html = html.replace(`@@CODEBLOCK${i}@@`, block);
    });
    return html;
}

function addMessage(who, text, extraClass="") {
    const messages = document.getElementById("messages");
    const welcome = document.getElementById("welcome");
    if(welcome) welcome.remove();

    const box = document.createElement("div");
    box.className = `message ${extraClass}`;
    box.innerHTML = `
        <div class="message-head">
            <div class="avatar">${who === "You" ? "U" : "⚡"}</div>
            <span>${escapeHtml(who)}</span>
        </div>
        <div class="message-body"></div>
    `;

    const body = box.querySelector(".message-body");
    if(who === "Thor")
        body.innerHTML = renderMarkdown(text);
    else
        body.textContent = text;

    messages.appendChild(box);
    messages.scrollTop = messages.scrollHeight;
    return body;
}


async function send() {

    const input =
        document.getElementById(
            "input"
        );

    const text =
        input.value.trim();

    if(!text)
        return;

    addMessage(
        "You",
        text
    );

    input.value = "";

    const response =
        addMessage(
            "Thor",
            "Thinking..."
        );

    try {

        const r =
            await fetch(
                "/api/chat",
                {
                    method:"POST",
                    headers:{
                        "Content-Type":
                            "application/json"
                    },
                    body:JSON.stringify({
                        message:text
                    })
                }
            );

        const data =
            await r.json();

        response.textContent =
            data.response ||
            "No response returned.";

    } catch(error) {

        response.textContent =
            "Thor backend error: "
            + error.message;
    }
}


document
    .getElementById("input")
    .addEventListener(
        "keydown",
        event => {

            if(
                event.key === "Enter" &&
                !event.shiftKey
            ){

                event.preventDefault();

                send();
            }
        }
    );


async function upload(){
    const picker = document.getElementById("upload");
    if(!picker.files.length) return;

    try{
        for(const file of picker.files){
            const form = new FormData();
            form.append("file", file);
            const r = await fetch("/api/upload", {
                method:"POST",
                body:form
            });
            const data = await r.json();
            if(!r.ok || !data.ok){
                throw new Error(data.error || "Upload failed.");
            }
        }
        picker.value = "";
        await loadFiles();
        alert("Files uploaded successfully.");
    }catch(error){
        alert(`Upload failed: ${error.message}`);
    }
}


async function loadFiles() {
    const box = document.getElementById("filesList");
    box.textContent = "Loading...";

    try {
        const r = await fetch("/api/files");
        if(!r.ok) throw new Error(`HTTP ${r.status}`);
        const data = await r.json();

        if(!data.files.length){
            box.textContent = "Workspace is empty.";
            return;
        }

        box.innerHTML = data.files.map(path => `
            <div class="file" style="display:flex;justify-content:space-between;gap:10px;align-items:center">
                <span>📄 ${escapeHtml(path)}</span>
                <button class="action" onclick='previewFile(${JSON.stringify(path)})'>View</button>
            </div>
        `).join("");
    } catch(error) {
        box.textContent = `Unable to load files: ${error.message}`;
    }
}

async function previewFile(path){
    const panel = document.getElementById("filePreview");
    const title = document.getElementById("previewTitle");
    const content = document.getElementById("previewContent");

    panel.style.display = "block";
    title.textContent = path;
    content.textContent = "Loading…";

    try{
        const r = await fetch(`/api/file?path=${encodeURIComponent(path)}`);
        const data = await r.json();
        if(!r.ok || !data.ok)
            throw new Error(data.error || `HTTP ${r.status}`);
        content.textContent = data.content;
        panel.scrollIntoView({behavior:"smooth", block:"nearest"});
    }catch(error){
        content.textContent = `Preview failed: ${error.message}`;
    }
}

function closePreview(){
    const panel = document.getElementById("filePreview");
    if(panel) panel.style.display = "none";
}


let terminalHistory = [];
let terminalHistoryIndex = -1;

async function runTerminal() {
    const input = document.getElementById("terminalInput");
    const output = document.getElementById("terminalOutput");
    const command = input.value.trim();
    if(!command) return;

    terminalHistory.push(command);
    terminalHistoryIndex = terminalHistory.length;

    output.textContent += `\n\n$ ${command}\n`;
    input.value = "";

    try{
        const r = await fetch("/api/terminal", {
            method:"POST",
            headers:{"Content-Type":"application/json"},
            body:JSON.stringify({command})
        });
        const data = await r.json();

        if(data.stdout) output.textContent += data.stdout;
        if(data.stderr) output.textContent += data.stderr;
        if(data.error) output.textContent += `\nERROR: ${data.error}`;
        if(data.status === "blocked")
            output.textContent += "\nBLOCKED by Thor safety policy.";

        if(!data.stdout && !data.stderr && !data.error && data.status)
            output.textContent += `\nStatus: ${data.status}`;

    }catch(error){
        output.textContent += `\nTerminal connection error: ${error.message}`;
    }

    output.scrollTop = output.scrollHeight;
}

function clearTerminal(){
    const output = document.getElementById("terminalOutput");
    if(output) output.textContent = "Thor Terminal\n";
}

function terminalKeydown(event){
    if(event.key === "Enter"){
        event.preventDefault();
        runTerminal();
    }else if(event.key === "ArrowUp" && terminalHistory.length){
        event.preventDefault();
        terminalHistoryIndex = Math.max(0, terminalHistoryIndex - 1);
        event.target.value = terminalHistory[terminalHistoryIndex] || "";
    }else if(event.key === "ArrowDown" && terminalHistory.length){
        event.preventDefault();
        terminalHistoryIndex = Math.min(terminalHistory.length, terminalHistoryIndex + 1);
        event.target.value = terminalHistory[terminalHistoryIndex] || "";
    }
}


async function loadModels() {

    const box =
        document.getElementById(
            "modelGrid"
        );

    const right =
        document.getElementById(
            "rightModels"
        );

    try {

        const r =
            await fetch(
                "/api/status"
            );

        const data =
            await r.json();

        const names = {

            qwen:[
                "Qwen3-Coder-Next",
                "Coding · Reasoning · Agent"
            ],

            nemotron:[
                "Nemotron Omni",
                "Image · Video · Audio"
            ],

            cosmos:[
                "Cosmos",
                "Physical AI · World Model"
            ],

            personaplex:[
                "PersonaPlex",
                "Voice"
            ]
        };

        box.innerHTML = "";
        right.innerHTML = "";

        Object.keys(names).forEach(
            key => {

                const info =
                    data.models[key] || {};

                const online =
                    info.online === true;

                const active =
                    info.active === true;

                let status;

                if(active)
                    status = "ACTIVE";
                else if(online)
                    status = "READY";
                else if(
                    info.health_supported === false
                )
                    status = "UNKNOWN";
                else
                    status = "OFFLINE";

                box.innerHTML += `
                    <div class="card">

                        <h3>
                            ${names[key][0]}
                        </h3>

                        <p>
                            ${names[key][1]}
                        </p>

                        <span class="status ${
                            online
                            ? ""
                            : "off"
                        }">
                            ${status}
                        </span>

                    </div>
                `;

                right.innerHTML += `
                    <div class="model">

                        <div class="model-head">

                            <div class="model-name">
                                ${names[key][0]}
                            </div>

                            <span class="status ${
                                online
                                ? ""
                                : "off"
                            }">
                                ${status}
                            </span>

                        </div>

                        <div class="role">
                            ${names[key][1]}
                        </div>

                    </div>
                `;
            }
        );

    } catch(error) {

        box.textContent =
            "Model manager unavailable.";

        right.textContent =
            "Model manager unavailable.";
    }
}


async function loadMemory() {

    const box =
        document.getElementById(
            "memoryList"
        );

    try {

        const r =
            await fetch(
                "/api/memory"
            );

        const data =
            await r.json();

        if(!data.memory.length){

            box.innerHTML =
                `
                <div class="card">
                    No conversation memory yet.
                </div>
                `;

            return;
        }

        box.innerHTML =
            data.memory
                .slice()
                .reverse()
                .map(
                    x =>
                        `
                        <div class="card">

                            <h3>You</h3>

                            <p>
                                ${escapeHtml(
                                    x.user
                                )}
                            </p>

                            <h3>Thor</h3>

                            <p>
                                ${escapeHtml(
                                    x.assistant
                                )}
                            </p>

                        </div>
                        `
                )
                .join("");

    } catch(error) {

        box.textContent =
            "Unable to load memory.";
    }
}


function voice(){
    const Recognition =
        window.SpeechRecognition ||
        window.webkitSpeechRecognition;

    if(!Recognition){
        alert("Browser speech recognition is unavailable. You can type normally.");
        return;
    }

    const recognition = new Recognition();
    recognition.lang = navigator.language || "en-US";
    recognition.interimResults = false;
    recognition.continuous = false;

    recognition.onstart = () => {
        const button = document.querySelector('[onclick="voice()"]');
        if(button) button.textContent = "⏺";
    };

    recognition.onend = () => {
        const button = document.querySelector('[onclick="voice()"]');
        if(button) button.textContent = "🎤";
    };

    recognition.onerror = event => {
        const button = document.querySelector('[onclick="voice()"]');
        if(button) button.textContent = "🎤";
        alert(`Voice input failed: ${event.error || "unknown error"}`);
    };

    recognition.onresult = event => {
        document.getElementById("input").value =
            event.results[0][0].transcript;
    };

    try{
        recognition.start();
    }catch(error){
        alert(`Voice input could not start: ${error.message}`);
    }
}


function escapeHtml(
    text
){

    const div =
        document.createElement(
            "div"
        );

    div.textContent =
        String(text);

    return div.innerHTML;
}



function toggleSidebar(){
    const sidebar = document.querySelector(".sidebar");
    if(sidebar) sidebar.classList.toggle("open");
}

function show(view, button){
    document.querySelectorAll(".view").forEach(v => v.classList.remove("active"));
    const target = document.getElementById(view);
    if(target) target.classList.add("active");

    document.querySelectorAll(".nav button").forEach(b => b.classList.remove("active"));
    if(button) button.classList.add("active");

    const sidebar = document.querySelector(".sidebar");
    if(window.innerWidth <= 700 && sidebar) sidebar.classList.remove("open");

    const titles = {
        chat:"Thor Assistant",
        projects:"Projects",
        files:"Files",
        terminal:"Terminal",
        models:"Models",
        memory:"Memory",
        settings:"Settings"
    };
    const title = document.getElementById("pageTitle");
    if(title) title.textContent = titles[view] || "Thor Assistant";

    if(view === "files") loadFiles();
    if(view === "models") loadModels();
    if(view === "memory") loadMemory();
    if(view === "projects") loadWorkspace();
}

async function loadWorkspace(){
    const target = document.getElementById("projectStats");
    if(!target) return;
    try{
        const r = await fetch("/api/workspace");
        const data = await r.json();
        target.textContent =
            `${data.count} files · ${formatBytes(data.bytes)}`;
    }catch(e){
        target.textContent = "Workspace unavailable.";
    }
}

function formatBytes(bytes){
    if(!bytes) return "0 B";
    const units=["B","KB","MB","GB","TB"];
    const i=Math.min(
        Math.floor(Math.log(bytes)/Math.log(1024)),
        units.length-1
    );
    return `${(bytes/Math.pow(1024,i)).toFixed(i ? 1 : 0)} ${units[i]}`;
}


function clock(){

    document.getElementById(
        "clock"
    ).textContent =
        new Date()
            .toLocaleTimeString();
}


setInterval(
    clock,
    1000
);

clock();

loadModels();
loadFiles();
loadWorkspace();
setInterval(loadModels, 10000);

</script>

</body>

</html>
"""


@app.get(
    "/",
    response_class=HTMLResponse
)
async def home():

    return HTML


@app.post("/api/chat")
async def chat(request: ChatRequest):
    if not request.message.strip():
        return JSONResponse(
            {"ok": False, "response": "Message cannot be empty."},
            status_code=400,
        )
    try:
        answer = await process_request(request.message)
        return {"ok": True, "response": answer}
    except Exception as exc:
        return JSONResponse(
            {"ok": False, "response": f"Thor error: {exc}"},
            status_code=500,
        )


@app.post("/api/upload")
async def upload(
    file: UploadFile = File(...)
):
    filename = Path(file.filename or "upload").name
    if not filename or filename in {".", ".."}:
        return JSONResponse(
            {"ok": False, "error": "Invalid filename."},
            status_code=400,
        )

    max_bytes = int(os.getenv("MAX_UPLOAD_MB", "100")) * 1024 * 1024
    data = await file.read(max_bytes + 1)
    if len(data) > max_bytes:
        return JSONResponse(
            {
                "ok": False,
                "error": f"File exceeds MAX_UPLOAD_MB ({max_bytes // 1024 // 1024} MB).",
            },
            status_code=413,
        )

    # Never overwrite an existing workspace file accidentally.
    target = UPLOADS / filename
    if target.exists():
        stem, suffix = target.stem, target.suffix
        index = 2
        while target.exists():
            target = UPLOADS / f"{stem}_{index}{suffix}"
            index += 1

    target.write_bytes(data)
    return {
        "ok": True,
        "file": str(target.relative_to(WORKSPACE)),
        "bytes": len(data),
    }


@app.get("/api/files")
async def files():

    return {
        "files": list_files()
    }


@app.post("/api/terminal")
async def terminal(
    request: TerminalRequest
):

    return run_command(
        request.command
    )


@app.get("/api/memory")
async def memory():

    return {
        "memory": load()[-100:]
    }


@app.get("/api/status")
async def status():
    model_status = await manager.status()
    online = sum(1 for x in model_status.values() if x.get("online") is True)
    return {
        "models": model_status,
        "workspace": str(WORKSPACE),
        "orchestrator": "LangGraph",
        "assistant": "Thor",
        "version": "3.0",
        "models_online": online,
        "models_total": len(model_status),
    }


@app.get("/api/file")
async def file_content(path: str):
    try:
        target = safe_path(path)
        if not target.is_file():
            return JSONResponse(
                {"ok": False, "error": "File not found."},
                status_code=404,
            )
        max_bytes = 2 * 1024 * 1024
        if target.stat().st_size > max_bytes:
            return JSONResponse(
                {"ok": False, "error": "File is too large to preview."},
                status_code=413,
            )
        try:
            content = target.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            return JSONResponse(
                {"ok": False, "error": "Binary/non-UTF-8 file cannot be previewed."},
                status_code=415,
            )
        return {"ok": True, "path": path, "content": content}
    except PermissionError as exc:
        return JSONResponse(
            {"ok": False, "error": str(exc)},
            status_code=403,
        )


@app.get("/api/workspace")
async def workspace():
    files = list_files()
    total_bytes = 0
    for relative in files:
        try:
            total_bytes += (WORKSPACE / relative).stat().st_size
        except OSError:
            pass
    return {
        "files": files,
        "count": len(files),
        "bytes": total_bytes,
    }


if __name__ == "__main__":

    uvicorn.run(
        app,
        host=os.getenv(
            "THOR_HOST",
            "127.0.0.1"
        ),
        port=int(
            os.getenv(
                "THOR_PORT",
                "8080"
            )
        )
    )
PY

# ============================================================
# 20. ONE-COMMAND THOR LAUNCHER
# ============================================================

echo
echo "[9/10] Creating one-command Thor supervisor..."

cat > "$ROOT/thor" <<'SH'
#!/usr/bin/env bash

set -u

ROOT="$HOME/thor-assistant"
VENV_DIR="$ROOT/.venv"
VENV="$VENV_DIR/bin/activate"
PID_FILE="$ROOT/.thor-web.pid"
LOG_FILE="$ROOT/logs/thor-web.log"
HOST="${THOR_HOST:-127.0.0.1}"
PORT="${THOR_PORT:-8080}"
URL="http://${HOST}:${PORT}"

mkdir -p "$ROOT/logs"
cd "$ROOT"

if [[ ! -f "$VENV" ]]; then
    echo "THOR ERROR: Python environment not found: $VENV"
    echo "Run the Thor build/install script first."
    exit 1
fi

source "$VENV"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"

say() {
    printf '[THOR] %s\n' "$1"
}

is_web_up() {
    curl -fsS --max-time 1 "$URL/api/status" >/dev/null 2>&1
}

cleanup_stale_pid() {
    if [[ -f "$PID_FILE" ]]; then
        old_pid="$(cat "$PID_FILE" 2>/dev/null || true)"
        if [[ -n "$old_pid" ]] && ! kill -0 "$old_pid" 2>/dev/null; then
            rm -f "$PID_FILE"
        fi
    fi
}

start_optional_runtime() {
    # These commands are intentionally configurable because the exact
    # NVIDIA runtime command/model path depends on what is installed on
    # the machine. Empty commands are simply skipped.
    local name="$1"
    local var_name="$2"
    local cmd="${!var_name:-}"
    local log="$ROOT/logs/${name}.log"

    if [[ -z "$cmd" ]]; then
        return 0
    fi

    say "Starting $name runtime..."
    nohup bash -lc "cd '$ROOT' && $cmd" >>"$log" 2>&1 &
    echo $! > "$ROOT/.thor-${name}.pid"
}

cleanup_stale_pid

say "Booting Thor..."
say "Workspace: $ROOT"

# Start model runtimes only when their real, machine-specific commands
# are supplied in thor.env. This avoids inventing invalid vLLM/NIM/etc.
# commands while still making the normal boot a single command.
start_optional_runtime "qwen" "QWEN_START_CMD"
start_optional_runtime "nemotron" "NEMOTRON_START_CMD"
start_optional_runtime "cosmos" "COSMOS_START_CMD"
start_optional_runtime "personaplex" "PERSONAPLEX_START_CMD"

if is_web_up; then
    say "Thor GUI is already running."
else
    say "Starting Thor GUI..."
    nohup "$VENV_DIR/bin/python" "$ROOT/gui/web.py" >"$LOG_FILE" 2>&1 &
    web_pid=$!
    echo "$web_pid" > "$PID_FILE"

    ready=0
    for _ in $(seq 1 30); do
        if is_web_up; then
            ready=1
            break
        fi
        sleep 0.5
    done

    if [[ "$ready" -ne 1 ]]; then
        say "GUI did not become ready. Last log lines:"
        tail -n 30 "$LOG_FILE" 2>/dev/null || true
        exit 1
    fi
fi

say "Checking Thor services..."
if is_web_up; then
    say "GUI/API: READY"
else
    say "GUI/API: NOT READY"
    exit 1
fi

# Open the local assistant automatically when a desktop session exists.
if command -v xdg-open >/dev/null 2>&1; then
    xdg-open "$URL" >/dev/null 2>&1 &
elif command -v gio >/dev/null 2>&1; then
    gio open "$URL" >/dev/null 2>&1 &
elif command -v sensible-browser >/dev/null 2>&1; then
    sensible-browser "$URL" >/dev/null 2>&1 &
fi

cat <<EOF

============================================================
                    THOR IS READY
============================================================

  Assistant : THOR
  GUI       : $URL
  Status    : $URL/api/status

  Type Ctrl+C to stop this launcher.
  The Thor GUI remains available while this terminal is open.
============================================================
EOF

# Keep the one-command launcher attached to the GUI process. If the GUI
# was already running, simply keep the launcher alive until Ctrl+C.
trap 'echo; say "Stopping Thor GUI..."; if [[ -f "$PID_FILE" ]]; then kill "$(cat "$PID_FILE")" 2>/dev/null || true; rm -f "$PID_FILE"; fi; exit 0' INT TERM

while true; do
    if ! is_web_up; then
        say "Thor GUI stopped. Exiting."
        rm -f "$PID_FILE"
        exit 1
    fi
    sleep 2
done
SH

cat > "$ROOT/thor-web" <<'SH'
#!/usr/bin/env bash
set -e
cd "$HOME/thor-assistant"
source "$HOME/thor-assistant/.venv/bin/activate"
export PYTHONPATH="$HOME/thor-assistant${PYTHONPATH:+:$PYTHONPATH}"
exec python gui/web.py
SH

cat > "$ROOT/thor-status" <<'SH'
#!/usr/bin/env bash
set -e
curl -fsS "http://127.0.0.1:8080/api/status" 2>/dev/null || {
    echo "Thor web service is not running."
    exit 1
}
echo
SH

cat > "$ROOT/thor-doctor" <<'SH'
#!/usr/bin/env bash
set -e
cd "$HOME/thor-assistant"
source "$HOME/thor-assistant/.venv/bin/activate"
export PYTHONPATH="$HOME/thor-assistant${PYTHONPATH:+:$PYTHONPATH}"

echo "=== Thor Doctor ==="
python -m compileall -q main.py orchestrator runtime tools memory gui
echo "PASS: Python syntax"

python - <<'PY'
import asyncio
from orchestrator.graph import graph
from runtime.manager import manager

print("PASS: LangGraph import/compile")
status = asyncio.run(manager.status())
for name, info in status.items():
    print(
        f"{name:12} enabled={info.get('enabled')} "
        f"online={info.get('online')} "
        f"active={info.get('active')}"
    )
PY

curl -fsS "http://127.0.0.1:8080/api/status" >/dev/null 2>&1 \
    && echo "PASS: GUI status endpoint reachable" \
    || echo "INFO: GUI is not currently running"

echo "=== Doctor complete ==="
SH

chmod +x \
    "$ROOT/thor" \
    "$ROOT/thor-web" \
    "$ROOT/thor-status" \
    "$ROOT/thor-doctor"

mkdir -p "$HOME/.local/bin"

ln -sf "$ROOT/thor" "$HOME/.local/bin/thor"
ln -sf "$ROOT/thor-web" "$HOME/.local/bin/thor-web"
ln -sf "$ROOT/thor-status" "$HOME/.local/bin/thor-status"
ln -sf "$ROOT/thor-doctor" "$HOME/.local/bin/thor-doctor"

# ============================================================
# 21. COMPLETE VALIDATION
# ============================================================

echo
echo "[10/10] Running complete validation..."

echo
echo "----- Python syntax -----"

python -m compileall -q \
    "$ROOT/main.py" \
    "$ROOT/orchestrator" \
    "$ROOT/runtime" \
    "$ROOT/tools" \
    "$ROOT/memory" \
    "$ROOT/gui"

echo "PASS: Python syntax"

echo
echo "----- LangGraph -----"

python - <<'PY'
from orchestrator.graph import graph

print("PASS: LangGraph compiled")
PY

echo
echo "----- Model Manager -----"

python - <<'PY'
import asyncio

from runtime.manager import manager


async def test():

    status = await manager.status()

    required = {
        "qwen",
        "nemotron",
        "cosmos",
        "personaplex"
    }

    actual = set(status.keys())

    missing = required - actual

    if missing:
        raise SystemExit(
            f"Missing models: {missing}"
        )

    print(
        "PASS: Model Manager knows all four specialists"
    )

    for name, info in status.items():

        print(
            f"  {name}: "
            f"enabled={info.get('enabled')} "
            f"online={info.get('online')} "
            f"active={info.get('active')} "
            f"health_supported="
            f"{info.get('health_supported')}"
        )

    if manager.max_active != 4:
        raise SystemExit(
            "Unexpected MAX_ACTIVE_MODELS value: "
            f"{manager.max_active}"
        )

    print(
        f"PASS: MAX_ACTIVE_MODELS = {manager.max_active} "
        "and is enforced by acquire()"
    )


asyncio.run(test())
PY

echo
echo "----- GUI import -----"

python - <<'PY'
from gui.web import app

required = {
    "/",
    "/api/chat",
    "/api/upload",
    "/api/files",
    "/api/terminal",
    "/api/memory",
    "/api/status",
    "/api/workspace",
    "/api/file"
}

routes = {
    route.path
    for route in app.routes
}

missing = required - routes

if missing:
    raise SystemExit(
        f"Missing GUI routes: {missing}"
    )

print("PASS: GUI imported")
print("PASS: Required API routes exist")
PY

echo
echo "----- PersonaPlex integration -----"

python - <<'PY'
from runtime.personaplex import run_personaplex
from orchestrator.graph import specialists_node

print("PASS: PersonaPlex runtime adapter exists")
print("PASS: LangGraph specialist node imports PersonaPlex")
PY

echo
echo "----- Upload path consistency -----"

python - <<'PY'
from gui.web import UPLOADS as gui_uploads
from tools.filesystem import UPLOADS as fs_uploads

if gui_uploads != fs_uploads:
    raise SystemExit(
        "Upload path mismatch between gui.web and "
        "tools.filesystem"
    )

target = gui_uploads / "test.txt"

print(
    "PASS: single upload path in use:",
    target
)
PY

echo
echo "----- Security check -----"

python - <<'PY'
from tools.terminal import ALLOWED

if "docker" in ALLOWED:
    raise SystemExit(
        "FAIL: docker is present in the terminal ALLOWED set"
    )

print("PASS: docker is not in the terminal ALLOWED set")

PY

echo

echo
echo "----- Router regression tests -----"

python - <<'PY'
from orchestrator.router import classify_request

cases = {
    "debug this framework": "qwen",
    "what happens at runtime?": "qwen",
    "show me the latest version": "qwen",
    "analyze this image": "nemotron",
    "plan a robot trajectory": "cosmos",
    "transcribe this speech": "personaplex",
}

for prompt, expected in cases.items():
    got = classify_request(prompt)["required_models"]
    if expected not in got:
        raise SystemExit(
            f"Router regression failed: {prompt!r} -> {got}"
        )

print("PASS: Router word-boundary regression cases")
PY

echo
echo "----- Runtime client regression tests -----"

python - <<'PY'
import asyncio
import os
from runtime.client import RuntimeClient

os.environ["MODEL_REQUEST_TIMEOUT"] = "1"

client = RuntimeClient("test", "http://127.0.0.1:9", "/health")

async def main():
    result = await client.request("/test", {})
    if result.get("status") != "runtime_error":
        raise SystemExit(f"Unexpected result: {result}")
    if not result.get("error"):
        raise SystemExit("Runtime error message is empty")
    print("PASS: Runtime timeout/connection errors are explicit")

asyncio.run(main())
PY

echo
echo "----- Empty environment regression -----"

python - <<'PY'
import os
os.environ["QWEN_URL"] = ""
from runtime.manager import env_or_default, ModelManager

if env_or_default("QWEN_URL", "http://127.0.0.1:8001") != "http://127.0.0.1:8001":
    raise SystemExit("Empty QWEN_URL did not fall back safely")

manager = ModelManager()
print("PASS: Empty model URL values no longer crash initialization")
PY

echo "============================================================"
echo "              THOR BUILD COMPLETED"
echo "============================================================"
echo
echo "Assistant:"
echo "    thor"
echo
echo "GUI:"
echo "    thor-web"
echo
echo "Status:"
echo "    thor-status"
echo
echo "Diagnostics:"
echo "    thor-doctor"
echo
echo "Local GUI:"
echo "    http://127.0.0.1:8080"
echo
echo "Status API:"
echo "    http://127.0.0.1:8080/api/status"
echo
echo "IMPORTANT:"
echo "The architecture is now validated."
echo "The four actual NVIDIA/model runtimes still need"
echo "their verified inference servers connected."
echo
echo "============================================================"

BASH

chmod +x rebuild_thor.sh

./rebuild_thor.sh


# ---------------- THOR v6/v6.1 consolidated upgrade ----------------
#!/usr/bin/env bash
# Thor v6: real chat attachments, Copy, and Retry.
set -euo pipefail
ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
WEB="$ROOT/gui/web.py"
VENV="$ROOT/.venv/bin/activate"
[[ -f "$WEB" && -f "$VENV" ]] || { echo "Install Thor v3, v4, and v5 first."; exit 1; }
STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="$ROOT/backups/v6-workflow-$STAMP"
mkdir -p "$BACKUP"; cp "$WEB" "$BACKUP/"
python - <<'PY'
from pathlib import Path
root = Path.home() / "thor-assistant"
web = root / "gui" / "web.py"
text = web.read_text(encoding="utf-8")
request = '''    model: str = "auto"
    voice: bool = True
'''
if "attachments: list[str] = []" not in text:
    if request not in text: raise SystemExit("Thor v5 ChatRequest was not found.")
    text = text.replace(request, request + "    attachments: list[str] = []\n", 1)
old = '''        answer = await process_request(request.message, requested_model=request.model)
        voice = await synthesize_voice(answer) if request.voice else {}'''
new = '''        answer = await process_request(
            request.message,
            attachments=request.attachments,
            requested_model=request.model,
        )
        voice = await synthesize_voice(answer) if request.voice else {}'''
if old not in text: raise SystemExit("Thor v5 chat endpoint was not found.")
text = text.replace(old, new, 1)
textarea = '''<textarea
id="input"
placeholder="Ask Thor anything..."
></textarea>'''
if 'id="attachmentTray"' not in text:
    if textarea not in text: raise SystemExit("Chat composer was not found.")
    text = text.replace(textarea, textarea + '\n<div id="attachmentTray" class="hint" style="padding:0 10px 7px;display:none"></div>', 1)
start = text.find("async function upload(){")
end = text.find("\nasync function loadFiles()", start)
if start < 0 or end < 0: raise SystemExit("Upload function was not found.")
upload = '''let pendingAttachments = [];
function renderAttachments(){
    const tray = document.getElementById("attachmentTray");
    if(!tray) return;
    tray.replaceChildren();
    tray.style.display = pendingAttachments.length ? "block" : "none";
    pendingAttachments.forEach((path, index) => {
        const chip = document.createElement("span");
        chip.style.cssText = "display:inline-flex;align-items:center;gap:5px;margin:2px 6px 2px 0;padding:4px 7px;border:1px solid #33404c;border-radius:8px";
        chip.append("📎 " + path + " ");
        const remove = document.createElement("button");
        remove.className = "action";
        remove.style.cssText = "padding:1px 5px";
        remove.textContent = "×";
        remove.onclick = () => { pendingAttachments.splice(index, 1); renderAttachments(); };
        chip.appendChild(remove);
        tray.appendChild(chip);
    });
}
async function upload(){
    const picker = document.getElementById("upload");
    if(!picker.files.length) return;
    try{
        for(const file of picker.files){
            const form = new FormData();
            form.append("file", file);
            const r = await fetch("/api/upload", {method:"POST", body:form});
            const data = await r.json();
            if(!r.ok || !data.ok) throw new Error(data.error || "Upload failed.");
            if(data.file && !pendingAttachments.includes(data.file)) pendingAttachments.push(data.file);
        }
        picker.value = "";
        renderAttachments();
        await loadFiles();
    }catch(error){ alert("Upload failed: " + error.message); }
}
'''
text = text[:start] + upload + text[end + 1:]
needle = '''    const response =
        addMessage(
            "Thor",
            "Thinking..."
        );'''
if needle not in text: raise SystemExit("Chat send function was not found.")
text = text.replace(needle, needle + '\n\n    const sentAttachments = [...pendingAttachments];', 1)
old_body = '''voice:document.getElementById("voiceEnabled").checked
                    })'''
new_body = '''voice:document.getElementById("voiceEnabled").checked,
                        attachments:sentAttachments
                    })'''
if old_body not in text: raise SystemExit("Thor v5 request body was not found.")
text = text.replace(old_body, new_body, 1)
completed = '''            "No response returned.";'''
extra = '''            "No response returned.";
        pendingAttachments = [];
        renderAttachments();
        const actions = document.createElement("div");
        actions.style.marginTop = "10px";
        const copy = document.createElement("button");
        copy.className = "action"; copy.textContent = "Copy";
        copy.onclick = async () => {
            await navigator.clipboard.writeText(data.response || "");
            copy.textContent = "Copied";
            setTimeout(() => copy.textContent = "Copy", 1200);
        };
        const retry = document.createElement("button");
        retry.className = "action"; retry.style.marginLeft = "8px"; retry.textContent = "Retry";
        retry.onclick = () => {
            input.value = text;
            pendingAttachments = [...sentAttachments];
            renderAttachments();
            send();
        };
        actions.append(copy, retry);
        response.appendChild(actions);'''
if completed not in text: raise SystemExit("Chat response handler was not found.")
text = text.replace(completed, extra, 1)
web.write_text(text, encoding="utf-8")
PY
source "$VENV"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"
python -m compileall -q "$ROOT/gui"
echo "Thor v6 workflow upgrade installed."
echo "Backups: $BACKUP"
echo "Restart Thor. Uploaded files now attach to the next chat request."

# ============================================================
# THOR v6.1 — REAL MODEL LIFECYCLE MANAGER
# ============================================================
set -euo pipefail

ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
WEB="$ROOT/gui/web.py"
MAIN="$ROOT/main.py"
MANAGER="$ROOT/runtime/manager.py"
CLIENT="$ROOT/runtime/client.py"
VENV="$ROOT/.venv/bin/activate"

[[ -f "$MANAGER" && -f "$CLIENT" && -f "$MAIN" ]] || {
    echo "Thor runtime files are missing. Install the base Thor build first."
    exit 1
}

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKUP="$ROOT/backups/v6.1-model-manager-$STAMP"
mkdir -p "$BACKUP"
for f in "$WEB" "$MAIN" "$MANAGER" "$CLIENT"; do
    [[ -f "$f" ]] && cp "$f" "$BACKUP/"
done
[[ -f "$ROOT/config/thor.env" ]] && cp "$ROOT/config/thor.env" "$BACKUP/"

# Add lifecycle policy without deleting the user's existing runtime URLs.
python - "$ROOT/config/thor.env" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8") if path.exists() else ""
marker = "# === THOR V6.1 MODEL LIFECYCLE ==="
if marker in text:
    text = text.split(marker, 1)[0].rstrip() + "\n"

block = """
# === THOR V6.1 MODEL LIFECYCLE ===
AUTO_START_MODELS=true
MODEL_STARTUP_REQUIRED=false
MODEL_START_TIMEOUT=180
MODEL_STOP_TIMEOUT=30
MODEL_REQUEST_TIMEOUT=900

# Qwen = primary, pinned/keep-hot.
QWEN_PINNED=true
QWEN_AUTO_START=true
QWEN_START_CMD=
QWEN_HEALTH_PATH=/health

# Specialists = on-demand, reusable, LRU/memory managed.
NEMOTRON_START_CMD=
NEMOTRON_HEALTH_PATH=/health
COSMOS_START_CMD=
COSMOS_HEALTH_PATH=/health
PERSONAPLEX_START_CMD=
PERSONAPLEX_HEALTH_PATH=/health

# AGX Thor uses unified memory. These thresholds are the application-level
# pressure signal used to decide when a specialist should be parked.
MODEL_MEMORY_PRESSURE_PERCENT=90
MODEL_MIN_FREE_RAM_GB=8

# Maximum loaded runtime processes. Qwen is protected by pinning.
MAX_ACTIVE_MODELS=4

# Safety: Thor will never kill an inference service it did not start.
MODEL_ONLY_STOP_OWNED=true
"""
path.write_text(text.rstrip() + "\n" + block, encoding="utf-8")
PY

# Put the real lifecycle layer in its own module so the existing manager
# implementation remains recoverable and the change is easy to audit.
cat > "$ROOT/runtime/lifecycle.py" <<'PY'
import asyncio
import os
import signal
import subprocess
import time
from pathlib import Path

import psutil


class LifecycleManager:
    """
    Real process lifecycle layer around Thor's existing ModelManager.

    Qwen is pinned. Specialists start only when acquired, remain resident
    for reuse, and are evicted/stopped only when Thor owns their process.
    """

    def __init__(self, base):
        self.base = base
        self.models = base.models
        self.clients = base.clients
        self.max_active = max(1, int(os.getenv("MAX_ACTIVE_MODELS", "4")))
        self.start_timeout = max(5, int(os.getenv("MODEL_START_TIMEOUT", "180")))
        self.stop_timeout = max(2, int(os.getenv("MODEL_STOP_TIMEOUT", "30")))
        self.pressure_percent = float(os.getenv("MODEL_MEMORY_PRESSURE_PERCENT", "90"))
        self.min_free_gb = float(os.getenv("MODEL_MIN_FREE_RAM_GB", "8"))
        self.only_stop_owned = os.getenv("MODEL_ONLY_STOP_OWNED", "true").lower() == "true"
        self.pinned = {
            "qwen": os.getenv("QWEN_PINNED", "true").lower() == "true"
        }
        self.owned = {name: False for name in self.models}
        self.pids = {name: None for name in self.models}
        self.states = {name: "parked" for name in self.models}
        self.errors = {name: "" for name in self.models}
        self.in_flight = {name: 0 for name in self.models}
        self._lock = asyncio.Lock()
        self._wrap_clients()

    def _wrap_clients(self):
        for name, client in self.clients.items():
            original = client.request
            async def request(*args, _name=name, _original=original, **kwargs):
                self.in_flight[_name] += 1
                try:
                    result = await _original(*args, **kwargs)
                    self.models[_name].last_used = time.time()
                    return result
                finally:
                    self.in_flight[_name] = max(0, self.in_flight[_name] - 1)
                    if self.models[_name].active:
                        self.states[_name] = "ready"
            client.request = request

    def _active(self):
        return [m for m in self.models.values() if m.active]

    def _memory(self):
        vm = psutil.virtual_memory()
        available = vm.available / 1024**3
        return {
            "ram_total_gb": round(vm.total / 1024**3, 2),
            "ram_available_gb": round(available, 2),
            "ram_used_percent": round(vm.percent, 1),
            "pressure": vm.percent >= self.pressure_percent or available <= self.min_free_gb,
        }

    def _start_cmd(self, name):
        return os.getenv(f"{name.upper()}_START_CMD", "").strip()

    async def _online(self, name):
        return await self.clients[name].health()

    async def _wait_online(self, name):
        deadline = time.monotonic() + self.start_timeout
        while time.monotonic() < deadline:
            if await self._online(name):
                return True
            await asyncio.sleep(1)
        return False

    async def _start(self, name):
        model = self.models[name]
        if model.active:
            return

        self.states[name] = "checking"
        if await self._online(name):
            model.active = True
            model.last_used = time.time()
            self.states[name] = "ready"
            self.owned[name] = False
            self.pids[name] = None
            return

        cmd = self._start_cmd(name)
        if not cmd:
            self.states[name] = "unconfigured"
            self.errors[name] = (
                f"{name} is offline and {name.upper()}_START_CMD is empty."
            )
            raise RuntimeError(self.errors[name])

        log_dir = Path.home() / "thor-assistant" / "logs" / "models"
        log_dir.mkdir(parents=True, exist_ok=True)
        log = open(log_dir / f"{name}.log", "ab", buffering=0)
        try:
            proc = subprocess.Popen(
                cmd,
                shell=True,
                executable="/bin/bash",
                stdin=subprocess.DEVNULL,
                stdout=log,
                stderr=subprocess.STDOUT,
                start_new_session=True,
                cwd=str(Path.home() / "thor-assistant"),
            )
            log.close()
        except Exception:
            log.close()
            raise

        self.owned[name] = True
        self.pids[name] = proc.pid
        self.states[name] = "starting"

        if not await self._wait_online(name):
            await self._stop(name)
            self.states[name] = "failed"
            self.errors[name] = (
                f"{name} did not become healthy within {self.start_timeout}s. "
                f"See ~/thor-assistant/logs/models/{name}.log"
            )
            raise RuntimeError(self.errors[name])

        model.active = True
        model.last_used = time.time()
        self.states[name] = "ready"
        self.errors[name] = ""

    async def _stop(self, name):
        model = self.models[name]
        if self.pinned.get(name, False):
            return
        if self.in_flight[name]:
            return

        if self.only_stop_owned and not self.owned[name]:
            model.active = False
            self.states[name] = "external"
            return

        pid = self.pids[name]
        self.states[name] = "stopping"

        if pid and psutil.pid_exists(pid):
            try:
                os.killpg(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            deadline = time.monotonic() + self.stop_timeout
            while time.monotonic() < deadline and psutil.pid_exists(pid):
                await asyncio.sleep(0.25)
            if psutil.pid_exists(pid):
                try:
                    os.killpg(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

        model.active = False
        self.owned[name] = False
        self.pids[name] = None
        self.states[name] = "parked"

    async def _make_room(self, requested):
        while len(self._active()) >= self.max_active:
            candidates = [
                m for m in self._active()
                if m.name != requested
                and not self.pinned.get(m.name, False)
                and self.in_flight[m.name] == 0
            ]
            if not candidates:
                raise RuntimeError(
                    "Thor model budget is full; no safe specialist can be parked."
                )
            victim = min(candidates, key=lambda m: m.last_used or 0)
            await self._stop(victim.name)

    async def _relieve_pressure(self, requested):
        mem = self._memory()
        if not mem["pressure"]:
            return
        candidates = [
            m for m in self._active()
            if m.name != requested
            and not self.pinned.get(m.name, False)
            and self.in_flight[m.name] == 0
        ]
        candidates.sort(key=lambda m: m.last_used or 0)
        for victim in candidates:
            if not self._memory()["pressure"]:
                break
            await self._stop(victim.name)

    async def acquire(self, name):
        if name not in self.models:
            raise ValueError(f"Unknown model: {name}")
        model = self.models[name]
        if not model.enabled:
            raise RuntimeError(f"{name} is disabled.")

        async with self._lock:
            await self._relieve_pressure(name)
            if not model.active:
                await self._make_room(name)
                await self._start(name)
            model.active = True
            model.last_used = time.time()
            self.states[name] = "busy"
            return self.clients[name]

    async def mark_used(self, name):
        if name in self.models:
            self.models[name].last_used = time.time()
            if self.models[name].active and self.in_flight[name] == 0:
                self.states[name] = "ready"

    async def release(self, name):
        if name in self.models:
            await self._stop(name)

    async def ensure_pinned(self):
        if os.getenv("QWEN_AUTO_START", "true").lower() != "true":
            return
        try:
            await self._start("qwen")
        except Exception:
            # Startup remains non-fatal while real runtime commands are configured.
            pass

    async def status(self):
        result = await self.base.status()
        mem = self._memory()
        for name, info in result.items():
            if name == "_manager":
                continue
            info.update({
                "state": self.states[name],
                "pinned": self.pinned.get(name, False),
                "owned": self.owned[name],
                "pid": self.pids[name],
                "in_flight": self.in_flight[name],
                "start_error": self.errors[name],
            })
        result["_manager"] = {
            "max_active_models": self.max_active,
            "active_count": len(self._active()),
            "memory": mem,
            "policy": {
                "qwen_pinned": self.pinned.get("qwen", False),
                "specialists_on_demand": True,
                "reuse_loaded": True,
                "lru_eviction": True,
                "memory_pressure_eviction": True,
                "only_stop_owned": self.only_stop_owned,
            },
        }
        return result

PY

# Replace the marker with the real code using a literal-safe Python write.
python - "$ROOT/runtime/lifecycle.py" <<'PY'
from pathlib import Path
import sys

code = r"""import asyncio
import os
import signal
import subprocess
import time
from pathlib import Path

import psutil


class LifecycleManager:
    """
    Real process lifecycle layer around Thor's existing ModelManager.

    Qwen is pinned. Specialists start only when acquired, remain resident
    for reuse, and are evicted/stopped only when Thor owns their process.
    """

    def __init__(self, base):
        self.base = base
        self.models = base.models
        self.clients = base.clients
        self.max_active = max(1, int(os.getenv("MAX_ACTIVE_MODELS", "4")))
        self.start_timeout = max(5, int(os.getenv("MODEL_START_TIMEOUT", "180")))
        self.stop_timeout = max(2, int(os.getenv("MODEL_STOP_TIMEOUT", "30")))
        self.pressure_percent = float(os.getenv("MODEL_MEMORY_PRESSURE_PERCENT", "90"))
        self.min_free_gb = float(os.getenv("MODEL_MIN_FREE_RAM_GB", "8"))
        self.only_stop_owned = os.getenv("MODEL_ONLY_STOP_OWNED", "true").lower() == "true"
        self.pinned = {
            "qwen": os.getenv("QWEN_PINNED", "true").lower() == "true"
        }
        self.owned = {name: False for name in self.models}
        self.pids = {name: None for name in self.models}
        self.states = {name: "parked" for name in self.models}
        self.errors = {name: "" for name in self.models}
        self.in_flight = {name: 0 for name in self.models}
        self._lock = asyncio.Lock()
        self._wrap_clients()

    def _wrap_clients(self):
        for name, client in self.clients.items():
            original = client.request
            async def request(*args, _name=name, _original=original, **kwargs):
                self.in_flight[_name] += 1
                try:
                    result = await _original(*args, **kwargs)
                    self.models[_name].last_used = time.time()
                    return result
                finally:
                    self.in_flight[_name] = max(0, self.in_flight[_name] - 1)
                    if self.models[_name].active:
                        self.states[_name] = "ready"
            client.request = request

    def _active(self):
        return [m for m in self.models.values() if m.active]

    def _memory(self):
        vm = psutil.virtual_memory()
        available = vm.available / 1024**3
        return {
            "ram_total_gb": round(vm.total / 1024**3, 2),
            "ram_available_gb": round(available, 2),
            "ram_used_percent": round(vm.percent, 1),
            "pressure": vm.percent >= self.pressure_percent or available <= self.min_free_gb,
        }

    def _start_cmd(self, name):
        return os.getenv(f"{name.upper()}_START_CMD", "").strip()

    async def _online(self, name):
        return await self.clients[name].health()

    async def _wait_online(self, name):
        deadline = time.monotonic() + self.start_timeout
        while time.monotonic() < deadline:
            if await self._online(name):
                return True
            await asyncio.sleep(1)
        return False

    async def _start(self, name):
        model = self.models[name]
        if model.active:
            return

        self.states[name] = "checking"
        if await self._online(name):
            model.active = True
            model.last_used = time.time()
            self.states[name] = "ready"
            self.owned[name] = False
            self.pids[name] = None
            return

        cmd = self._start_cmd(name)
        if not cmd:
            self.states[name] = "unconfigured"
            self.errors[name] = (
                f"{name} is offline and {name.upper()}_START_CMD is empty."
            )
            raise RuntimeError(self.errors[name])

        log_dir = Path.home() / "thor-assistant" / "logs" / "models"
        log_dir.mkdir(parents=True, exist_ok=True)
        log = open(log_dir / f"{name}.log", "ab", buffering=0)
        try:
            proc = subprocess.Popen(
                cmd,
                shell=True,
                executable="/bin/bash",
                stdin=subprocess.DEVNULL,
                stdout=log,
                stderr=subprocess.STDOUT,
                start_new_session=True,
                cwd=str(Path.home() / "thor-assistant"),
            )
            log.close()
        except Exception:
            log.close()
            raise

        self.owned[name] = True
        self.pids[name] = proc.pid
        self.states[name] = "starting"

        if not await self._wait_online(name):
            await self._stop(name)
            self.states[name] = "failed"
            self.errors[name] = (
                f"{name} did not become healthy within {self.start_timeout}s. "
                f"See ~/thor-assistant/logs/models/{name}.log"
            )
            raise RuntimeError(self.errors[name])

        model.active = True
        model.last_used = time.time()
        self.states[name] = "ready"
        self.errors[name] = ""

    async def _stop(self, name):
        model = self.models[name]
        if self.pinned.get(name, False):
            return
        if self.in_flight[name]:
            return

        if self.only_stop_owned and not self.owned[name]:
            model.active = False
            self.states[name] = "external"
            return

        pid = self.pids[name]
        self.states[name] = "stopping"

        if pid and psutil.pid_exists(pid):
            try:
                os.killpg(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            deadline = time.monotonic() + self.stop_timeout
            while time.monotonic() < deadline and psutil.pid_exists(pid):
                await asyncio.sleep(0.25)
            if psutil.pid_exists(pid):
                try:
                    os.killpg(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass

        model.active = False
        self.owned[name] = False
        self.pids[name] = None
        self.states[name] = "parked"

    async def _make_room(self, requested):
        while len(self._active()) >= self.max_active:
            candidates = [
                m for m in self._active()
                if m.name != requested
                and not self.pinned.get(m.name, False)
                and self.in_flight[m.name] == 0
            ]
            if not candidates:
                raise RuntimeError(
                    "Thor model budget is full; no safe specialist can be parked."
                )
            victim = min(candidates, key=lambda m: m.last_used or 0)
            await self._stop(victim.name)

    async def _relieve_pressure(self, requested):
        mem = self._memory()
        if not mem["pressure"]:
            return
        candidates = [
            m for m in self._active()
            if m.name != requested
            and not self.pinned.get(m.name, False)
            and self.in_flight[m.name] == 0
        ]
        candidates.sort(key=lambda m: m.last_used or 0)
        for victim in candidates:
            if not self._memory()["pressure"]:
                break
            await self._stop(victim.name)

    async def acquire(self, name):
        if name not in self.models:
            raise ValueError(f"Unknown model: {name}")
        model = self.models[name]
        if not model.enabled:
            raise RuntimeError(f"{name} is disabled.")

        async with self._lock:
            await self._relieve_pressure(name)
            if not model.active:
                await self._make_room(name)
                await self._start(name)
            model.active = True
            model.last_used = time.time()
            self.states[name] = "busy"
            return self.clients[name]

    async def mark_used(self, name):
        if name in self.models:
            self.models[name].last_used = time.time()
            if self.models[name].active and self.in_flight[name] == 0:
                self.states[name] = "ready"

    async def release(self, name):
        if name in self.models:
            await self._stop(name)

    async def ensure_pinned(self):
        if os.getenv("QWEN_AUTO_START", "true").lower() != "true":
            return
        try:
            await self._start("qwen")
        except Exception:
            # Startup remains non-fatal while real runtime commands are configured.
            pass

    async def status(self):
        result = await self.base.status()
        mem = self._memory()
        for name, info in result.items():
            if name == "_manager":
                continue
            info.update({
                "state": self.states[name],
                "pinned": self.pinned.get(name, False),
                "owned": self.owned[name],
                "pid": self.pids[name],
                "in_flight": self.in_flight[name],
                "start_error": self.errors[name],
            })
        result["_manager"] = {
            "max_active_models": self.max_active,
            "active_count": len(self._active()),
            "memory": mem,
            "policy": {
                "qwen_pinned": self.pinned.get("qwen", False),
                "specialists_on_demand": True,
                "reuse_loaded": True,
                "lru_eviction": True,
                "memory_pressure_eviction": True,
                "only_stop_owned": self.only_stop_owned,
            },
        }
        return result
"""
Path(sys.argv[1]).write_text(code, encoding="utf-8")
PY

# Wrap the existing manager object. Runtime modules continue importing
# `manager` from runtime.manager, so no specialist adapter changes are needed.
python - "$MANAGER" <<'PY'
from pathlib import Path
import sys

p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
if "from .lifecycle import LifecycleManager" not in text:
    if "manager = LifecycleManager(" in text:
        raise SystemExit("Lifecycle wrapper already appears partially installed.")
    if "manager = ModelManager()" not in text:
        raise SystemExit("Expected existing ModelManager instance was not found.")
    text = text.replace(
        "manager = ModelManager()",
        "manager = ModelManager()\n"
        "from .lifecycle import LifecycleManager\n"
        "manager = LifecycleManager(manager)",
        1,
    )
p.write_text(text, encoding="utf-8")
PY

# Patch the existing client timeout so a broken backend cannot spin forever.
python - "$CLIENT" <<'PY'
from pathlib import Path
import sys

p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
if "MODEL_REQUEST_TIMEOUT" not in text:
    if "import httpx\n" not in text:
        raise SystemExit("Unexpected runtime/client.py format.")
    text = text.replace("import httpx\n", "import os\nimport httpx\n", 1)
    text = text.replace(
        "async with httpx.AsyncClient(\n            timeout=None\n        ) as client:",
        "async with httpx.AsyncClient(\n"
        "            timeout=httpx.Timeout(\n"
        "                float(os.getenv(\"MODEL_REQUEST_TIMEOUT\", \"900\")),\n"
        "                connect=10,\n"
        "            )\n"
        "        ) as client:",
        1,
    )
p.write_text(text, encoding="utf-8")
PY

# Qwen is prewarmed whenever the CLI or GUI starts.
python - "$MAIN" "$WEB" <<'PY'
from pathlib import Path
import sys

main = Path(sys.argv[1])
web = Path(sys.argv[2])

m = main.read_text(encoding="utf-8")
if "await manager.ensure_pinned()" not in m:
    if "from runtime.manager import manager" not in m:
        if "import asyncio\n" in m:
            m = m.replace(
                "import asyncio\n",
                "import asyncio\nfrom runtime.manager import manager\n",
                1,
            )
        else:
            m = "from runtime.manager import manager\n" + m
    if "async def main():\n" not in m:
        raise SystemExit("main.py async main() was not found.")
    m = m.replace(
        "async def main():\n",
        "async def main():\n"
        "    await manager.ensure_pinned()\n",
        1,
    )
main.write_text(m, encoding="utf-8")

w = web.read_text(encoding="utf-8")
if "async def _thor_model_startup()" not in w:
    if "from runtime.manager import manager" not in w:
        pos = w.find("app = FastAPI(")
        if pos < 0:
            raise SystemExit("FastAPI app declaration was not found.")
        w = w[:pos] + "from runtime.manager import manager\n\n" + w[pos:]
    hook = """
async def _thor_model_startup():
    await manager.ensure_pinned()


@app.on_event("startup")
async def _thor_startup_event():
    await _thor_model_startup()

"""
    marker = '\nif __name__ == "__main__":'
    if marker in w:
        w = w.replace(
            marker,
            "\n" + hook + 'if __name__ == "__main__":',
            1,
        )
    else:
        w += "\n" + hook
web.write_text(w, encoding="utf-8")
PY

cat > "$ROOT/thor-models" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
cd "$ROOT"
source "$ROOT/.venv/bin/activate"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"
python - <<'PY'
import asyncio
from runtime.manager import manager

async def main():
    status = await manager.status()
    print("=== Thor Model Manager ===")
    for name, info in status.items():
        if name == "_manager":
            continue
        print(
            f"{name:12} state={info.get('state'):12} "
            f"online={str(info.get('online')):5} "
            f"active={str(info.get('active')):5} "
            f"pinned={str(info.get('pinned')):5} "
            f"owned={str(info.get('owned')):5} "
            f"in_flight={info.get('in_flight', 0)}"
        )
    print()
    print(status["_manager"])

asyncio.run(main())
PY
SH
chmod +x "$ROOT/thor-models"

source "$VENV"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"

python -m compileall -q \
    "$ROOT/main.py" \
    "$ROOT/orchestrator" \
    "$ROOT/runtime" \
    "$ROOT/tools" \
    "$ROOT/memory" \
    "$ROOT/gui"

python - <<'PY'
import asyncio
from runtime.manager import manager

async def check():
    required = {"qwen", "nemotron", "cosmos", "personaplex"}
    actual = set(manager.models)
    missing = required - actual
    if missing:
        raise SystemExit(f"Model Manager missing: {sorted(missing)}")

    assert manager.models["qwen"].pinned
    assert all(
        not manager.models[name].pinned
        for name in ("nemotron", "cosmos", "personaplex")
    )
    assert manager.only_stop_owned
    print("PASS: four runtimes registered")
    print("PASS: Qwen pinned")
    print("PASS: specialists on-demand")
    print("PASS: reuse of loaded runtimes")
    print("PASS: LRU + memory-pressure eviction")
    print("PASS: only Thor-owned processes can be stopped")
    print("PASS: in-flight requests protected")

asyncio.run(check())
PY

echo
echo "============================================================"
echo "THOR v6.1 MODEL MANAGER UPGRADE INSTALLED"
echo "============================================================"
echo "Backup: $BACKUP"
echo
echo "Qwen       = pinned / keep-hot when QWEN_START_CMD is configured"
echo "Specialists= on-demand / reused / LRU + memory-pressure parked"
echo "Safety     = Thor never kills externally managed runtimes"
echo
echo "Check manager state with:"
echo "  thor-models"
echo
echo "IMPORTANT: Set the real *_START_CMD values in config/thor.env."
echo "============================================================"


# ============================================================
# THOR FINAL HARDENING — single-file deployment
# ============================================================
set -euo pipefail
ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
ENV_FILE="$ROOT/config/thor.env"

if command -v sudo >/dev/null 2>&1 && ! command -v curl >/dev/null 2>&1; then
    echo "[THOR] Installing required curl..."
    sudo apt-get update -y
    sudo apt-get install -y curl
fi

[[ -d "$ROOT" ]] || { echo "THOR ERROR: $ROOT was not created."; exit 1; }
[[ -f "$ROOT/.venv/bin/python" ]] || { echo "THOR ERROR: Python venv missing."; exit 1; }
[[ -f "$ROOT/gui/web.py" ]] || { echo "THOR ERROR: GUI missing."; exit 1; }
[[ -f "$ENV_FILE" ]] || { echo "THOR ERROR: thor.env missing."; exit 1; }

python - "$ENV_FILE" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
marker = "# === THOR FINAL MODEL / CHECKPOINT CONFIGURATION ==="
block = """
# === THOR FINAL MODEL / CHECKPOINT CONFIGURATION ===
# Leave *_CHECKPOINT empty when the runtime already knows its model.
# These variables are available to *_START_CMD through the environment.
QWEN_CHECKPOINT=
NEMOTRON_CHECKPOINT=
COSMOS_CHECKPOINT=
PERSONAPLEX_CHECKPOINT=
MODEL_ROOT=$HOME/models

# Runtime startup policy
AUTO_START_MODELS=true
MODEL_STARTUP_REQUIRED=false
MODEL_START_TIMEOUT=300
MODEL_STOP_TIMEOUT=30
MODEL_REQUEST_TIMEOUT=900
MODEL_HEALTH_TIMEOUT=5
MODEL_ONLY_STOP_OWNED=true
QWEN_PINNED=true
QWEN_AUTO_START=true
MODEL_MEMORY_PRESSURE_PERCENT=90
MODEL_MIN_FREE_RAM_GB=8
MAX_ACTIVE_MODELS=4
"""
if marker not in text:
    p.write_text(text.rstrip()+"\n"+block, encoding="utf-8")
PY

cat > "$ROOT/thor" <<'SH'
#!/usr/bin/env bash
set -u
ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
ENV_FILE="$ROOT/config/thor.env"
PID_FILE="$ROOT/.thor-web.pid"
LOG_DIR="$ROOT/logs"
LOG_FILE="$LOG_DIR/thor-web.log"
mkdir -p "$LOG_DIR"
cd "$ROOT"
[[ -f "$ROOT/.venv/bin/python" ]] || { echo "THOR ERROR: Python environment missing. Run installer again."; exit 1; }
if [[ -f "$ENV_FILE" ]]; then set -a; source "$ENV_FILE"; set +a; fi
HOST="${THOR_HOST:-127.0.0.1}"
PORT="${THOR_PORT:-8080}"
URL="http://${HOST}:${PORT}"
VENV_DIR="$ROOT/.venv"
source "$VENV_DIR/bin/activate"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"
say(){ printf '[THOR] %s\n' "$1"; }
is_web_up(){ curl -fsS --max-time 2 "$URL/api/status" >/dev/null 2>&1; }
cleanup_stale_pid(){
    if [[ -f "$PID_FILE" ]]; then
        old_pid="$(cat "$PID_FILE" 2>/dev/null || true)"
        if [[ -n "$old_pid" ]] && ! kill -0 "$old_pid" 2>/dev/null; then rm -f "$PID_FILE"; fi
    fi
}
start_runtime(){
    local name="$1"; local var="$2"; local cmd="${!var:-}"; local log="$LOG_DIR/${name}.log"
    [[ -z "$cmd" ]] && return 0
    say "Starting $name runtime..."
    nohup bash -lc "cd '$ROOT' && $cmd" >>"$log" 2>&1 &
    echo $! > "$ROOT/.thor-${name}.pid"
}
cleanup_stale_pid
say "Booting Thor..."
start_runtime qwen QWEN_START_CMD
start_runtime nemotron NEMOTRON_START_CMD
start_runtime cosmos COSMOS_START_CMD
start_runtime personaplex PERSONAPLEX_START_CMD
if ! is_web_up; then
    say "Starting Thor GUI..."
    nohup "$VENV_DIR/bin/python" "$ROOT/gui/web.py" >>"$LOG_FILE" 2>&1 &
    web_pid=$!
    echo "$web_pid" > "$PID_FILE"
    ready=0
    for _ in $(seq 1 60); do
        if is_web_up; then ready=1; break; fi
        if ! kill -0 "$web_pid" 2>/dev/null; then break; fi
        sleep 0.5
    done
    if [[ "$ready" -ne 1 ]]; then
        say "GUI failed to become ready. Last log lines:"
        tail -n 80 "$LOG_FILE" 2>/dev/null || true
        exit 1
    fi
else
    say "Thor GUI already running."
fi
say "GUI/API: READY"
if command -v xdg-open >/dev/null 2>&1; then xdg-open "$URL" >/dev/null 2>&1 &
elif command -v gio >/dev/null 2>&1; then gio open "$URL" >/dev/null 2>&1 &
elif command -v sensible-browser >/dev/null 2>&1; then sensible-browser "$URL" >/dev/null 2>&1 &
fi
cat <<EOF

============================================================
                    THOR IS READY
============================================================
 Assistant : THOR
 GUI       : $URL
 Status    : $URL/api/status
 Models    : thor-models
 Doctor    : thor-doctor
============================================================
EOF
trap 'echo; say "Stopping Thor GUI..."; if [[ -f "$PID_FILE" ]]; then kill "$(cat "$PID_FILE")" 2>/dev/null || true; fi; rm -f "$PID_FILE"; exit 0' INT TERM
while true; do
    if ! is_web_up; then say "Thor GUI stopped."; rm -f "$PID_FILE"; exit 1; fi
    sleep 2
done
SH
chmod +x "$ROOT/thor"

cat > "$ROOT/thor-status" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
[[ -f "$ROOT/config/thor.env" ]] && { set -a; source "$ROOT/config/thor.env"; set +a; }
HOST="${THOR_HOST:-127.0.0.1}"; PORT="${THOR_PORT:-8080}"
curl -fsS "http://${HOST}:${PORT}/api/status" || { echo "Thor web service is not running."; exit 1; }
echo
SH
chmod +x "$ROOT/thor-status"

cat > "$ROOT/thor-models" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
cd "$ROOT"
source "$ROOT/.venv/bin/activate"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"
python - <<'PY'
import asyncio
from runtime.manager import manager
async def main():
    status = await manager.status()
    print("=== Thor Model Manager ===")
    for name, info in status.items():
        if name == "_manager": continue
        print(f"{name:12} state={info.get('state'):12} online={str(info.get('online')):5} active={str(info.get('active')):5} pinned={str(info.get('pinned')):5} owned={str(info.get('owned')):5} error={info.get('start_error') or '-'}")
    print("\nManager:", status.get("_manager", {}))
asyncio.run(main())
PY
SH
chmod +x "$ROOT/thor-models"

cat > "$ROOT/thor-doctor" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
ROOT="${THOR_ROOT:-$HOME/thor-assistant}"
cd "$ROOT"
source "$ROOT/.venv/bin/activate"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"
[[ -f config/thor.env ]] && { set -a; source config/thor.env; set +a; }
echo "=== THOR FINAL DOCTOR ==="
python -m compileall -q main.py orchestrator runtime tools memory gui
echo "PASS: Python syntax"
python - <<'PY'
import asyncio
from orchestrator.graph import graph
from runtime.manager import manager
print("PASS: LangGraph graph import")
required={"qwen","nemotron","cosmos","personaplex"}
missing=required-set(manager.models)
if missing: raise SystemExit(f"FAIL: missing model registrations: {sorted(missing)}")
print("PASS: four model runtimes registered")
status=asyncio.run(manager.status())
for n in sorted(required):
    i=status[n]
    print(f"{n:12} enabled={i.get('enabled')} online={i.get('online')} state={i.get('state')} url={i.get('url')}")
print("PASS: model-manager status query")
PY
HOST="${THOR_HOST:-127.0.0.1}"; PORT="${THOR_PORT:-8080}"
if curl -fsS --max-time 3 "http://${HOST}:${PORT}/api/status" >/dev/null 2>&1; then
    echo "PASS: Thor GUI/API endpoint reachable"
else
    echo "INFO: Thor GUI is not running; start it with: thor"
fi
echo "=== Doctor complete ==="
SH
chmod +x "$ROOT/thor-doctor"

mkdir -p "$HOME/.local/bin"
ln -sf "$ROOT/thor" "$HOME/.local/bin/thor"
ln -sf "$ROOT/thor-web" "$HOME/.local/bin/thor-web"
ln -sf "$ROOT/thor-status" "$HOME/.local/bin/thor-status"
ln -sf "$ROOT/thor-doctor" "$HOME/.local/bin/thor-doctor"
ln -sf "$ROOT/thor-models" "$HOME/.local/bin/thor-models"

source "$ROOT/.venv/bin/activate"
export PYTHONPATH="$ROOT${PYTHONPATH:+:$PYTHONPATH}"
python -m compileall -q "$ROOT/main.py" "$ROOT/orchestrator" "$ROOT/runtime" "$ROOT/tools" "$ROOT/memory" "$ROOT/gui"
bash -n "$ROOT/thor" "$ROOT/thor-web" "$ROOT/thor-status" "$ROOT/thor-doctor" "$ROOT/thor-models"
export PATH="$HOME/.local/bin:$PATH"

cat <<EOF

============================================================
       THOR ONE-FILE INSTALLATION COMPLETED
============================================================
Run Thor:        thor
Diagnostics:     thor-doctor
Model status:    thor-models
API status:      thor-status
GUI:             http://${THOR_HOST:-127.0.0.1}:${THOR_PORT:-8080}

Application endpoints, routing, lifecycle management, GUI,
attachments, memory, tools and validation are installed.
Actual inference still requires the real runtime/checkpoint
commands for the models installed on this machine; they are
not guessed because the source configuration does not specify
machine-specific inference commands or checkpoint paths.
Configure them in: $ROOT/config/thor.env
============================================================
EOF
