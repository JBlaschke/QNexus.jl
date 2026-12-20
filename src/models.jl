# Resource references, job statuses, backend configs, and devices

"""Default `QsysResult` format version (`3`)."""
const RESULT_DEFAULT = 3

"""Raw `QsysResult` format version (`4`)."""
const RESULT_RAW = 4

function _parse_datetime(raw)
    raw === nothing && return nothing
    raw isa DateTime && return raw
    s = strip(String(raw))
    isempty(s) && return nothing
    offset_min = 0
    if endswith(s, 'Z') || endswith(s, 'z')
        s = rstrip(s[1:(end - 1)])
    else
        om = match(r"([+-])(\d{2})(?::?(\d{2}))?$", s)
        if om !== nothing
            sign = om.captures[1] == "+" ? 1 : -1
            hh = parse(Int, om.captures[2])
            mm = om.captures[3] === nothing ? 0 : parse(Int, om.captures[3])
            offset_min = sign * (hh * 60 + mm)
            s = rstrip(s[1:(om.offset - 1)])
        end
    end
    s = replace(s, ' ' => 'T')
    # Julia Dates.DateTime supports up to millisecond precision (3 digits)
    m = match(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d+))?$", s)
    if m !== nothing
        base = m.captures[1]
        frac = m.captures[2]
        dt = if frac === nothing
            DateTime(base, dateformat"yyyy-mm-ddTHH:MM:SS")
        else
            ms = rpad(first(frac, min(length(frac), 3)), 3, '0')
            DateTime("$base.$ms", dateformat"yyyy-mm-ddTHH:MM:SS.sss")
        end
        return offset_min == 0 ? dt : dt - Minute(offset_min)
    end
    dt = tryparse(DateTime, s)
    return dt === nothing ? nothing :
        (offset_min == 0 ? dt : dt - Minute(offset_min))
end

function _to_string_dict(d::AbstractDict)
    out = Dict{String,Any}()
    for (k, v) in d
        out[String(k)] = v
    end
    return out
end

function _find_included(
            included, resource_type::AbstractString, id::AbstractString
        )
    included === nothing && return nothing
    for item in included
        if get(item, "type", nothing) == resource_type &&
           string(get(item, "id", "")) == id
            return item
        end
    end
    return nothing
end

# ---------------------------------------------------------------------------
# Annotations & Reference Types
# ---------------------------------------------------------------------------

"""
    Annotations

Metadata attached to Nexus resources (`name`, `description`, `properties`,
`created`, `modified`).
"""
struct Annotations
    name::Union{String,Nothing}
    description::Union{String,Nothing}
    properties::Dict{String,Any}
    created::Union{DateTime,Nothing}
    modified::Union{DateTime,Nothing}
end

function Annotations(;
            name::Union{AbstractString,Nothing}        = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::AbstractDict                   = Dict{String,Any}(),
            created::Union{DateTime,Nothing}           = nothing,
            modified::Union{DateTime,Nothing}          = nothing
        )
    return Annotations(
        name === nothing ? nothing : String(name),
        description === nothing ? nothing : String(description),
        _to_string_dict(properties),
        created, modified
    )
end

function _parse_annotations(attrs::AbstractDict)
    ts = get(attrs, "timestamps", nothing)
    created  = ts isa AbstractDict ? _parse_datetime(get(ts, "created", nothing)) : nothing
    modified = ts isa AbstractDict ? _parse_datetime(get(ts, "modified", nothing)) : nothing
    props = get(attrs, "properties", nothing)
    return Annotations(;
        name        = get(attrs, "name", nothing),
        description = get(attrs, "description", nothing),
        properties  = props isa AbstractDict ? props : Dict{String,Any}(),
        created     = created,
        modified    = modified
    )
end

"""
    ProjectRef

Reference to a Quantinuum Nexus project returned by project API calls.
"""
struct ProjectRef
    id::UUID
    annotations::Annotations
    contents_modified::Union{DateTime,Nothing}
    archived::Bool
end

function Base.show(io::IO, p::ProjectRef)
    nm = something(p.annotations.name, "")
    print(io, "ProjectRef(name=$(repr(nm)), id=$(p.id))")
end

function _parse_project_ref(data::AbstractDict)
    attrs = get(data, "attributes", Dict{String,Any}())
    cm = _parse_datetime(get(attrs, "contents_modified", nothing))
    return ProjectRef(
        UUID(String(data["id"])),
        _parse_annotations(attrs),
        cm,
        Bool(get(attrs, "archived", false))
    )
end

