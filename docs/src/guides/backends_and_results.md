# Backends & Results

## Backend Configurations

All backend configurations serialize to JSON dictionaries matching
`quantinuum_schemas` via [`to_dict`](@ref) (omitting `nothing` fields):

```@example br_cfg
using QNexus

cfg = HeliosConfig(;
    system_name     = "Helios-1E",
    max_cost        = 25.0,
    emulator_config = HeliosEmulatorConfig(;
        simulator   = MatrixProductStateSimulator(; chi = 64, seed = 7),
        error_model = DepolarizingErrorModel(; p_1q = 1e-3, p_2q = 1e-2),
        runtime     = HeliosRuntime(; seed = 9),
        n_qubits    = 12
    )
)

to_dict(cfg)
```

Also provided:

- [`QuantinuumConfig`](@ref) for H-Series systems and emulators (`H2-1`,
  `H2-1E`, etc.).
- [`SeleneConfig`](@ref) and [`SelenePlusConfig`](@ref) for Nexus-hosted
  emulators.
- [`StatevectorSimulator`](@ref), [`StabilizerSimulator`](@ref),
  [`CoinflipSimulator`](@ref), [`NoErrorModel`](@ref),
  [`QSystemErrorModel`](@ref), and [`SimpleRuntime`](@ref).
- [`CustomBackendConfig`](@ref) as an escape hatch for arbitrary backend JSON.

For TKET compilation workflows, use [`upload_circuit`](@ref),
[`start_compile_job`](@ref), and [`compile_circuit`](@ref).

## Analyzing `QsysResult` Streams

[`fetch_qsys_result`](@ref) and [`download_result`](@ref) automatically iterate
over all chunks returned by `/api/qsys_results/v1beta2/partial/{id}` until
HTTP `404`. Both `Bool` and `0`/`1` integer encodings are supported by the
analysis helpers:

- [`filter_shots`](@ref) supports post-selection and syndrome filtering.
- [`bitstring_counts`](@ref) skips shots missing requested tags by default
  (`skip_missing = true`).
- [`counts`](@ref), [`z_expectation`](@ref), [`z_expectation_stderr`](@ref),
  [`mean_result`](@ref), and [`mean_result_stderr`](@ref) accept
  `last_only = true` for repeat-until-success programs emitting multiple values
  per tag.
- [`pauli_expectation`](@ref) combines weighted Pauli terms with quadrature
  error propagation.
- Loading `Tables.jl` activates `QNexusTablesExt`, exposing both
  [`NexusTable`](@ref) and [`QsysResult`](@ref) as Tables.jl sources.

```@example br_res
using QNexus

bit_res = QsysResult([
    QsysShot(["reg[0]" => 0, "reg[1]" => 1, "bits" => [0, 1]]),
    QsysShot(["reg[0]" => 1, "reg[1]" => 0, "bits" => [1, 0]]),
    QsysShot(["reg[0]" => 0, "reg[1]" => 1, "bits" => [0, 1]])
])

val_res = QsysResult([
    QsysShot(["val" => 1.0]),
    QsysShot(["val" => 3.0]),
    QsysShot(["val" => 2.0])
])

(
    reg_counts = register_counts(bit_res),
    bs_counts  = bitstring_counts(bit_res, "bits"),
    zz_exp     = z_expectation(bit_res, "bits"),
    mean_val   = mean_result(val_res, "val")
)
```
