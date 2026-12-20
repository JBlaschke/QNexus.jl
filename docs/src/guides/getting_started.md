# Getting Started

## Installation

`QNexus.jl` requires **Julia 1.10+** and uses only `HTTP.jl`, `JSON.jl`,
`URIs.jl`, and Julia standard libraries (`Base64`, `Dates`, `UUIDs`).

```julia
using Pkg
Pkg.develop(url = "https://github.com/JBlaschke/QNexus.jl.git")
```

To enable seamless `Guppy.jl` compilation and upload via `QNexusGuppyExt`,
install and load `Guppy` alongside `QNexus`.

## Configuration

[`NexusConfig`](@ref) reads defaults from environment variables and the
optional dotenv file at `NEXUS_CONFIG_FILE` (default `~/.qnexus/config`):

```@example gs_cfg
using QNexus

cfg = NexusConfig(;
    protocol     = "https",
    domain       = region_hostname(:us),
    port         = 443,
    store_tokens = false
)
base_url(cfg)
```

## Authentication

Choose the flow that fits your environment:

- **Interactive workstation**: `login()` runs the OAuth device-authorization
  flow and stores tokens in `~/.qnx/auth/{id.json,token.json}` (compatible with
  Python `qnx login`).
- **HPC / headless job**: `login_with_token(refresh_token)` exchanges
  `myqos_oat` for `myqos_id` purely in memory without writing to disk.
- **Direct credentials**: `login_with_credentials(email, password; mfa_code)`
  calls `POST /auth/login` (and `/auth/mfa_challenge` if requested).

All authenticated requests automatically refresh `myqos_id` once on HTTP `401`
under a `ReentrantLock` (deduplicated across concurrent tasks), and idempotent
requests retry transient `429`/`502`/`503`/`504` responses and socket errors
with bounded exponential backoff (`NEXUS_MAX_RETRIES`,
`NEXUS_RETRY_BACKOFF_SECONDS`, `NEXUS_CONNECT_TIMEOUT_SECONDS`,
`NEXUS_READ_TIMEOUT_SECONDS`). Sessions started with
[`login_with_token`](@ref) stay strictly in memory across token refreshes.

WebSocket status streams (`ws(s)://.../api/jobs/v1beta3/{id}/attributes/status/ws`)
use the same cookie header and automatic single `401` refresh via
[`open_ws`](@ref).

## Working with Projects & HUGR Programs

```julia
proj = get_or_create_project("My-Experiment")

with_project(proj) do
    href = upload_hugr("bell.hugr"; name = "bell_v1")
    job = start_execute_job(
        href, 1000, HeliosConfig(; system_name = "Helios-1E");
        name = "bell_run"
    )
    wait_for(job)
    refs = job_results(job)
    res = download_result(refs[1])
    println(bitstring_counts(res, ["c0", "c1"]))
end
```

Or use [`execute`](@ref) to upload, submit, wait, and download in a single call.

## Python `qnexus`-Style Submodules & Tables

You can also mirror Python `qnexus` using submodule namespaces and
[`df`](@ref) (which renders as an HTML table in Jupyter and converts to a
`DataFrames.DataFrame` when `DataFrames.jl` is loaded):

```julia
import QNexus as qnx

qnx.auth.login()
qnx.devices.get_all() |> qnx.df
qnx.projects.get_all() |> qnx.df
qnx.circuits.get_all() |> qnx.df
```
