"""
    QNexus

A pure-Julia, HPC-ready client for the **Quantinuum Nexus** REST API
(`nexus.quantinuum.com` / `nexus.quantinuum.sg`) with zero Python dependencies.
Provides authentication (OAuth device flow, credentials + MFA, and in-memory
refresh-token auth for HPC), project management, HUGR upload/download, job
submission/polling, chunked `QsysResult` retrieval, device discovery, and
seamless integration with `Guppy.jl` via the `QNexusGuppyExt` package
extension.
"""
module QNexus

using Base64: base64decode, base64encode
using Dates: DateTime, Hour, Minute, UTC, now, @dateformat_str
using HTTP: HTTP
using JSON: JSON
using URIs: URIs
using UUIDs: UUID, uuid4

include("exceptions.jl")
include("config.jl")
include("models.jl")
include("client.jl")
include("auth.jl")
include("projects.jl")
include("hugr.jl")
include("circuits.jl")
include("wasm.jl")
include("gpu_decoders.jl")
include("results.jl")
include("jobs.jl")
include("checkpoint.jl")
include("devices.jl")
include("tables.jl")
include("submodules.jl")

# Exceptions
export QNexusError, AuthenticationError
export ResourceFetchFailed, ResourceCreateFailed
export ResourceUpdateFailed, ResourceDeleteFailed
export ZeroMatches, MultipleMatches, DataGone
export JobError, JobTimeoutError

# Configuration & Context
export PROD_US_DOMAIN, PROD_SG_DOMAIN, region_hostname
export NexusConfig, base_url, ws_url
export set_active_project!, get_active_project
export set_active_scope!, get_active_scope
export set_target_region!, get_target_region
export get_active_batch_id, get_active_max_batch_cost
export with_project, with_properties, with_scope, with_target_region
export with_context, with_batch

# Client & Transport
export RawResponse, default_http_transport, default_ws_transport
export NexusClient, default_client, with_client, request_json, open_ws

# Authentication
export login, login_with_credentials, login_with_token, logout
export get_token_expiry, is_logged_in

# Models & Backend Configurations
export RESULT_DEFAULT, RESULT_RAW
export Annotations, ProjectRef, HUGRRef, SystemRef
export CircuitRef, WasmModuleRef, GPUDecoderConfigRef
export JobStatusEnum, WAITING_STATUS, JobStatus
export COMPLETED, QUEUED, SUBMITTED, RUNNING, CANCELLED
export ERROR, CANCELLING, RETRYING, TERMINATED, DEPLETED
export ExecuteJobRef, CompileJobRef
export ExecutionResultRef, CompilationResultRef, IncompleteJobItemRef
export AbstractBackendConfig, AbstractSimulatorConfig
export AbstractErrorModel, AbstractRuntimeConfig
export StatevectorSimulator, StabilizerSimulator
export MatrixProductStateSimulator, CoinflipSimulator
export NoErrorModel, DepolarizingErrorModel, QSystemErrorModel
export SimpleRuntime, HeliosRuntime
export HeliosEmulatorConfig, HeliosConfig, QuantinuumConfig
export SeleneConfig, SelenePlusConfig, CustomBackendConfig
export to_dict, Device

# Projects
export list_projects, get_project, create_project, get_or_create_project
export update_project, delete_project, add_property

# HUGR
export HUGR_MAGIC, to_hugr_bytes
export upload_hugr, list_hugrs, get_hugr, download_hugr_bytes
export update_hugr, estimate_cost

# Circuits, WASM & GPU Decoders
export upload_circuit, list_circuits, get_circuit
export download_circuit, update_circuit
export WASM_MAGIC, to_wasm_bytes
export upload_wasm, list_wasm_modules, get_wasm_module
export download_wasm_bytes, update_wasm_module
export upload_gpu_decoder_config, list_gpu_decoder_configs
export get_gpu_decoder_config, download_gpu_decoder_config
export update_gpu_decoder_config

# Jobs, Compilation, Streaming & Checkpointing
export start_execute_job, start_compile_job, compile_circuit
export AbstractWaitStrategy, PollingStrategy, WebsocketStrategy
export HybridStrategy
export list_jobs, get_job, job_status, wait_for, watch_job
export cancel_job, retry_job, delete_job, job_results
export get_compilation_output
export job_cost, job_cost_confidence
export execute, execute_async, stream_results
export save_job_ref, load_job_ref, save_job_manifest, load_job_manifest
export resume_job

# Results & Analysis
export QsysShot, QsysResult, fetch_qsys_result, download_result
export filter_shots, as_dict, collate_tags, to_register_bits
export register_bitstrings, register_counts
export counts, bitstring_counts
export z_expectation, z_expectation_stderr
export mean_result, mean_result_stderr
export pauli_expectation

# Devices
export list_devices, device_status

# Tables & Display
export NexusTable, to_row, to_table, df

function __init__()
    _register_error_hints()
    return nothing
end

end # module QNexus
