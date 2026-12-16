# LLM Setup — Local LLM Stack on Strix Halo (Miniforum MS-S1 Max)

Base document. Holds the **minimal explanations of why** the local LLM stack is
configured the way it is, plus the **setup steps with copy-paste commands**.

Deep troubleshooting, experiments, and extra stuff tried live: see
`TROUBLESHOOTING.md`.

---

## 0. Machine & stack (why)

- **Machine:** Miniforum MS-S1 Max, AMD Ryzen AI Max+ "P495" (Strix Halo, gfx1151),
  Radeon 8060S iGPU.
- **RAM:** 192 GB unified (this box) / 128 GB (fresh MS-S1 395) — see `TROUBLESHOOTING.md` §A5.
- **OS:** Ubuntu 26.04 "Resolute" (Wayland).
- **Stack:** ROCm 10.1 (system) + Ollama (Docker, `ollama/ollama:rocm`, root) + Open WebUI.

## 1. Setup steps (copy-paste)

Ordered sequence: (SSH key setup → encryption → repo adds → apt install → docker) these steps from README.md → ollama → ...

### 1.1 — Ollama compose file
Path: `~/docker/ollama/docker-compose.yml` — full file:

```yaml
services:
  ollama:
    image: ollama/ollama:rocm
    container_name: ollama
    pull_policy: always
    restart: unless-stopped
    ports:
      - "11434:11434"
    volumes:
      - ollama_models:/root/.ollama/models
      - /home/<username>/models:/host-files
    devices:
      - /dev/kfd:/dev/kfd
      - /dev/dri:/dev/dri
    ipc: host
    environment:
      - OLLAMA_NUM_PARALLEL=3
      - OLLAMA_MAX_LOADED_MODELS=4
      - OLLAMA_KEEP_ALIVE=3600
      - OLLAMA_DEBUG=1
    healthcheck:
      test: ["CMD-SHELL", "timeout 2 bash -c ': > /dev/tcp/127.0.0.1/11434' || exit 1"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 15s

  open-webui:
    image: ghcr.io/open-webui/open-webui:main
    container_name: open-webui
    pull_policy: always
    restart: unless-stopped
    depends_on:
      ollama:
        condition: service_healthy
    ports:
      - "0.0.0.0:3000:8080"
    environment:
      - OLLAMA_BASE_URL=http://ollama:11434
      - WEBUI_AUTH=true
      # - DEFAULT_MODEL=qwen3.8-27b-bf16
    volumes:
      - open_webui_data:/app/backend/data

volumes:
  ollama_models:
  open_webui_data:
```

### 1.2 — Start Ollama
```bash
cd ~/docker/ollama
docker compose up -d
docker compose ps
docker compose logs -f ollama
```

### 1.3 — Open WebUI
- Open `http://<ip_address>:3000` — create the first account on first visit (admin).


### 2. — Verify
```bash
curl -s localhost:11434/api/version
curl -s localhost:11434/api/tags
```


## 3. Model inventory / how to add a model

Use `merge_gguf_model.sh` with your agent to import models into ollama container. The default location of the model inventoriy is `~/models`.

| Model | File | Size | Notes |
|---|---|---|---|
| `qwen3.8-27b-bf16` | `~/models/Qwen3.8-27B-BF16.gguf` | 53.8 GB | BF16; deep think; **no parallel requests** |
| `flint-bf16` | `~/models/flint-bf16-merged.gguf` | 79.5 GB | Flint 40B MoE BF16 (Recursive); **no parallel requests** |
| `qwen3.6-35b-a3b` | `~/models/Qwen3.6-35B-A3B-BF16.gguf` | 69.4 GB | MoE BF16 |


Adding a new model: see §2.0. Merged file is **kept** at end of merge (user preference).


## References

- AMD official ROCm install docs (authoritative, has Ubuntu 26.04 section):
  https://rocm.docs.amd.com/en/latest/install/rocm.html
- AMD ROCm apt repo (new, correct one for 26.04):
  https://stable.repo.amd.com/rocm/core/packages/ubuntu2604/
- Docker official docs (Ubuntu install):
  https://docs.docker.com/engine/install/ubuntu/
- Community writeups used during initial setup (predate the new AMD repo, but useful for Strix Halo specifics — GTT sizing, iGPU quirks):
  - https://note.com/a_244/n/n0470d851f36c?hl=en
  - https://www.reddit.com/r/MiniPCs/comments/1sb93jd/minisforum_mss1_max_and_others_setting_up_and/

## Why / decisions

- Two big BF16 models resident (27B + Flint 40B) → ~70 GB each; no parallel requests.
- Ollama in Docker w/ `ipc: host`, `--device /dev/kfd --dev/dri`, ROCm image, `OLLAMA_NUM_PARALLEL=3`

## Related

- Troubleshooting: `TROUBLESHOOTING.md`
- This doc: base minimal explanations of why.
