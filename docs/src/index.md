# QNexus.jl

A **pure-Julia, HPC-ready client for the Quantinuum Nexus REST API**
(`nexus.quantinuum.com` / `nexus.quantinuum.sg`) with **zero Python runtime
dependencies**.

`QNexus.jl` pairs natively with
[`Guppy.jl`](https://github.com/JBlaschke/Guppy.jl) via the `QNexusGuppyExt`
weak-dependency extension, enabling hybrid quantum–HPC workflows written
end-to-end in Julia.

## Key Features

- **Zero-Python REST Client**: Directly targets Nexus JSON:API endpoints for
  authentication, projects, HUGR programs, execute jobs, chunked `QsysResult`
  streams, and devices.
- **HPC-Friendly Auth & Retries**: Strictly in-memory refresh-token auth
  ([`login_with_token`](@ref)), OAuth device flow ([`login`](@ref), atomic
  `0600` token files compatible with `~/.qnx/auth/`), direct credentials with
  MFA ([`login_with_credentials`](@ref)), deduplicated concurrent `401` token
  refresh, and bounded exponential-backoff retries on transient errors.
- **Task-Local Context & Batching**: [`with_client`](@ref),
  [`with_project`](@ref), [`with_properties`](@ref), [`with_scope`](@ref),
  [`with_target_region`](@ref), [`with_context`](@ref), and [`with_batch`](@ref)
  isolate concurrent Julia tasks and hardware batch sessions.
- **Push Notifications, Checkpointing, Async & Streaming**:
  [`wait_for`](@ref) defaults to [`HybridStrategy`](@ref) (instant WebSocket
  push via `HTTP.WebSockets` with automatic [`PollingStrategy`](@ref)
  fallback), alongside [`WebsocketStrategy`](@ref) and [`watch_job`](@ref).
  [`save_job_ref`](@ref) / [`resume_job`](@ref) provide Slurm-resilient
  recovery, [`execute_async`](@ref) runs asynchronously, and
  [`stream_results`](@ref) yields completed items with WebSocket-triggered
  wakeups.
- **Circuits, WASM & GPU Decoders**: TKET circuits ([`compile_circuit`](@ref)),
  WebAssembly modules ([`upload_wasm`](@ref)), and GPU decoder configs
  ([`upload_gpu_decoder_config`](@ref)).
- **Typed Backend Configs**: [`HeliosConfig`](@ref), [`HeliosEmulatorConfig`](@ref),
  [`QuantinuumConfig`](@ref), [`SeleneConfig`](@ref),
  [`SelenePlusConfig`](@ref), simulators, error models, and
  [`CustomBackendConfig`](@ref).
- **Result Analysis & Tables**: Multi-chunk [`fetch_qsys_result`](@ref) plus
  [`filter_shots`](@ref), [`counts`](@ref), [`bitstring_counts`](@ref),
  [`z_expectation`](@ref), [`z_expectation_stderr`](@ref),
  [`mean_result`](@ref), [`mean_result_stderr`](@ref),
  [`pauli_expectation`](@ref), [`to_register_bits`](@ref),
  [`register_counts`](@ref), and `Tables.jl` / `DataFrames.jl` extensions.

## Quick Example

```@example home_qsys
using QNexus

res = QsysResult([
    QsysShot(["c0" => 0, "c1" => 0]),
    QsysShot(["c0" => 1, "c1" => 1]),
    QsysShot(["c0" => 0, "c1" => 0]),
    QsysShot(["c0" => 1, "c1" => 1])
])

(
    hist = bitstring_counts(res, ["c0", "c1"]),
    z0   = z_expectation(res, "c0")
)
```

## Documentation Map

- [Getting Started](@ref): Installation, configuration, authentication, and
  running jobs with a mock or live client.
- [HPC & Guppy.jl](@ref): In-memory tokens, task-local context, and submitting
  `@guppy` programs via `QNexusGuppyExt`.
- [Backends & Results](@ref): Configuring Helios/Quantinuum/Selene targets and
  analyzing `QsysResult` streams.
- [API Reference](@ref): Docstrings for all exported symbols.
