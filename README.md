# QNexus.jl

[![CI](https://github.com/JBlaschke/QNexus.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/JBlaschke/QNexus.jl/actions/workflows/ci.yml)
[![Docs: Stable](https://img.shields.io/badge/docs-stable-blue.svg)](https://JBlaschke.github.io/QNexus.jl/stable/)
[![Docs: Dev](https://img.shields.io/badge/docs-dev-blue.svg)](https://JBlaschke.github.io/QNexus.jl/dev/)

A **pure-Julia, HPC-ready client for the Quantinuum Nexus REST API** (`nexus.quantinuum.com` / `nexus.quantinuum.sg`) with **zero Python runtime dependencies**.

Pairs natively with [`Guppy.jl`](https://github.com/JBlaschke/Guppy.jl) via the `QNexusGuppyExt` package extension so you can compile `@guppy` programs and submit them straight to Quantinuum Helios QPUs and emulators from Julia.

---

## Features

- **Python-Free Nexus Client**: Talks directly to Quantinuum Nexus REST endpoints (`/auth/*`, `/api/projects/v1beta2`, `/api/hugr/v1beta2`, `/api/hugr/v1beta`, `/api/jobs/v1beta3`, `/api/qsys_results/v1beta2/partial/{id}`, `/api/v5/available_devices`, `/api/machines/v1beta/{device}/status`).
- **HPC-Friendly Authentication**:
  - `login_with_token(refresh_token)` — in-memory cookie refresh, never touches `~/.qnx/auth/`.
  - `login()` — OAuth device-authorization flow (compatible with `~/.qnx/auth/{id.json,token.json}` from Python `qnx login`).
  - `login_with_credentials(email, password; mfa_code)` — direct login with MFA challenge support.
  - Thread-safe automatic `401` token refresh and single retry.
- **Task-Local Scoping**: `with_client`, `with_project`, and `with_properties` isolate concurrent Julia tasks in hybrid quantum–HPC loops.
- **Typed Backend Configs**: `HeliosConfig`, `HeliosEmulatorConfig`, `QuantinuumConfig`, `SeleneConfig`, `SelenePlusConfig`, `StatevectorSimulator`, `StabilizerSimulator`, `MatrixProductStateSimulator`, `QSystemErrorModel`, `DepolarizingErrorModel`, `NoErrorModel`, and `CustomBackendConfig`.
- **Chunked `QsysResult` Retrieval & Analysis**: Automatic multi-chunk fetching plus `counts`, `bitstring_counts`, `z_expectation`, `mean_result`, `to_register_bits`, and `register_counts`.
- **First-Class `Guppy.jl` Extension**: When both `Guppy` and `QNexus` are loaded, `upload_hugr` and `execute` accept `Guppy.HUGRPackage` and `@guppy` functions directly.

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