function _resolve_included_project(
            data::AbstractDict, included, fallback::Union{ProjectRef,Nothing}
        )
    rels = get(data, "relationships", nothing)
    if rels isa AbstractDict && haskey(rels, "project")
        pdata = get(rels["project"], "data", nothing)
        if pdata isa AbstractDict && haskey(pdata, "id")
            pid = String(pdata["id"])
            inc = _find_included(included, "project", pid)
            inc !== nothing && return _parse_project_ref(inc)
            if fallback !== nothing && string(fallback.id) == pid
                return fallback
            end
            return ProjectRef(UUID(pid), Annotations(), nothing, false)
        end
    end
    fallback !== nothing && return fallback
    return ProjectRef(UUID(0), Annotations(), nothing, false)
end

"""
    HUGRRef

Reference to a HUGR program stored in a Quantinuum Nexus project.
"""
struct HUGRRef
    id::UUID
    annotations::Annotations
    project::ProjectRef
end

function Base.show(io::IO, h::HUGRRef)
    nm = something(h.annotations.name, "")
    print(io, "HUGRRef(name=$(repr(nm)), id=$(h.id))")
end

function _parse_hugr_ref(
            data::AbstractDict, included = nothing;
            fallback_project::Union{ProjectRef,Nothing} = nothing
        )
    attrs = get(data, "attributes", Dict{String,Any}())
    proj = _resolve_included_project(data, included, fallback_project)
    return HUGRRef(UUID(String(data["id"])), _parse_annotations(attrs), proj)
end

"""
    CircuitRef

Reference to a TKET quantum circuit stored in a Quantinuum Nexus project.
"""
struct CircuitRef
    id::UUID
    annotations::Annotations
    project::ProjectRef
end

function Base.show(io::IO, c::CircuitRef)
    nm = something(c.annotations.name, "")
    print(io, "CircuitRef(name=$(repr(nm)), id=$(c.id))")
end

function _parse_circuit_ref(
            data::AbstractDict, included = nothing;
            fallback_project::Union{ProjectRef,Nothing} = nothing
        )
    attrs = get(data, "attributes", Dict{String,Any}())
    proj = _resolve_included_project(data, included, fallback_project)
    return CircuitRef(UUID(String(data["id"])), _parse_annotations(attrs), proj)
end

"""
    WasmModuleRef

Reference to a WebAssembly (`.wasm`) module stored in a Quantinuum Nexus
project for real-time classical callouts during circuit execution.
"""
struct WasmModuleRef
    id::UUID
    annotations::Annotations
    project::ProjectRef
end

function Base.show(io::IO, w::WasmModuleRef)
    nm = something(w.annotations.name, "")
    print(io, "WasmModuleRef(name=$(repr(nm)), id=$(w.id))")
end

function _parse_wasm_module_ref(
            data::AbstractDict, included = nothing;
            fallback_project::Union{ProjectRef,Nothing} = nothing
        )
    attrs = get(data, "attributes", Dict{String,Any}())
    proj = _resolve_included_project(data, included, fallback_project)
    return WasmModuleRef(
        UUID(String(data["id"])), _parse_annotations(attrs), proj
    )
end

"""
    GPUDecoderConfigRef

Reference to a GPU decoder configuration stored in a Quantinuum Nexus project
for real-time quantum error correction decoding.
"""
struct GPUDecoderConfigRef
    id::UUID
    annotations::Annotations
    project::ProjectRef
end

function Base.show(io::IO, g::GPUDecoderConfigRef)
    nm = something(g.annotations.name, "")
    print(io, "GPUDecoderConfigRef(name=$(repr(nm)), id=$(g.id))")
end

function _parse_gpu_decoder_config_ref(
            data::AbstractDict, included = nothing;
            fallback_project::Union{ProjectRef,Nothing} = nothing
        )
    attrs = get(data, "attributes", Dict{String,Any}())
    proj = _resolve_included_project(data, included, fallback_project)
    return GPUDecoderConfigRef(
        UUID(String(data["id"])), _parse_annotations(attrs), proj
    )
end

"""
    SystemRef

Reference to a target system/backend associated with a Nexus job.
"""
struct SystemRef
    id::UUID
    name::String
    provider_name::String
end

function Base.show(io::IO, s::SystemRef)
    print(io, "SystemRef(name=$(repr(s.name)), provider=$(repr(s.provider_name)))")
end

# ---------------------------------------------------------------------------
# Job Statuses & Job/Result Refs
# ---------------------------------------------------------------------------

"""
    JobStatusEnum

Enumeration of Quantinuum Nexus job lifecycle states.
"""
@enum JobStatusEnum begin
    COMPLETED
    QUEUED
    SUBMITTED
    RUNNING
    CANCELLED
    ERROR
    CANCELLING
    RETRYING
    TERMINATED
    DEPLETED
