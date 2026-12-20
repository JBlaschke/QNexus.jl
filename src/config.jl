# Configuration, regions, and task-local context management

"""Default production Quantinuum Nexus hostname for the US region."""
const PROD_US_DOMAIN = "nexus.quantinuum.com"

"""Default production Quantinuum Nexus hostname for the Singapore region."""
const PROD_SG_DOMAIN = "nexus.quantinuum.sg"

const _CLIENT_VERSION = "0.1.0-julia"

"""
    region_hostname(region::Symbol) -> String

Return the Nexus hostname for `region` (`:us` or `:sg`), respecting optional
`NEXUS_US_DOMAIN` and `NEXUS_SG_DOMAIN` environment variable overrides.
"""
function region_hostname(region::Symbol)
    if region == :us
        return get(ENV, "NEXUS_US_DOMAIN", PROD_US_DOMAIN)
    elseif region == :sg
        return get(ENV, "NEXUS_SG_DOMAIN", PROD_SG_DOMAIN)
    else
        throw(ArgumentError(
            "Invalid region $(repr(region)); expected :us or :sg."
        ))
    end
end

function _load_env_file(path::AbstractString)
    vals = Dict{String,String}()
    expanded = expanduser(path)
    isfile(expanded) || return vals
    for raw in eachline(expanded)
        line = strip(raw)
        (isempty(line) || startswith(line, "#")) && continue
        idx = findfirst('=', line)
        idx === nothing && continue
        key = strip(line[1:(idx - 1)])
        val = strip(line[(idx + 1):end])
        if length(val) >= 2 &&
           ((startswith(val, '"') && endswith(val, '"')) ||
            (startswith(val, '\'') && endswith(val, '\'')))
            val = val[2:(end - 1)]
        end
        vals[key] = val
    end
    return vals
end

function _cfg_get(
            file_vals::Dict{String,String}, keys::Vector{String},
            default::String
        )
    for k in keys
        haskey(ENV, k) && return ENV[k]
    end
    for k in keys
        haskey(file_vals, k) && return file_vals[k]
    end
    return default
end

function _parse_bool(raw::AbstractString, default::Bool)
    low = lowercase(strip(raw))
    if low in ("true", "1", "yes", "on")
        return true
    elseif low in ("false", "0", "no", "off")
        return false
    end
    return default
end

function _parse_positive_float(raw::AbstractString, name::AbstractString)
    t = tryparse(Float64, strip(raw))
    t === nothing && throw(ArgumentError(
        "$name must be a number, got $(repr(raw))"
    ))
    t <= 0 && throw(ArgumentError("$name must be > 0, got $t"))
    return t
end

function _parse_nonneg_float(raw::AbstractString, name::AbstractString)
    t = tryparse(Float64, strip(raw))
    t === nothing && throw(ArgumentError(
        "$name must be a number, got $(repr(raw))"
    ))
    t < 0 && throw(ArgumentError("$name must be >= 0, got $t"))
    return t
end

function _parse_nonneg_int(raw::AbstractString, name::AbstractString)
    n = tryparse(Int, strip(raw))
    n === nothing && throw(ArgumentError(
        "$name must be an integer, got $(repr(raw))"
    ))
    n < 0 && throw(ArgumentError("$name must be >= 0, got $n"))
    return n
end

function _parse_optional_timeout(raw::AbstractString)
    s = strip(raw)
    isempty(s) && return nothing
    return _parse_positive_float(s, "NEXUS_DEFAULT_JOB_TIMEOUT_SECONDS")
end

