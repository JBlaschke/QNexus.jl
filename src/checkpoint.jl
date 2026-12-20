# HPC job checkpointing and Slurm resume helpers

const _CHECKPOINT_SCHEMA_VERSION = 1

function _atomic_write_json(path::AbstractString, obj)
    abs_path = abspath(expanduser(path))
    dir = dirname(abs_path)
    mkpath(dir)
    tmp_path, io = mktemp(dir)
    try
        write(io, JSON.json(obj, 2))
        close(io)
        mv(tmp_path, abs_path; force = true)
    catch
        isopen(io) && close(io)
        isfile(tmp_path) && rm(tmp_path; force = true)
        rethrow()
    end
    return abs_path
end

_format_datetime_opt(dt::Union{DateTime,Nothing}) =
    dt === nothing ? nothing : string(dt) * "Z"

function _serialize_job_ref(job::Union{ExecuteJobRef,CompileJobRef})
    jtype = job isa CompileJobRef ? "compile" : "execute"
    sys = job.system === nothing ? nothing : Dict{String,Any}(
        "id"            => string(job.system.id),
        "name"          => job.system.name,
        "provider_name" => job.system.provider_name
    )
    return Dict{String,Any}(
        "job_id"       => string(job.id),
        "job_type"     => jtype,
        "name"         => job.annotations.name,
        "description"  => job.annotations.description,
        "properties"   => job.annotations.properties,
        "created"      => _format_datetime_opt(job.annotations.created),
        "modified"     => _format_datetime_opt(job.annotations.modified),
        "status"       => string(job.last_status),
        "message"      => job.last_message,
        "error_detail" => job.last_status_detail.error_detail,
        "cost"         => job.last_status_detail.cost,
        "project_id"   => string(job.project.id),
        "project_name" => job.project.annotations.name,
        "system"       => sys
    )
end

function _deserialize_job_ref(
            d::AbstractDict
        )::Union{ExecuteJobRef,CompileJobRef}
    jid = UUID(String(d["job_id"]))
    pid = UUID(String(get(d, "project_id", string(UUID(0)))))
    pname = get(d, "project_name", nothing)
    proj = ProjectRef(
        pid,
        Annotations(; name = pname === nothing ? nothing : String(pname)),
        nothing, false
    )
    props = get(d, "properties", nothing)
    nm = get(d, "name", nothing)
    desc = get(d, "description", nothing)
    ann = Annotations(;
        name        = nm === nothing ? nothing : String(nm),
        description = desc === nothing ? nothing : String(desc),
        properties  = props isa AbstractDict ? props : Dict{String,Any}(),
        created     = _parse_datetime(get(d, "created", nothing)),
        modified    = _parse_datetime(get(d, "modified", nothing))
    )
    st_enum = _parse_status_enum(String(get(d, "status", "SUBMITTED")))
    msg = String(get(d, "message", ""))
    ed = get(d, "error_detail", nothing)
    cost = _round2_opt(get(d, "cost", nothing))
    st = JobStatus(
        st_enum, msg, ed === nothing ? nothing : String(ed),
        nothing, nothing, nothing, nothing, nothing, nothing, nothing, cost
    )
    sraw = get(d, "system", nothing)
    sys = if sraw isa AbstractDict && haskey(sraw, "id")
        SystemRef(
            UUID(String(sraw["id"])),
            String(get(sraw, "name", "")),
            String(get(sraw, "provider_name", ""))
        )
    else
        nothing
    end
    jtype = String(get(d, "job_type", "execute"))
    if jtype == "compile"
        return CompileJobRef(jid, ann, st_enum, msg, st, proj, sys)
    end
    return ExecuteJobRef(jid, ann, st_enum, msg, st, proj, sys)
end

