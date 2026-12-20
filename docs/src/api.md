```@meta
CurrentModule = QNexus
```

# API Reference

```@contents
Pages = ["api.md"]
Depth = 2
```

## Module

```@docs
QNexus
```

## Exceptions

```@docs
QNexusError
AuthenticationError
ResourceFetchFailed
ResourceCreateFailed
ResourceUpdateFailed
ResourceDeleteFailed
ZeroMatches
MultipleMatches
DataGone
JobError
JobTimeoutError
```

## Configuration & Context

```@docs
PROD_US_DOMAIN
PROD_SG_DOMAIN
region_hostname
NexusConfig
base_url
ws_url
set_active_project!
get_active_project
set_active_scope!
get_active_scope
set_target_region!
get_target_region
get_active_batch_id
get_active_max_batch_cost
with_project
with_properties
with_scope
with_target_region
with_context
with_batch
```

## Client & Transport

```@docs
RawResponse
default_http_transport
default_ws_transport
NexusClient
default_client
with_client
request_json
open_ws
```

## Authentication

```@docs
login
login_with_credentials
login_with_token
logout
get_token_expiry
is_logged_in
```

## Models & Backend Configurations

```@docs
RESULT_DEFAULT
RESULT_RAW
Annotations
ProjectRef
HUGRRef
CircuitRef
WasmModuleRef
GPUDecoderConfigRef
SystemRef
JobStatusEnum
WAITING_STATUS
JobStatus
ExecuteJobRef
CompileJobRef
ExecutionResultRef
CompilationResultRef
IncompleteJobItemRef
AbstractBackendConfig
AbstractSimulatorConfig
AbstractErrorModel
AbstractRuntimeConfig
StatevectorSimulator
StabilizerSimulator
MatrixProductStateSimulator
CoinflipSimulator
NoErrorModel
DepolarizingErrorModel
QSystemErrorModel
SimpleRuntime
HeliosRuntime
HeliosEmulatorConfig
HeliosConfig
QuantinuumConfig
SeleneConfig
SelenePlusConfig
CustomBackendConfig
to_dict
Device
```

## Projects

```@docs
list_projects
get_project
create_project
get_or_create_project
update_project
delete_project
add_property
```

## HUGR Programs

```@docs
HUGR_MAGIC
to_hugr_bytes
upload_hugr
list_hugrs
get_hugr
download_hugr_bytes
update_hugr
estimate_cost
```

## Circuits, WASM & GPU Decoders

```@docs
upload_circuit
list_circuits
get_circuit
download_circuit
update_circuit
WASM_MAGIC
to_wasm_bytes
upload_wasm
list_wasm_modules
get_wasm_module
download_wasm_bytes
update_wasm_module
upload_gpu_decoder_config
list_gpu_decoder_configs
get_gpu_decoder_config
download_gpu_decoder_config
update_gpu_decoder_config
```

## Jobs, Compilation, Streaming & Checkpointing

```@docs
start_execute_job
start_compile_job
compile_circuit
AbstractWaitStrategy
PollingStrategy
WebsocketStrategy
HybridStrategy
list_jobs
get_job
job_status
wait_for
watch_job
cancel_job
retry_job
delete_job
job_results
get_compilation_output
job_cost
job_cost_confidence
execute
execute_async
stream_results
save_job_ref
load_job_ref
save_job_manifest
load_job_manifest
resume_job
```

## Results & Analysis

```@docs
QsysShot
QsysResult
fetch_qsys_result
download_result
filter_shots
as_dict
collate_tags
to_register_bits
register_bitstrings
register_counts
counts
bitstring_counts
z_expectation
z_expectation_stderr
mean_result
mean_result_stderr
pauli_expectation
```

## Devices

```@docs
list_devices
device_status
```

## Tables & Display

```@docs
NexusTable
to_row
to_table
df
```

## Submodule Namespaces

```@docs
QNexus.auth
QNexus.devices
QNexus.projects
QNexus.hugr
QNexus.circuits
QNexus.wasm_modules
QNexus.gpu_decoder_configs
QNexus.jobs
QNexus.results
QNexus.context
```

## Index

```@index
```