"""
    NexusConfig(; kwargs...)

Configuration settings for connecting to Quantinuum Nexus. Defaults are read
from `ENV` and the optional dotenv file at `NEXUS_CONFIG_FILE` (default
`~/.qnexus/config`), matching `Quantinuum/qnexus`:

- `NEXUS_PROTOCOL` (default `"https"`)
- `NEXUS_DOMAIN` / `NEXUS_HOST` (default `"nexus.quantinuum.com"`)
- `NEXUS_PORT` (default `443`)
- `NEXUS_VERIFY` (default `true`)
- `NEXUS_STORE_TOKENS` (default `true`)
- `NEXUS_TOKEN_PATH` (default `".qnx/auth"`)
- `NEXUS_MANAGED_TOKEN_PATH` (default `".qnx/managed_auth"`)
- `NEXUS_DEFAULT_JOB_TIMEOUT_SECONDS` (default `nothing`)
- `NEXUS_CONNECT_TIMEOUT_SECONDS` (default `30.0`)
- `NEXUS_READ_TIMEOUT_SECONDS` (default `60.0`)
- `NEXUS_MAX_RETRIES` (default `3`)
- `NEXUS_RETRY_BACKOFF_SECONDS` (default `0.5`)
"""
mutable struct NexusConfig
    protocol::String
    domain::String
    port::Int
    verify_ssl::Bool
    store_tokens::Bool
    token_path::String
    managed_token_path::String
    default_job_timeout::Union{Float64,Nothing}
    connect_timeout::Float64
    read_timeout::Float64
    max_retries::Int
    retry_backoff::Float64
end

function NexusConfig(;
            config_file::AbstractString = get(
                ENV, "NEXUS_CONFIG_FILE", "~/.qnexus/config"
            ),
            protocol::Union{AbstractString,Nothing} = nothing,
            domain::Union{AbstractString,Nothing}   = nothing,
            port::Union{Int,Nothing}                = nothing,
            verify_ssl::Union{Bool,Nothing}         = nothing,
            store_tokens::Union{Bool,Nothing}       = nothing,
            token_path::Union{AbstractString,Nothing}         = nothing,
            managed_token_path::Union{AbstractString,Nothing} = nothing,
            default_job_timeout::Union{Real,Nothing,Missing}  = missing,
            connect_timeout::Union{Real,Nothing}              = nothing,
            read_timeout::Union{Real,Nothing}                 = nothing,
            max_retries::Union{Int,Nothing}                   = nothing,
            retry_backoff::Union{Real,Nothing}                = nothing
        )
    fvals = _load_env_file(config_file)
    proto = protocol !== nothing ? String(protocol) :
        _cfg_get(fvals, ["NEXUS_PROTOCOL"], "https")
    dom = domain !== nothing ? String(domain) :
        _cfg_get(fvals, ["NEXUS_DOMAIN", "NEXUS_HOST"], PROD_US_DOMAIN)
    prt = if port !== nothing
        port
    else
        raw = _cfg_get(fvals, ["NEXUS_PORT"], "443")
        something(tryparse(Int, strip(raw)), 443)
    end
    vssl = verify_ssl !== nothing ? verify_ssl :
        _parse_bool(_cfg_get(fvals, ["NEXUS_VERIFY"], "true"), true)
    stoks = store_tokens !== nothing ? store_tokens :
        _parse_bool(_cfg_get(fvals, ["NEXUS_STORE_TOKENS"], "true"), true)
    tpath = token_path !== nothing ? String(token_path) :
        _cfg_get(fvals, ["NEXUS_TOKEN_PATH"], ".qnx/auth")
    mpath = managed_token_path !== nothing ? String(managed_token_path) :
        _cfg_get(fvals, ["NEXUS_MANAGED_TOKEN_PATH"], ".qnx/managed_auth")
    tout = if default_job_timeout === missing
        _parse_optional_timeout(
            _cfg_get(fvals, ["NEXUS_DEFAULT_JOB_TIMEOUT_SECONDS"], "")
        )
    elseif default_job_timeout === nothing
        nothing
    else
        val = Float64(default_job_timeout)
        val <= 0 && throw(ArgumentError(
            "default_job_timeout must be > 0, got $val"
        ))
        val
    end
    ctout = if connect_timeout !== nothing
        val = Float64(connect_timeout)
        val <= 0 && throw(ArgumentError(
            "connect_timeout must be > 0, got $val"
        ))
        val
    else
        _parse_positive_float(
            _cfg_get(fvals, ["NEXUS_CONNECT_TIMEOUT_SECONDS"], "30.0"),
            "NEXUS_CONNECT_TIMEOUT_SECONDS"
        )
    end
    rtout = if read_timeout !== nothing
        val = Float64(read_timeout)
        val <= 0 && throw(ArgumentError(
            "read_timeout must be > 0, got $val"
        ))
        val
    else
        _parse_positive_float(
            _cfg_get(fvals, ["NEXUS_READ_TIMEOUT_SECONDS"], "60.0"),
            "NEXUS_READ_TIMEOUT_SECONDS"
        )
    end
    mret = if max_retries !== nothing
        max_retries < 0 && throw(ArgumentError(
            "max_retries must be >= 0, got $max_retries"
        ))
        max_retries
    else
        _parse_nonneg_int(
            _cfg_get(fvals, ["NEXUS_MAX_RETRIES"], "3"),
            "NEXUS_MAX_RETRIES"
        )
    end
    rback = if retry_backoff !== nothing
        val = Float64(retry_backoff)
        val < 0 && throw(ArgumentError(
            "retry_backoff must be >= 0, got $val"
        ))
        val
    else
        _parse_nonneg_float(
            _cfg_get(fvals, ["NEXUS_RETRY_BACKOFF_SECONDS"], "0.5"),
            "NEXUS_RETRY_BACKOFF_SECONDS"
        )
    end
    return NexusConfig(
        proto, dom, prt, vssl, stoks, tpath, mpath, tout,
        ctout, rtout, mret, rback
    )