"""
    save_job_ref(path, job; metadata = nothing) -> String

Atomically persist an [`ExecuteJobRef`](@ref) or [`CompileJobRef`](@ref) to a
JSON checkpoint file so a later HPC/Slurm step can resume polling and result
retrieval without resubmitting. Returns the absolute path written.
"""
function save_job_ref(
            path::AbstractString,
            job::Union{ExecuteJobRef,CompileJobRef};
            metadata::Union{AbstractDict,Nothing} = nothing
        )::String
    payload = Dict{String,Any}(
        "schema_version" => _CHECKPOINT_SCHEMA_VERSION,
        "saved_at"       => string(now(UTC)) * "Z",
        "job"            => _serialize_job_ref(job),
        "metadata"       => metadata === nothing ?
            Dict{String,Any}() : _to_string_dict(metadata)
    )
    return _atomic_write_json(path, payload)
end

"""
    load_job_ref(path) -> Union{ExecuteJobRef,CompileJobRef}

Load a job checkpoint written by [`save_job_ref`](@ref).
"""
function load_job_ref(
            path::AbstractString
        )::Union{ExecuteJobRef,CompileJobRef}
    parsed = JSON.parse(read(expanduser(path), String))
    parsed isa AbstractDict && haskey(parsed, "job") || throw(ArgumentError(
        "Invalid job checkpoint file $(repr(path)): missing \"job\" field."
    ))
    return _deserialize_job_ref(parsed["job"])
end

"""
    save_job_manifest(path, jobs; metadata = nothing) -> String

Atomically persist a collection of Nexus job references to a JSON manifest
file. Returns the absolute path written.
"""
function save_job_manifest(
            path::AbstractString,
            jobs::AbstractVector{<:Union{ExecuteJobRef,CompileJobRef}};
            metadata::Union{AbstractDict,Nothing} = nothing
        )::String
    payload = Dict{String,Any}(
        "schema_version" => _CHECKPOINT_SCHEMA_VERSION,
        "saved_at"       => string(now(UTC)) * "Z",
        "jobs"           => [_serialize_job_ref(j) for j in jobs],
        "metadata"       => metadata === nothing ?
            Dict{String,Any}() : _to_string_dict(metadata)
    )
    return _atomic_write_json(path, payload)
end

"""
    load_job_manifest(path) -> Vector{Union{ExecuteJobRef,CompileJobRef}}

Load a job manifest written by [`save_job_manifest`](@ref).
"""
function load_job_manifest(
            path::AbstractString
        )::Vector{Union{ExecuteJobRef,CompileJobRef}}
    parsed = JSON.parse(read(expanduser(path), String))
    parsed isa AbstractDict && haskey(parsed, "jobs") || throw(ArgumentError(
        "Invalid job manifest file $(repr(path)): missing \"jobs\" field."
    ))
    return Union{ExecuteJobRef,CompileJobRef}[
        _deserialize_job_ref(j) for j in parsed["jobs"]
    ]
end