end

"""Set of non-terminal [`JobStatusEnum`](@ref) values indicating a job is still active."""
const WAITING_STATUS = Set{JobStatusEnum}([
    QUEUED, SUBMITTED, RUNNING, RETRYING, CANCELLING
])

const _STATUS_MAP = Dict{String,JobStatusEnum}(
    "COMPLETED"  => COMPLETED,
    "QUEUED"     => QUEUED,
    "SUBMITTED"  => SUBMITTED,
    "RUNNING"    => RUNNING,
    "CANCELLED"  => CANCELLED,
    "ERROR"      => ERROR,
    "CANCELLING" => CANCELLING,
    "RETRYING"   => RETRYING,
    "TERMINATED" => TERMINATED,
    "DEPLETED"   => DEPLETED
)

function _parse_status_enum(raw::AbstractString)
    key = uppercase(strip(String(raw)))
    haskey(_STATUS_MAP, key) || throw(ArgumentError(
        "Unknown JobStatusEnum value: $(repr(raw))"
    ))
    return _STATUS_MAP[key]
end

"""
    JobStatus

Detailed status record for a Nexus job or job item.
"""
struct JobStatus
    status::JobStatusEnum
    message::String
    error_detail::Union{String,Nothing}
    completed_time::Union{DateTime,Nothing}
    queued_time::Union{DateTime,Nothing}
    submitted_time::Union{DateTime,Nothing}
    running_time::Union{DateTime,Nothing}
    cancelled_time::Union{DateTime,Nothing}
    error_time::Union{DateTime,Nothing}
    queue_position::Union{Int,Nothing}
    cost::Union{Float64,Nothing}
end

function _round2_opt(x)
    x === nothing && return nothing
    return round(Float64(x); digits = 2)
end

function _parse_job_status(d::AbstractDict)
    raw_status = get(d, "status", nothing)
    raw_status === nothing && throw(ArgumentError(
        "Invalid JobStatus payload (missing \"status\"): $d"
    ))
    qp = get(d, "queue_position", nothing)
    ed = get(d, "error_detail", nothing)
    return JobStatus(
        _parse_status_enum(String(raw_status)),
        String(get(d, "message", "")),
        ed === nothing ? nothing : String(ed),
        _parse_datetime(get(d, "completed_time", nothing)),
        _parse_datetime(get(d, "queued_time", nothing)),
        _parse_datetime(get(d, "submitted_time", nothing)),
        _parse_datetime(get(d, "running_time", nothing)),
        _parse_datetime(get(d, "cancelled_time", nothing)),
        _parse_datetime(get(d, "error_time", nothing)),
        qp === nothing ? nothing : Int(qp),
        _round2_opt(get(d, "cost", nothing))
    )
end

function Base.show(io::IO, st::JobStatus)
    print(io, "JobStatus($(st.status)")
    if !isempty(st.message)
        print(io, ", message=$(repr(st.message))")
    end
    if st.cost !== nothing
        print(io, ", cost=$(st.cost)")
    end
    print(io, ")")
end

"""
    ExecuteJobRef

Reference to a Quantinuum Nexus execution job.
"""
struct ExecuteJobRef
    id::UUID
    annotations::Annotations
    last_status::JobStatusEnum
    last_message::String
    last_status_detail::JobStatus
    project::ProjectRef
    system::Union{SystemRef,Nothing}
end

function Base.show(io::IO, j::ExecuteJobRef)
    nm = something(j.annotations.name, "")
    print(
        io,
        "ExecuteJobRef(name=$(repr(nm)), status=$(j.last_status), id=$(j.id))"
    )
end

"""
    CompileJobRef

Reference to a Quantinuum Nexus compilation job.
"""
struct CompileJobRef
    id::UUID
    annotations::Annotations
    last_status::JobStatusEnum
    last_message::String
    last_status_detail::JobStatus
    project::ProjectRef
    system::Union{SystemRef,Nothing}
end

function Base.show(io::IO, j::CompileJobRef)
    nm = something(j.annotations.name, "")
    print(
        io,
        "CompileJobRef(name=$(repr(nm)), status=$(j.last_status), id=$(j.id))"
    )
end

function _parse_system_ref(data::AbstractDict, included)
    rels = get(data, "relationships", nothing)
    if rels isa AbstractDict && haskey(rels, "system")
        sdata = get(rels["system"], "data", nothing)
        if sdata isa AbstractDict && haskey(sdata, "id")
            sid = String(sdata["id"])
            inc = _find_included(included, "system", sid)
            if inc !== nothing
                sattrs = get(inc, "attributes", Dict{String,Any}())
                return SystemRef(
                    UUID(sid),
                    String(get(sattrs, "name", "")),
                    String(get(sattrs, "provider_name", ""))
                )
            end
        end
    end
    return nothing