end

"""
    base_url(cfg::NexusConfig) -> String

Return the HTTP base URL for `cfg`, omitting default ports (`443` for `https`
and `80` for `http`).
"""
function base_url(cfg::NexusConfig)
    is_default = (cfg.protocol == "https" && cfg.port == 443) ||
        (cfg.protocol == "http" && cfg.port == 80)
    if is_default
        return "$(cfg.protocol)://$(cfg.domain)"
    end
    return "$(cfg.protocol)://$(cfg.domain):$(cfg.port)"
end

"""
    ws_url(cfg::NexusConfig) -> String

Return the WebSocket base URL for `cfg` (`https` → `wss`, `http` → `ws`),
omitting default ports (`443` for `wss` and `80` for `ws`).
"""
function ws_url(cfg::NexusConfig)::String
    scheme = if cfg.protocol == "https"
        "wss"
    elseif cfg.protocol == "http"
        "ws"
    else
        cfg.protocol
    end
    is_default = (scheme == "wss" && cfg.port == 443) ||
        (scheme == "ws" && cfg.port == 80)
    if is_default
        return "$(scheme)://$(cfg.domain)"
    end
    return "$(scheme)://$(cfg.domain):$(cfg.port)"
end

function _is_managed_token_env()
    val = get(ENV, "NEXUS_MANAGED_TOKENS", "")
    return !isempty(val)
end

# ---------------------------------------------------------------------------
# Task-local & global context stack
# ---------------------------------------------------------------------------

mutable struct NexusContext
    active_project::Any
    properties::Dict{String,Any}
    scope::String
    target_region::Union{String,Nothing}
    batch_id::Union{UUID,Nothing}
    max_batch_cost::Union{Float64,Nothing}
end

const _GLOBAL_CONTEXT = NexusContext(
    nothing, Dict{String,Any}(), "user", nothing, nothing, nothing
)
const _CTX_KEY = :__qnexus_context__

function _current_context()::NexusContext
    return get(task_local_storage(), _CTX_KEY, _GLOBAL_CONTEXT)::NexusContext
end

function _copy_context(ctx::NexusContext)
    return NexusContext(
        ctx.active_project, copy(ctx.properties), ctx.scope,
        ctx.target_region, ctx.batch_id, ctx.max_batch_cost
    )
end

