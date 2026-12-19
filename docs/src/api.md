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
set_active_project!
get_active_project
with_project
with_properties
```

## Client & Transport

```@docs
RawResponse
default_http_transport
NexusClient
default_client
with_client
request_json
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
SystemRef
JobStatusEnum
WAITING_STATUS
JobStatus
ExecuteJobRef
CompileJobRef
ExecutionResultRef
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

## Jobs & High-Level Execution

```@docs
start_execute_job
list_jobs
get_job
job_status
wait_for
cancel_job
retry_job
delete_job
job_results
job_cost
job_cost_confidence
execute
```

## Results & Analysis

```@docs
QsysShot
QsysResult
fetch_qsys_result
download_result
as_dict
collate_tags
to_register_bits
register_bitstrings
register_counts
counts
bitstring_counts
z_expectation
mean_result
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
QNexus.jobs
QNexus.results
QNexus.context
```

## Index

```@index
```