end

function _parse_job_ref(
            data::AbstractDict, included = nothing;
            fallback_project::Union{ProjectRef,Nothing} = nothing
        )
    attrs  = get(data, "attributes", Dict{String,Any}())
    st     = _parse_job_status(attrs["status"])
    proj   = _resolve_included_project(data, included, fallback_project)
    sys    = _parse_system_ref(data, included)
    ann    = _parse_annotations(attrs)
    jid    = UUID(String(data["id"]))
    jtype  = String(get(attrs, "job_type", "execute"))
    if jtype == "compile"
        return CompileJobRef(jid, ann, st.status, st.message, st, proj, sys)
    end
    return ExecuteJobRef(jid, ann, st.status, st.message, st, proj, sys)
end

"""
    ExecutionResultRef

Reference to a completed (or partially completed) execution job item result.
"""
struct ExecutionResultRef
    id::UUID
    job_item_id::Union{String,Nothing}
    job_item_integer_id::Union{Int,Nothing}
    annotations::Annotations
    project::ProjectRef
    result_type::Union{String,Nothing}
    cost::Union{Float64,Nothing}
    last_status_detail::JobStatus
end

function Base.show(io::IO, r::ExecutionResultRef)
    print(
        io,
        "ExecutionResultRef(id=$(r.id), type=$(repr(r.result_type)), " *
        "status=$(r.last_status_detail.status))"
    )
end

"""
    CompilationResultRef

Reference to a completed compilation job item result returned by
[`job_results`](@ref) for a [`CompileJobRef`](@ref).
"""
struct CompilationResultRef
    id::UUID
    program_id::Union{UUID,Nothing}
    compiled_circuit_id::Union{UUID,Nothing}
    annotations::Annotations
    project::ProjectRef
    last_status_detail::JobStatus
end

function Base.show(io::IO, r::CompilationResultRef)
    print(
        io,
        "CompilationResultRef(id=$(r.id), " *
        "compiled_circuit_id=$(repr(r.compiled_circuit_id)), " *
        "status=$(r.last_status_detail.status))"
    )
end

"""
    IncompleteJobItemRef

Placeholder returned by [`job_results`](@ref) when `allow_incomplete = true`
and a job item does not yet have a result ID.
"""
struct IncompleteJobItemRef
    job_item_id::Union{String,Nothing}
    job_item_integer_id::Union{Int,Nothing}
    annotations::Annotations
    project::ProjectRef
    program_type::Union{String,Nothing}
    program_id::Union{String,Nothing}
    last_status::JobStatusEnum
    last_message::String
    last_status_detail::JobStatus
end

# ---------------------------------------------------------------------------
# Backend Configurations (matching `quantinuum_schemas` JSON discriminators)
# ---------------------------------------------------------------------------

"""Abstract supertype for all Nexus backend configurations."""
abstract type AbstractBackendConfig end

"""Abstract supertype for Selene/Helios emulator simulator specifications."""
abstract type AbstractSimulatorConfig end

"""Abstract supertype for Selene/Helios emulator error models."""
abstract type AbstractErrorModel end

"""Abstract supertype for Selene/Helios emulator runtimes."""
abstract type AbstractRuntimeConfig end

function _put_if_some!(d::Dict{String,Any}, key::String, val)
    val === nothing && return d
    if val isa AbstractBackendConfig || val isa AbstractSimulatorConfig ||
       val isa AbstractErrorModel || val isa AbstractRuntimeConfig
        d[key] = to_dict(val)
    else
        d[key] = val
    end
    return d
end

"""
    StatevectorSimulator(; seed = nothing)

Statevector simulator configuration for Helios/Selene emulators.
"""
struct StatevectorSimulator <: AbstractSimulatorConfig
    seed::Union{Int,Nothing}
end
StatevectorSimulator(; seed::Union{Int,Nothing} = nothing) =
    StatevectorSimulator(seed)

"""
    StabilizerSimulator(; seed = nothing)

Clifford stabilizer simulator configuration for Helios/Selene emulators.
"""
struct StabilizerSimulator <: AbstractSimulatorConfig
    seed::Union{Int,Nothing}
end
StabilizerSimulator(; seed::Union{Int,Nothing} = nothing) =
    StabilizerSimulator(seed)

"""
    MatrixProductStateSimulator(; backend = "cpu", precision = 32, chi = nothing, trunc_fidelity = nothing, seed = nothing)

Matrix Product State (MPS) simulator configuration for Helios/Selene emulators.
"""
struct MatrixProductStateSimulator <: AbstractSimulatorConfig
    backend::String
    precision::Int
    chi::Union{Int,Nothing}
    trunc_fidelity::Union{Float64,Nothing}
    seed::Union{Int,Nothing}
