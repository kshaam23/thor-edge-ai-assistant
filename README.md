# Thor Edge AI Assistant

A fully local, multi-model AI assistant for the **NVIDIA Jetson AGX Thor**. A LangGraph orchestrator routes each request to the right model (language, vision-language, voice), keeps models loaded or unloaded as memory allows, and exposes everything through a web GUI and a small set of command-line tools. Nothing leaves the device.

Built during my Edge AI & Physical AI internship at L&T Technology Services.

## What it does

- **Request routing:** a router classifies each request and decides which models are needed (Qwen, Nemotron, Cosmos, PersonaPlex), then runs them in parallel where possible.
- **LangGraph orchestration:** the agent flow is a graph with shared state, so steps, branching and retries are explicit and easy to debug.
- **Model lifecycle manager:** a runtime manager tracks each model service, checks health endpoints, and loads or stops models on demand (`thor-models`). This keeps memory use under control on an edge device.
- **Tools:** sandboxed terminal (command allowlist, workspace-restricted), filesystem access, and a verification step for checking results.
- **Persistent memory:** conversation history is stored locally.
- **Web GUI (FastAPI):** chat with file attachments, Copy and Retry, served on `127.0.0.1:8080`.
- **Diagnostics:** `thor-doctor` and `thor-status` report the health of the app and each model service.

## Architecture

```
Web GUI (FastAPI)  ->  LangGraph orchestrator
                          |-- Router (decides which models are needed)
                          |-- Runtime manager (health checks, load / unload)
                          |      |-- Qwen        (127.0.0.1:8001)
                          |      |-- Nemotron    (127.0.0.1:8002)
                          |      |-- Cosmos      (127.0.0.1:8003)
                          |      |-- PersonaPlex (voice)
                          |-- Tools (terminal, filesystem, verification)
                          |-- Memory store
```

## Project layout (created by the installer)

```
thor-assistant/
  main.py              app entry point
  orchestrator/        state, router, LangGraph graph
  runtime/             client, model manager, per-model adapters
  tools/               terminal, filesystem, verification
  memory/              local conversation store
  gui/                 FastAPI web interface
  config/thor.env      ports, model URLs, workspace path
  thor, thor-web, thor-status, thor-doctor, thor-models   command-line tools
```

## Requirements

- NVIDIA Jetson AGX Thor (Linux)
- Python 3 with `venv`
- Model servers for the models you want to use (for example Qwen and Nemotron served locally). The installer sets up the application, routing, lifecycle management, GUI and tools. It does not download checkpoints or guess machine-specific inference commands.

## Install and run

```bash
bash Thor_ONE_FILE_INSTALLER_v6_1_FINAL.sh   # run once
thor                                          # start the assistant
```

Then open `http://127.0.0.1:8080`.

| Command | Purpose |
| --- | --- |
| `thor` | Start the assistant and web GUI |
| `thor-models` | Show and manage model status |
| `thor-status` | API status |
| `thor-doctor` | Full diagnostics |

Configure model URLs, ports and the workspace path in `config/thor.env`. Set the real inference commands and checkpoint paths for the models installed on your machine there.

## Security notes

- The server binds to `127.0.0.1` only. That is the main security boundary.
- The terminal tool only runs allowlisted executables. Docker is deliberately excluded because it can be escalated to host access.
- The allowlist is not a full sandbox (for example, `python` and `git` can execute code), so do not expose this service on a network.

## Results from the wider internship work

Benchmarks and write-ups from this work (Pi0.5 latency 627 to 320 ms, vLLM serving 25.3 to 87.2 tok/s, YOLO26-Pose on SiMa.ai Modalix) are in the portfolio deck: [add your Google Drive link here].

## Author

Kshmya Rakesh Panchal. ECE, PES University. BS Data Science, IIT Madras.
Kshmya.23rp@gmail.com