"""
    resume_job(
        job_or_path;
        wait = true, download = true, allow_incomplete = false,
        version = RESULT_DEFAULT, timeout = nothing,
        strategy = nothing, on_status = nothing,
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep, max_concurrency = 8, scope = nothing,
        client = default_client()
    )

Refresh a previously submitted [`ExecuteJobRef`](@ref) or
[`CompileJobRef`](@ref) (or checkpoint path saved with [`save_job_ref`](@ref))
from Nexus, optionally wait for completion, and download its results
([`QsysResult`](@ref)s for execute jobs, [`CircuitRef`](@ref)s for compile
jobs). When `download = false`, returns the refreshed job reference. Batch
result downloads run concurrently up to `max_concurrency`.
"""
function resume_job(
            job::ExecuteJobRef;
            wait::Bool                                    = true,
            download::Bool                                = true,
            allow_incomplete::Bool                        = false,
            version::Int                                  = RESULT_DEFAULT,
            timeout::Union{Real,Nothing}                  = nothing,
            strategy::Union{AbstractWaitStrategy,Nothing} = nothing,
            on_status                                     = nothing,
            initial_interval::Real                        = 1.0,
            backoff_factor::Real                          = 1.5,
            max_interval_queued::Real                     = 30.0,
            max_interval_running::Real                    = 10.0,
            sleep_fn                                      = sleep,
            max_concurrency::Int                          = 8,
            scope::Union{AbstractString,Nothing}          = nothing,
            client::NexusClient = default_client()
        )
    refreshed = get_job(
        ; id = job.id, project = job.project, scope = scope, client = client
    )::ExecuteJobRef
    if wait
        wait_for(
            refreshed;
            timeout              = timeout,
            strategy             = strategy,
            on_status            = on_status,
            initial_interval     = initial_interval,
            backoff_factor       = backoff_factor,
            max_interval_queued  = max_interval_queued,
            max_interval_running = max_interval_running,
            sleep_fn             = sleep_fn,
            scope                = scope,
            client               = client
        )
    end
    download || return refreshed
    res_refs = job_results(
        refreshed;
        allow_incomplete = allow_incomplete,
        scope            = scope,
        client           = client
    )
    if !allow_incomplete
        for r in res_refs
            if !(r isa ExecutionResultRef)
                throw(ResourceFetchFailed(
                    "Job item $(r.job_item_integer_id) is incomplete " *
                    "(status: $(r.last_status))."
                ))
            end
        end
    end
    raw_out = _map_concurrent(
        res_refs; max_concurrency = max_concurrency
    ) do r
        if r isa ExecutionResultRef
            return download_result(
                r; version = version, scope = scope, client = client
            )
        end
        return r
    end
    out = allow_incomplete ?
        Union{QsysResult,IncompleteJobItemRef}[x for x in raw_out] :
        QsysResult[x for x in raw_out]
    return out
end

function resume_job(
            job::CompileJobRef;
            wait::Bool                                    = true,
            download::Bool                                = true,
            allow_incomplete::Bool                        = false,
            timeout::Union{Real,Nothing}                  = nothing,
            strategy::Union{AbstractWaitStrategy,Nothing} = nothing,
            on_status                                     = nothing,
            initial_interval::Real                        = 1.0,
            backoff_factor::Real                          = 1.5,
            max_interval_queued::Real                     = 30.0,
            max_interval_running::Real                    = 10.0,
            sleep_fn                                      = sleep,
            max_concurrency::Int                          = 8,
            scope::Union{AbstractString,Nothing}          = nothing,
            client::NexusClient = default_client()
        )
    refreshed = get_job(
        ; id = job.id, project = job.project, scope = scope, client = client
    )::CompileJobRef
    if wait
        wait_for(
            refreshed;
            timeout              = timeout,
            strategy             = strategy,
            on_status            = on_status,
            initial_interval     = initial_interval,
            backoff_factor       = backoff_factor,
            max_interval_queued  = max_interval_queued,
            max_interval_running = max_interval_running,
            sleep_fn             = sleep_fn,
            scope                = scope,
            client               = client
        )
    end
    download || return refreshed
    res_refs = job_results(
        refreshed;
        allow_incomplete = allow_incomplete,
        scope            = scope,
        client           = client
    )
    if !allow_incomplete
        for r in res_refs
            if !(r isa CompilationResultRef)
                throw(ResourceFetchFailed(
                    "Compile job item $(r.job_item_integer_id) is incomplete " *
                    "(status: $(r.last_status))."
                ))
            end
        end
    end
    raw_out = _map_concurrent(
        res_refs; max_concurrency = max_concurrency
    ) do r
        if r isa CompilationResultRef
            return get_compilation_output(r; scope = scope, client = client)
        end
        return r
    end
    out = allow_incomplete ?
        Union{CircuitRef,IncompleteJobItemRef}[x for x in raw_out] :
        CircuitRef[x for x in raw_out]
    return out
end

function resume_job(path::AbstractString; kwargs...)
    job = load_job_ref(path)
    return resume_job(job; kwargs...)
end