end

function MatrixProductStateSimulator(;
            backend::AbstractString = "cpu",
            precision::Int          = 32,
            chi::Union{Int,Nothing} = nothing,
            trunc_fidelity::Union{Real,Nothing} = nothing,
            seed::Union{Int,Nothing}            = nothing
        )
    tf = trunc_fidelity === nothing ? nothing : Float64(trunc_fidelity)
    return MatrixProductStateSimulator(String(backend), precision, chi, tf, seed)
end

"""
    CoinflipSimulator(; bias = 0.5, seed = nothing)

Random coin-flip simulator configuration for fast syntax/workflow checks.
"""
struct CoinflipSimulator <: AbstractSimulatorConfig
    bias::Float64
    seed::Union{Int,Nothing}
end
CoinflipSimulator(; bias::Real = 0.5, seed::Union{Int,Nothing} = nothing) =
    CoinflipSimulator(Float64(bias), seed)

"""
    NoErrorModel()

Noiseless emulator error model.
"""
struct NoErrorModel <: AbstractErrorModel end

"""
    DepolarizingErrorModel(; p_1q = 0.0, p_2q = 0.0, p_meas = 0.0, p_init = 0.0, seed = nothing)

Depolarizing noise model configuration for Helios/Selene emulators.
"""
struct DepolarizingErrorModel <: AbstractErrorModel
    p_1q::Float64
    p_2q::Float64
    p_meas::Float64
    p_init::Float64
    seed::Union{Int,Nothing}
end

function DepolarizingErrorModel(;
            p_1q::Real   = 0.0,
            p_2q::Real   = 0.0,
            p_meas::Real = 0.0,
            p_init::Real = 0.0,
            seed::Union{Int,Nothing} = nothing
        )
    return DepolarizingErrorModel(
        Float64(p_1q), Float64(p_2q), Float64(p_meas), Float64(p_init), seed
    )
end

"""
    QSystemErrorModel(; seed = nothing)

Quantinuum QSystem hardware-calibrated error model for emulators.
"""
struct QSystemErrorModel <: AbstractErrorModel
    seed::Union{Int,Nothing}
end
QSystemErrorModel(; seed::Union{Int,Nothing} = nothing) =
    QSystemErrorModel(seed)

"""
    SimpleRuntime()

Simple Selene runtime configuration.
"""
struct SimpleRuntime <: AbstractRuntimeConfig end

"""
    HeliosRuntime(; seed = nothing)

Quantinuum Helios runtime configuration for emulators.
"""
struct HeliosRuntime <: AbstractRuntimeConfig
    seed::Union{Int,Nothing}
end
HeliosRuntime(; seed::Union{Int,Nothing} = nothing) = HeliosRuntime(seed)

"""
    HeliosEmulatorConfig(; simulator = StatevectorSimulator(), error_model = NoErrorModel(), runtime = HeliosRuntime(), n_qubits = nothing)

Emulator configuration nested inside [`HeliosConfig`](@ref).
"""
struct HeliosEmulatorConfig
    simulator::AbstractSimulatorConfig
    error_model::AbstractErrorModel
    runtime::AbstractRuntimeConfig
    n_qubits::Union{Int,Nothing}
end

function HeliosEmulatorConfig(;
            simulator::AbstractSimulatorConfig = StatevectorSimulator(),
            error_model::AbstractErrorModel    = NoErrorModel(),
            runtime::AbstractRuntimeConfig     = HeliosRuntime(),
            n_qubits::Union{Int,Nothing}       = nothing
        )
    return HeliosEmulatorConfig(simulator, error_model, runtime, n_qubits)
end

"""
    HeliosConfig(; system_name = "Helios-1", emulator_config = nothing, max_cost = nothing, attempt_batching = false, batch_id = nothing, max_batch_cost = nothing, options = nothing)

Backend configuration for Quantinuum Helios QPUs, emulators (`"Helios-1E"`),
and syntax checkers (`"Helios-1SC"`).
"""
struct HeliosConfig <: AbstractBackendConfig
    system_name::String
    emulator_config::Union{HeliosEmulatorConfig,Nothing}
    max_cost::Union{Float64,Nothing}
    attempt_batching::Bool
    batch_id::Union{UUID,Nothing}
    max_batch_cost::Union{Float64,Nothing}
    options::Union{Dict{String,Any},Nothing}
end