function _run_with_context(f::Function, ctx::NexusContext)
    prev = get(task_local_storage(), _CTX_KEY, nothing)
    task_local_storage(_CTX_KEY, ctx)
    try
        return f()
    finally
        if prev === nothing
            delete!(task_local_storage(), _CTX_KEY)
        else
            task_local_storage(_CTX_KEY, prev)
        end
    end
end

"""
    set_active_project!(project)

Set the process-global active Nexus project reference used as the default when
`project` is omitted in API calls.
"""
function set_active_project!(project)
    _GLOBAL_CONTEXT.active_project = project
    return project
end

"""
    get_active_project(; required::Bool = false)

Return the active project reference from the current task-local context or
global default. Throws `ArgumentError` if `required = true` and none is set.
"""
function get_active_project(; required::Bool = false)
    proj = _current_context().active_project
    if proj === nothing && required
        throw(ArgumentError(
            "No active project set. Pass `project = proj`, call " *
            "`set_active_project!(proj)`, or wrap with `with_project(proj)`."
        ))
    end
    return proj
end

"""
    set_active_scope!(scope::AbstractString) -> String

Set the process-global default API scope (e.g. `"user"` or `"org_admin"`).
"""
function set_active_scope!(scope::AbstractString)::String
    _GLOBAL_CONTEXT.scope = String(scope)
    return _GLOBAL_CONTEXT.scope
end

"""
    get_active_scope() -> String

Return the active API scope from the current task-local context or global
default.
"""
function get_active_scope()::String
    return _current_context().scope
end

"""
    set_target_region!(region)

Set the process-global default target region (e.g. `"us"`, `"sg"`, or
`nothing`).
"""
function set_target_region!(
            region::Union{AbstractString,Symbol,Nothing}
        )
    _GLOBAL_CONTEXT.target_region = region === nothing ? nothing : String(region)
    return _GLOBAL_CONTEXT.target_region
end

"""
    get_target_region() -> Union{String,Nothing}

Return the active target region from the current task-local context or global
default.
"""
function get_target_region()::Union{String,Nothing}
    return _current_context().target_region
end

"""
    get_active_batch_id() -> Union{UUID,Nothing}

Return the active batch UUID from the current task-local context, or `nothing`
if no [`with_batch`](@ref) session is active.
"""
function get_active_batch_id()::Union{UUID,Nothing}
    return _current_context().batch_id
end

"""
    get_active_max_batch_cost() -> Union{Float64,Nothing}

Return the active `max_batch_cost` from the current task-local context, or
`nothing` if unset.
"""
function get_active_max_batch_cost()::Union{Float64,Nothing}
    return _current_context().max_batch_cost
end

"""
    with_project(f::Function, project)

Run `f()` with `project` set as the task-local active project (safe for
concurrent Julia tasks and HPC loops).
"""
function with_project(f::Function, project)
    ctx = _copy_context(_current_context())
    ctx.active_project = project
    return _run_with_context(f, ctx)
end

"""
    with_properties(f::Function, properties::AbstractDict)

Run `f()` with `properties` merged into the task-local metadata properties sent
on created projects, HUGR uploads, and jobs.
"""
function with_properties(f::Function, properties::AbstractDict)
    ctx = _copy_context(_current_context())
    for (k, v) in properties
        ctx.properties[String(k)] = v
    end
    return _run_with_context(f, ctx)
end

"""
    with_scope(f::Function, scope::AbstractString)

Run `f()` with `scope` set as the task-local Nexus API scope (e.g. `"user"` or
`"org_admin"`).
"""
function with_scope(f::Function, scope::AbstractString)
    ctx = _copy_context(_current_context())
    ctx.scope = String(scope)
    return _run_with_context(f, ctx)
end

"""
    with_target_region(f::Function, target_region)

Run `f()` with `target_region` set as the task-local default region override
for submitted jobs.
"""
function with_target_region(
            f::Function, target_region::Union{AbstractString,Symbol,Nothing}
        )
    ctx = _copy_context(_current_context())
    ctx.target_region = target_region === nothing ?
        nothing : String(target_region)
    return _run_with_context(f, ctx)
