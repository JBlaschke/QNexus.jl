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

function _parse_optional_timeout(raw::AbstractString)
    s = strip(raw)
    isempty(s) && return nothing
    t = tryparse(Float64, s)
    t === nothing && throw(ArgumentError(
        "NEXUS_DEFAULT_JOB_TIMEOUT_SECONDS must be a number, got $(repr(raw))"
    ))
    t <= 0 && throw(ArgumentError(
        "NEXUS_DEFAULT_JOB_TIMEOUT_SECONDS must be > 0, got $t"
    ))
    return t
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
            default_job_timeout::Union{Real,Nothing,Missing}  = missing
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
        Float64(default_job_timeout)
    end
    return NexusConfig(proto, dom, prt, vssl, stoks, tpath, mpath, tout)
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
end

const _GLOBAL_CONTEXT = NexusContext(nothing, Dict{String,Any}(), "user", nothing)
const _CTX_KEY = :__qnexus_context__

function _current_context()::NexusContext
    return get(task_local_storage(), _CTX_KEY, _GLOBAL_CONTEXT)::NexusContext
end

function _copy_context(ctx::NexusContext)
    return NexusContext(
        ctx.active_project, copy(ctx.properties), ctx.scope, ctx.target_region
    )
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
    with_project(f::Function, project)

Run `f()` with `project` set as the task-local active project (safe for
concurrent Julia tasks and HPC loops).
"""
function with_project(f::Function, project)
    prev = get(task_local_storage(), _CTX_KEY, nothing)
    ctx = _copy_context(_current_context())
    ctx.active_project = project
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
    with_properties(f::Function, properties::AbstractDict)

Run `f()` with `properties` merged into the task-local metadata properties sent
on created projects, HUGR uploads, and jobs.
"""
function with_properties(f::Function, properties::AbstractDict)
    prev = get(task_local_storage(), _CTX_KEY, nothing)
    ctx = _copy_context(_current_context())
    for (k, v) in properties
        ctx.properties[String(k)] = v
    end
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