function HeliosConfig(;
            system_name::AbstractString = "Helios-1",
            emulator_config::Union{HeliosEmulatorConfig,Nothing} = nothing,
            max_cost::Union{Real,Nothing}       = nothing,
            attempt_batching::Bool              = false,
            batch_id::Union{UUID,String,Nothing} = nothing,
            max_batch_cost::Union{Real,Nothing}  = nothing,
            options::Union{AbstractDict,Nothing} = nothing
        )
    bid  = batch_id === nothing ? nothing :
        (batch_id isa UUID ? batch_id : UUID(batch_id))
    mc   = max_cost === nothing ? nothing : Float64(max_cost)
    mbc  = max_batch_cost === nothing ? nothing : Float64(max_batch_cost)
    opts = options === nothing ? nothing : _to_string_dict(options)
    return HeliosConfig(
        String(system_name), emulator_config, mc,
        attempt_batching, bid, mbc, opts
    )
end

"""
    QuantinuumConfig(; device_name, attempt_batching = false, batch_id = nothing, max_cost = nothing, max_batch_cost = nothing, noisy_simulation = true, compiler_options = nothing, user_group = nothing)

Backend configuration for Quantinuum H-Series systems and emulators.
"""
struct QuantinuumConfig <: AbstractBackendConfig
    device_name::String
    attempt_batching::Bool
    batch_id::Union{UUID,Nothing}
    max_cost::Union{Float64,Nothing}
    max_batch_cost::Union{Float64,Nothing}
    noisy_simulation::Bool
    compiler_options::Union{Dict{String,Any},Nothing}
    user_group::Union{String,Nothing}
end

function QuantinuumConfig(;
            device_name::AbstractString,
            attempt_batching::Bool               = false,
            batch_id::Union{UUID,String,Nothing} = nothing,
            max_cost::Union{Real,Nothing}        = nothing,
            max_batch_cost::Union{Real,Nothing}  = nothing,
            noisy_simulation::Bool               = true,
            compiler_options::Union{AbstractDict,Nothing} = nothing,
            user_group::Union{AbstractString,Nothing}     = nothing
        )
    bid   = batch_id === nothing ? nothing :
        (batch_id isa UUID ? batch_id : UUID(batch_id))
    mc    = max_cost === nothing ? nothing : Float64(max_cost)
    mbc   = max_batch_cost === nothing ? nothing : Float64(max_batch_cost)
    copts = compiler_options === nothing ? nothing :
        _to_string_dict(compiler_options)
    ug    = user_group === nothing ? nothing : String(user_group)
    return QuantinuumConfig(
        String(device_name), attempt_batching, bid,
        mc, mbc, noisy_simulation, copts, ug
    )
end

"""
    SeleneConfig(; n_qubits = 20, simulator = StatevectorSimulator(), error_model = NoErrorModel(), runtime = SimpleRuntime())

Backend configuration for the Nexus-hosted Selene emulator.
"""
struct SeleneConfig <: AbstractBackendConfig
    n_qubits::Int
    simulator::AbstractSimulatorConfig
    error_model::AbstractErrorModel
    runtime::AbstractRuntimeConfig
end

function SeleneConfig(;
            n_qubits::Int                      = 20,
            simulator::AbstractSimulatorConfig = StatevectorSimulator(),
            error_model::AbstractErrorModel    = NoErrorModel(),
            runtime::AbstractRuntimeConfig     = SimpleRuntime()
        )
    return SeleneConfig(n_qubits, simulator, error_model, runtime)
end

"""
    SelenePlusConfig(; n_qubits = 20, simulator = StatevectorSimulator(), error_model = NoErrorModel(), runtime = HeliosRuntime())

Backend configuration for the Nexus-hosted SelenePlus emulator.
"""
struct SelenePlusConfig <: AbstractBackendConfig
    n_qubits::Int
    simulator::AbstractSimulatorConfig
    error_model::AbstractErrorModel
    runtime::AbstractRuntimeConfig
end

function SelenePlusConfig(;
            n_qubits::Int                      = 20,
            simulator::AbstractSimulatorConfig = StatevectorSimulator(),
            error_model::AbstractErrorModel    = NoErrorModel(),
            runtime::AbstractRuntimeConfig     = HeliosRuntime()
        )
    return SelenePlusConfig(n_qubits, simulator, error_model, runtime)
end

"""
    CustomBackendConfig(dict::AbstractDict)

Escape-hatch backend configuration serializing an arbitrary JSON dictionary.
"""
struct CustomBackendConfig <: AbstractBackendConfig
    dict::Dict{String,Any}
end

CustomBackendConfig(d::AbstractDict) = CustomBackendConfig(_to_string_dict(d))

