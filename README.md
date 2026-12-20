# QNexus.jl

[![CI](https://github.com/JBlaschke/QNexus.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/JBlaschke/QNexus.jl/actions/workflows/ci.yml)
[![Docs: Stable](https://img.shields.io/badge/docs-stable-blue.svg)](https://JBlaschke.github.io/QNexus.jl/stable/)
[![Docs: Dev](https://img.shields.io/badge/docs-dev-blue.svg)](https://JBlaschke.github.io/QNexus.jl/dev/)

A **pure-Julia, HPC-ready client for the Quantinuum Nexus REST API** (`nexus.quantinuum.com` / `nexus.quantinuum.sg`) with **zero Python runtime dependencies**.

Pairs natively with [`Guppy.jl`](https://github.com/JBlaschke/Guppy.jl) via the `QNexusGuppyExt` package extension so you can compile `@guppy` programs and submit them straight to Quantinuum Helios QPUs and emulators from Julia.

---

## Features

- **Python-Free Nexus Client**: Talks directly to Quantinuum Nexus REST endpoints (`/auth/*`, `/api/projects/v1beta2`, `/api/hugr/v1beta2`, `/api/hugr/v1beta`, `/api/circuits/v1beta2`, `/api/compilations/v1beta3`, `/api/wasm_modules/v1beta`, `/api/gpu_decoder_configs/v1beta`, `/api/jobs/v1beta3`, `/api/qsys_results/v1beta2/partial/{id}`, `/api/v5/available_devices`, `/api/machines/v1beta/{device}/status`) and WebSocket status streams (`wss://.../api/jobs/v1beta3/{id}/attributes/status/ws`).
- **HPC-Friendly Authentication & Resilience**:
  - `login_with_token(refresh_token)` — strictly in-memory cookie refresh, never touches `~/.qnx/auth/` even on subsequent `401` refreshes.
  - `login()` — OAuth device-authorization flow (RFC 8628 `slow_down`/`429` handling, atomic `0600` token writes compatible with `~/.qnx/auth/{id.json,token.json}`).
  - `login_with_credentials(email, password; mfa_code)` — direct login with MFA challenge support.
  - Deduplicated thread-safe `401` token refresh and bounded exponential-backoff retries with `Retry-After` on transient HTTP/network failures.
- **Task-Local Scoping & Batching**: `with_client`, `with_project`, `with_properties`, `with_scope`, `with_target_region`, `with_context`, and `with_batch` isolate concurrent Julia tasks and hardware batch sessions in hybrid quantum–HPC loops.
- **Instant WebSocket Push, Checkpointing, Async & Streaming**: `wait_for` defaults to `HybridStrategy()` (WebSocket push via `HTTP.WebSockets` with seamless `PollingStrategy` fallback, matching Python `qnexus`), alongside `WebsocketStrategy()`, `watch_job`, and `on_status`. `save_job_ref` / `load_job_ref` / `save_job_manifest` / `load_job_manifest` / `resume_job` survive Slurm walltimes; `execute_async` preserves task-local context; `stream_results` uses WebSocket wakeups to yield completed batch items incrementally over a `Channel`.
- **Circuits, WASM & GPU Decoders**: Upload/manage TKET circuits (`start_compile_job`, `compile_circuit`), WebAssembly modules (`upload_wasm`), and GPU decoder configs (`upload_gpu_decoder_config`).
- **Typed Backend Configs**: `HeliosConfig`, `HeliosEmulatorConfig`, `QuantinuumConfig`, `SeleneConfig`, `SelenePlusConfig`, `StatevectorSimulator`, `StabilizerSimulator`, `MatrixProductStateSimulator`, `QSystemErrorModel`, `DepolarizingErrorModel`, `NoErrorModel`, and `CustomBackendConfig`.
- **Chunked `QsysResult` Retrieval, Statistics & Tables**: Automatic multi-chunk fetching plus `filter_shots`, `counts`, `bitstring_counts`, `z_expectation`, `z_expectation_stderr`, `mean_result`, `mean_result_stderr`, `pauli_expectation`, `to_register_bits`, `register_counts`, and `Tables.jl` / `DataFrames.jl` extensions (`QNexusTablesExt`, `QNexusDataFramesExt`).
- **First-Class `Guppy.jl` Extension**: When both `Guppy` and `QNexus` are loaded, `upload_hugr`, `estimate_cost`, and `execute` accept `Guppy.HUGRPackage` and `@guppy` functions directly.

---

## Quick Start

```julia
using Guppy
using QNexus

@guppy function bell()
    q0 = qubit()
    q1 = qubit()
    h(q0)
    cx(q0, q1)
    result("c0", measure(q0))
    result("c1", measure(q1))
end

# Interactive login (or use `login_with_token(ENV["NEXUS_REFRESH_TOKEN"])` on HPC)
login()

proj = get_or_create_project("Guppy-Demo")
with_project(proj) do
    res = execute(
        bell;
        n_shots        = 1000,
        backend_config = HeliosConfig(; system_name = "Helios-1E"),
        name           = "bell_helios"
    )
    println(QNexus.bitstring_counts(res, ["c0", "c1"]))
end
```

Note: both `Guppy` and `QNexus` export `counts`, `bitstring_counts`, `z_expectation`, and `mean_result` for their respective result types, so qualify them (e.g., `QNexus.bitstring_counts`) when both packages are loaded.

### Python `qnexus`-Style Namespaces & Tables

If you prefer the Python `qnexus` layout, `QNexus.jl` also provides matching submodules and a zero-dependency `df(...)` table helper (with automatic HTML table rendering in Jupyter and optional `DataFrames.DataFrame` conversion when `DataFrames.jl` is loaded):

```julia
import QNexus as qnx

qnx.login()
qnx.devices.get_all() |> qnx.df
```

---

Run the offline mock example using the dedicated `examples/` environment:

```bash
julia --project=examples -e 'using Pkg; Pkg.develop(PackageSpec(path = pwd())); Pkg.instantiate()'
julia --project=examples examples/01_guppy_to_helios.jl --mock
```

## Running Tests

```bash
julia --project=. -e 'using Pkg; Pkg.test()'
```

## Documentation

Build the Documenter.jl documentation locally:

```bash
julia --project=docs -e '
    using Pkg
    Pkg.develop(PackageSpec(path = pwd()))
    Pkg.instantiate()
'
julia --project=docs docs/make.jl
```

Generated HTML is written to `docs/build/` (gitignored). Documentation is built and deployed automatically via `.github/workflows/docs.yml`.