end

"""
    with_context(
        f::Function;
        project = missing, properties = missing, scope = missing,
        target_region = missing, batch_id = missing, max_batch_cost = missing
    )

Run `f()` with one or more task-local context fields overridden. Properties are
merged onto the enclosing context; all other non-`missing` fields replace the
corresponding value for the duration of `f()`.
"""
function with_context(
            f::Function;
            project                                             = missing,
            properties::Union{AbstractDict,Missing}             = missing,
            scope::Union{AbstractString,Missing}                = missing,
            target_region::Union{AbstractString,Symbol,Nothing,Missing} = missing,
            batch_id::Union{UUID,AbstractString,Nothing,Missing}        = missing,
            max_batch_cost::Union{Real,Nothing,Missing}         = missing
        )
    ctx = _copy_context(_current_context())
    if project !== missing
        ctx.active_project = project
    end
    if properties !== missing
        for (k, v) in properties
            ctx.properties[String(k)] = v
        end
    end
    if scope !== missing
        ctx.scope = String(scope)
    end
    if target_region !== missing
        ctx.target_region = target_region === nothing ?
            nothing : String(target_region)
    end
    if batch_id !== missing
        ctx.batch_id = batch_id === nothing ? nothing :
            (batch_id isa UUID ? batch_id : UUID(String(batch_id)))
    end
    if max_batch_cost !== missing
        if max_batch_cost === nothing
            ctx.max_batch_cost = nothing
        else
            val = Float64(max_batch_cost)
            val <= 0 && throw(ArgumentError(
                "max_batch_cost must be > 0, got $val"
            ))
            ctx.max_batch_cost = val
        end
    end
    return _run_with_context(f, ctx)
end

"""
    with_batch(f::Function; batch_id = nothing, max_batch_cost = nothing)

Run `f` inside a task-local hardware batching session. Generates a fresh batch
UUID when `batch_id === nothing`, automatically enables `attempt_batching` and
attaches `batch_id` / `max_batch_cost` to `HeliosConfig` and `QuantinuumConfig`
execution jobs submitted within the block that do not specify an explicit
`batch_id`. When re-entering the same `batch_id` without specifying
`max_batch_cost`, the enclosing `max_batch_cost` is preserved.

Supports both `with_batch() do ... end` and `with_batch() do bid ... end`.
"""
function with_batch(
            f::Function;
            batch_id::Union{UUID,AbstractString,Nothing} = nothing,
            max_batch_cost::Union{Real,Nothing}          = nothing
        )
    ctx = _copy_context(_current_context())
    bid = batch_id === nothing ? uuid4() :
        (batch_id isa UUID ? batch_id : UUID(String(batch_id)))
    mbc = if max_batch_cost !== nothing
        val = Float64(max_batch_cost)
        val <= 0 && throw(ArgumentError(
            "max_batch_cost must be > 0, got $val"
        ))
        val
    elseif batch_id !== nothing && bid == ctx.batch_id
        ctx.max_batch_cost
    else
        nothing
    end
    ctx.batch_id = bid
    ctx.max_batch_cost = mbc
    runner = () -> applicable(f, bid) ? f(bid) : f()
    return _run_with_context(runner, ctx)
end

function _merge_properties(extra::Union{AbstractDict,Nothing})
    merged = copy(_current_context().properties)
    if extra !== nothing
        for (k, v) in extra
            merged[String(k)] = v
        end
    end
    return merged
end

function _resolve_project(project)
    proj = project === nothing ? get_active_project(; required = true) : project
    return proj
end

function _resolve_scope(scope::Union{AbstractString,Nothing})
    return scope === nothing ? _current_context().scope : String(scope)
end

function _resolve_region(target_region::Union{AbstractString,Symbol,Nothing})
    if target_region === nothing
        return _current_context().target_region
    end
    return String(target_region)
end