"""
    to_dict(cfg) -> Dict{String,Any}

Serialize a backend configuration, simulator, error model, or runtime into a
JSON-ready `Dict{String,Any}` matching `quantinuum_schemas`, omitting `nothing`
fields.
"""
function to_dict(s::StatevectorSimulator)
    d = Dict{String,Any}("type" => "StatevectorSimulator")
    return _put_if_some!(d, "seed", s.seed)
end

function to_dict(s::StabilizerSimulator)
    d = Dict{String,Any}("type" => "StabilizerSimulator")
    return _put_if_some!(d, "seed", s.seed)
end

function to_dict(s::MatrixProductStateSimulator)
    d = Dict{String,Any}(
        "type"      => "MatrixProductStateSimulator",
        "backend"   => s.backend,
        "precision" => s.precision
    )
    _put_if_some!(d, "chi", s.chi)
    _put_if_some!(d, "trunc_fidelity", s.trunc_fidelity)
    return _put_if_some!(d, "seed", s.seed)
end

function to_dict(s::CoinflipSimulator)
    d = Dict{String,Any}(
        "type" => "CoinflipSimulator",
        "bias" => s.bias
    )
    return _put_if_some!(d, "seed", s.seed)
end

to_dict(::NoErrorModel) = Dict{String,Any}("type" => "NoErrorModel")

function to_dict(m::DepolarizingErrorModel)
    d = Dict{String,Any}(
        "type"   => "DepolarizingErrorModel",
        "p_1q"   => m.p_1q,
        "p_2q"   => m.p_2q,
        "p_meas" => m.p_meas,
        "p_init" => m.p_init
    )
    return _put_if_some!(d, "seed", m.seed)
end

function to_dict(m::QSystemErrorModel)
    d = Dict{String,Any}("type" => "QSystemErrorModel")
    return _put_if_some!(d, "seed", m.seed)
end

to_dict(::SimpleRuntime) = Dict{String,Any}("type" => "SimpleRuntime")

function to_dict(r::HeliosRuntime)
    d = Dict{String,Any}("type" => "HeliosRuntime")
    return _put_if_some!(d, "seed", r.seed)
end

function to_dict(e::HeliosEmulatorConfig)
    d = Dict{String,Any}(
        "simulator"   => to_dict(e.simulator),
        "error_model" => to_dict(e.error_model),
        "runtime"     => to_dict(e.runtime)
    )
    return _put_if_some!(d, "n_qubits", e.n_qubits)
end

function to_dict(c::HeliosConfig)
    d = Dict{String,Any}(
        "type"             => "HeliosConfig",
        "system_name"      => c.system_name,
        "attempt_batching" => c.attempt_batching
    )
    if c.emulator_config !== nothing
        d["emulator_config"] = to_dict(c.emulator_config)
    end
    _put_if_some!(d, "max_cost", c.max_cost)
    _put_if_some!(d, "batch_id", c.batch_id === nothing ? nothing : string(c.batch_id))
    _put_if_some!(d, "max_batch_cost", c.max_batch_cost)
    return _put_if_some!(d, "options", c.options)
end

function to_dict(c::QuantinuumConfig)
    d = Dict{String,Any}(
        "type"             => "QuantinuumConfig",
        "device_name"      => c.device_name,
        "attempt_batching" => c.attempt_batching,
        "noisy_simulation" => c.noisy_simulation
    )
    _put_if_some!(d, "batch_id", c.batch_id === nothing ? nothing : string(c.batch_id))
    _put_if_some!(d, "max_cost", c.max_cost)
    _put_if_some!(d, "max_batch_cost", c.max_batch_cost)
    _put_if_some!(d, "compiler_options", c.compiler_options)
    return _put_if_some!(d, "user_group", c.user_group)
end

function to_dict(c::SeleneConfig)
    return Dict{String,Any}(
        "type"        => "SeleneConfig",
        "n_qubits"    => c.n_qubits,
        "simulator"   => to_dict(c.simulator),
        "error_model" => to_dict(c.error_model),
        "runtime"     => to_dict(c.runtime)
    )
end

function to_dict(c::SelenePlusConfig)
    return Dict{String,Any}(
        "type"        => "SelenePlusConfig",
        "n_qubits"    => c.n_qubits,
        "simulator"   => to_dict(c.simulator),
        "error_model" => to_dict(c.error_model),
        "runtime"     => to_dict(c.runtime)
    )
end

to_dict(c::CustomBackendConfig) = copy(c.dict)

# ---------------------------------------------------------------------------
# Device Descriptor
# ---------------------------------------------------------------------------

"""
    Device

Descriptor for a device returned by [`list_devices`](@ref).
"""
struct Device
    backend_name::String
    device_name::Union{String,Nothing}
    nexus_hosted::Bool
    info::Dict{String,Any}
