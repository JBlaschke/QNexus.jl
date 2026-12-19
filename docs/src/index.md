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
- **HPC-Friendly Auth**: In-memory refresh-token auth ([`login_with_token`](@ref)),
  OAuth device flow ([`login`](@ref), compatible with `~/.qnx/auth/`), direct
  credentials with MFA ([`login_with_credentials`](@ref)), and thread-safe
  automatic `401` token refresh.
- **Task-Local Context**: [`with_client`](@ref), [`with_project`](@ref), and
  [`with_properties`](@ref) isolate concurrent Julia tasks.
- **Typed Backend Configs**: [`HeliosConfig`](@ref), [`HeliosEmulatorConfig`](@ref),
  [`QuantinuumConfig`](@ref), [`SeleneConfig`](@ref),
  [`SelenePlusConfig`](@ref), simulators, error models, and
  [`CustomBackendConfig`](@ref).
- **Result Analysis**: Multi-chunk [`fetch_qsys_result`](@ref) plus
  [`counts`](@ref), [`bitstring_counts`](@ref), [`z_expectation`](@ref),
  [`mean_result`](@ref), [`to_register_bits`](@ref), and
  [`register_counts`](@ref).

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
