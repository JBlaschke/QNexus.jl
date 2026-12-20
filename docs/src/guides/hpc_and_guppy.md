# HPC & Guppy.jl

## Task-Local Multi-Task Workflows

`QNexus.jl` avoids shared mutable global state when scoping clients, projects,
and metadata properties:

- [`with_client`](@ref): isolate separate [`NexusClient`](@ref) instances (e.g.
  different regions or accounts) per Julia task.
- [`with_project`](@ref): override the active project inside a block without
  mutating sibling tasks.
- [`with_properties`](@ref): attach experiment metadata (such as optimization
  step or run ID) to every created project, HUGR upload, circuit, and job
  submitted inside the block.
- [`with_scope`](@ref) and [`with_target_region`](@ref): override the API
  scope or region per task; [`with_context`](@ref) updates several fields at
  once.
- [`with_batch`](@ref): group sequential `HeliosConfig` / `QuantinuumConfig`
  jobs under a shared batch UUID and optional `max_batch_cost`.

## Real-Time Push Notifications, Checkpointing, Async & Streaming

[`wait_for`](@ref) defaults to [`HybridStrategy`](@ref), opening
`wss://.../api/jobs/v1beta3/{id}/attributes/status/ws` via `HTTP.WebSockets`
for instant updates (up to `websocket_timeout = 600.0` s) and falling back to
[`PollingStrategy`](@ref) if the socket times out, drops, or fails upgrade on
a restrictive HPC proxy. Pass `strategy = WebsocketStrategy()` to require push
only, `strategy = PollingStrategy()` to disable WebSockets, or
`on_status = st -> @info st` to log live transitions:

```julia
for st in watch_job(job)
    @info "Job update" status = st.status queue_position = st.queue_position
end
```

For Slurm workflows whose walltime may expire while jobs sit in hardware queues:

```julia
job = start_execute_job(href, 1000, HeliosConfig(; system_name = "Helios-1E");
    name = "qpu_step_1"
)
save_job_ref("scratch/step1.json", job; metadata = Dict("iter" => 1))

# In a subsequent Slurm step:
results = resume_job("scratch/step1.json")
```

For concurrent submission and incremental batch retrieval:

- [`execute_async`](@ref) snapshots the caller's task-local client and context
  and returns a `Task`.
- [`stream_results`](@ref) wakes immediately on WebSocket status frames and
  yields `(item_index, QsysResult)` pairs over a `Channel` as individual batch
  items complete (falling back to polling under [`HybridStrategy`](@ref)).

## WASM Modules & GPU Decoders

Upload WebAssembly modules ([`upload_wasm`](@ref)) and GPU decoder configs
([`upload_gpu_decoder_config`](@ref)), then pass `wasm_module` or
`gpu_decoder_config` directly to [`start_execute_job`](@ref) or
[`execute`](@ref).

```@example hpc_ctx
using QNexus
using UUIDs

p1 = ProjectRef(uuid4(), Annotations(; name = "project-a"), nothing, false)
p2 = ProjectRef(uuid4(), Annotations(; name = "project-b"), nothing, false)

set_active_project!(p1)
inside = with_project(p2) do
    get_active_project().annotations.name
end
outside = get_active_project().annotations.name
set_active_project!(nothing)

(inside = inside, outside = outside)
```

## Pairing with `Guppy.jl` (`QNexusGuppyExt`)

`Guppy` is declared as a weak dependency in `QNexus.jl`'s `Project.toml`.
Whenever both packages are loaded in the same Julia session:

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

login_with_token(ENV["NEXUS_REFRESH_TOKEN"])
proj = get_or_create_project("Guppy-HPC")

with_project(proj) do
    # Compiles `bell`, uploads HUGR bytes, submits, polls, and downloads results
    res = execute(
        bell;
        n_shots        = 1000,
        backend_config = HeliosConfig(; system_name = "Helios-1E"),
        name           = "bell_helios"
    )
    println(QNexus.bitstring_counts(res, ["c0", "c1"]))
end
```

Note: both `Guppy` and `QNexus` export `counts`, `bitstring_counts`,
`z_expectation`, and `mean_result` for their respective result types, so
qualify them (e.g. `QNexus.bitstring_counts`) when both modules are loaded.

For parameterized circuits (such as VQE ansätze or MPS state preparation), pass
host arguments directly:

```julia
res = execute(
    tfim_vqe_circuit, θ, "ZZ";
    n_shots        = 2000,
    backend_config = HeliosConfig(; system_name = "Helios-1E"),
    name           = "vqe_zz"
)
```

You can also pass compiled `Guppy.HUGRPackage` values to [`upload_hugr`](@ref)
or [`execute`](@ref) (including batches `[pkg_zz, pkg_xx]`!).