end

function Base.show(io::IO, d::Device)
    nm = something(d.device_name, d.backend_name)
    print(
        io,
        "Device(name=$(repr(nm)), backend=$(repr(d.backend_name)), " *
        "nexus_hosted=$(d.nexus_hosted))"
    )
end

# ---------------------------------------------------------------------------
# Wait Strategies (used by `wait_for`, `watch_job`, and `stream_results`)
# ---------------------------------------------------------------------------

"""
    AbstractWaitStrategy

Abstract supertype for job-monitoring strategies passed to [`wait_for`](@ref),
[`watch_job`](@ref), and [`stream_results`](@ref).
"""
abstract type AbstractWaitStrategy end

"""
    PollingStrategy(;
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep
    )

Monitor job status using adaptive exponential-backoff HTTP polling.
"""
struct PollingStrategy <: AbstractWaitStrategy
    initial_interval::Float64
    backoff_factor::Float64
    max_interval_queued::Float64
    max_interval_running::Float64
    sleep_fn::Any
end

function PollingStrategy(;
            initial_interval::Real     = 1.0,
            backoff_factor::Real       = 1.5,
            max_interval_queued::Real  = 30.0,
            max_interval_running::Real = 10.0,
            sleep_fn                   = sleep
        )
    ii = Float64(initial_interval)
    bf = Float64(backoff_factor)
    mq = Float64(max_interval_queued)
    mr = Float64(max_interval_running)
    ii >= 0 || throw(ArgumentError(
        "initial_interval must be >= 0, got $ii"
    ))
    bf >= 1.0 || throw(ArgumentError(
        "backoff_factor must be >= 1.0, got $bf"
    ))
    mq >= 0 || throw(ArgumentError(
        "max_interval_queued must be >= 0, got $mq"
    ))
    mr >= 0 || throw(ArgumentError(
        "max_interval_running must be >= 0, got $mr"
    ))
    return PollingStrategy(ii, bf, mq, mr, sleep_fn)
end

"""
    WebsocketStrategy(; ping_interval = 30.0)

Monitor job status via instant push notifications over
`ws(s)://.../api/jobs/v1beta3/{id}/attributes/status/ws` with no polling
fallback. Sends periodic WebSocket pings every `ping_interval` seconds (set
`nothing` to disable).
"""
struct WebsocketStrategy <: AbstractWaitStrategy
    ping_interval::Union{Float64,Nothing}
end

function WebsocketStrategy(;
            ping_interval::Union{Real,Nothing} = 30.0
        )
    pi = if ping_interval === nothing
        nothing
    else
        val = Float64(ping_interval)
        val > 0 || throw(ArgumentError(
            "ping_interval must be > 0, got $val"
        ))
        val
    end
    return WebsocketStrategy(pi)
end

"""
    HybridStrategy(;
        websocket_timeout = 600.0, polling = nothing,
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep, ping_interval = 30.0
    )

Default monitoring strategy (matching Python `qnexus`): listens on the job's
WebSocket status stream for up to `websocket_timeout` seconds for instant push
notifications, then seamlessly falls back to [`PollingStrategy`](@ref) if the
socket times out, disconnects, fails upgrade, or no WebSocket transport is
configured (e.g., HTTP-only mock clients).
"""
struct HybridStrategy <: AbstractWaitStrategy
    websocket_timeout::Float64
    polling::PollingStrategy
    ping_interval::Union{Float64,Nothing}
end

function HybridStrategy(;
            websocket_timeout::Real                  = 600.0,
            polling::Union{PollingStrategy,Nothing}  = nothing,
            initial_interval::Real                   = 1.0,
            backoff_factor::Real                     = 1.5,
            max_interval_queued::Real                = 30.0,
            max_interval_running::Real               = 10.0,
            sleep_fn                                 = sleep,
            ping_interval::Union{Real,Nothing}       = 30.0
        )
    wt = Float64(websocket_timeout)
    wt > 0 || throw(ArgumentError(
        "websocket_timeout must be > 0, got $wt"
    ))
    pi = if ping_interval === nothing
        nothing
    else
        val = Float64(ping_interval)
        val > 0 || throw(ArgumentError(
            "ping_interval must be > 0, got $val"
        ))
        val
    end
    ps = polling === nothing ? PollingStrategy(;
        initial_interval     = initial_interval,
        backoff_factor       = backoff_factor,
        max_interval_queued  = max_interval_queued,
        max_interval_running = max_interval_running,
        sleep_fn             = sleep_fn
    ) : polling
    return HybridStrategy(wt, ps, pi)
end
