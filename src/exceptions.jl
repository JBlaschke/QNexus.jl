# Exception hierarchy for QNexus.jl

"""
    QNexusError <: Exception

Abstract supertype for all errors raised by `QNexus.jl`.
"""
abstract type QNexusError <: Exception end

"""
    AuthenticationError <: QNexusError

Raised when authentication fails, cookies/tokens are missing or expired, or
terms and conditions have not been accepted.
"""
struct AuthenticationError <: QNexusError
    msg::String
end

Base.showerror(io::IO, e::AuthenticationError) =
    print(io, "AuthenticationError: ", e.msg)

const _VALIDATION_LOC_ENVELOPE = Set{String}([
    "body", "data", "attributes", "execute", "compile", "definition"
])

function _clean_validation_loc(loc)::String
    (loc isa AbstractVector && !isempty(loc)) || return ""
    start_idx = findfirst(el -> !(string(el) in _VALIDATION_LOC_ENVELOPE), loc)
    parts = start_idx === nothing ? (loc[end],) : @view(loc[start_idx:end])
    io = IOBuffer()
    first_part = true
    for el in parts
        if el isa Integer
            print(io, '[', el, ']')
        else
            first_part || print(io, '.')
            print(io, el)
        end
        first_part = false
    end
    return String(take!(io))
end

function _clean_validation_msg(msg::AbstractString)::String
    for prefix in ("Value error, ", "Assertion failed, ")
        if startswith(msg, prefix)
            return String(msg[(ncodeunits(prefix) + 1):end])
        end
    end
    return String(msg)
end

function _format_api_error_value(val)::Union{String,Nothing}
    val isa AbstractDict || return nothing
    if haskey(val, "detail")
        d = val["detail"]
        if d isa AbstractString
            return String(d)
        elseif d isa AbstractDict
            return _format_api_error_value(d)
        elseif d isa AbstractVector
            entries = String[]
            for item in d
                if item isa AbstractDict
                    loc_str = _clean_validation_loc(get(item, "loc", nothing))
                    raw_m = get(item, "msg", nothing)
                    m_str = raw_m isa AbstractString ?
                        _clean_validation_msg(raw_m) : ""
                    if isempty(m_str)
                        fallback = _format_api_error_value(item)
                        m_str = (fallback !== nothing && !isempty(fallback)) ?
                            fallback : string(item)
                    end
                    push!(entries, isempty(loc_str) ? m_str : "$loc_str: $m_str")
                else
                    push!(entries, string(item))
                end
            end
            isempty(entries) && return nothing
            length(entries) == 1 && return entries[1]
            return "\n" * join(("  • " * s for s in entries), "\n")
        end
    elseif haskey(val, "message") && val["message"] isa AbstractString
        m = String(val["message"])
        code = get(val, "code", nothing)
        if code !== nothing && !isempty(string(code)) &&
           !occursin("code:", m)
            m = "$m (code: $code)"
        end
        return m
    elseif haskey(val, "errors") && val["errors"] isa AbstractVector
        entries = String[]
        for item in val["errors"]
            if item isa AbstractDict
                raw_t = get(item, "title", nothing)
                raw_d = get(item, "detail", nothing)
                t = raw_t isa AbstractString ? strip(raw_t) : ""
                d = raw_d isa AbstractString ? strip(raw_d) : ""
                s = if !isempty(t) && !isempty(d) && t != d
                    "$t: $d"
                elseif !isempty(d)
                    String(d)
                elseif !isempty(t)
                    String(t)
                else
                    fallback = _format_api_error_value(item)
                    (fallback !== nothing && !isempty(fallback)) ?
                        fallback : string(item)
                end
                code = get(item, "code", nothing)
                if code !== nothing && !isempty(string(code)) &&
                   !occursin("code:", s)
                    s = "$s (code: $code)"
                end
                push!(entries, s)
            else
                push!(entries, string(item))
            end
        end
        isempty(entries) && return nothing
        length(entries) == 1 && return entries[1]
        return "\n" * join(("  • " * s for s in entries), "\n")
    elseif haskey(val, "error") && val["error"] isa AbstractString
        err = String(val["error"])
        desc = get(val, "error_description", nothing)
        return (desc isa AbstractString && !isempty(desc)) ?
            "$err: $desc" : err
    end
    return nothing
end

function _format_api_error(raw::AbstractString)::String
    stripped = strip(raw)
    isempty(stripped) && return ""
    (startswith(stripped, '{') || startswith(stripped, '[')) ||
        return String(raw)
    parsed = try
        JSON.parse(stripped)
    catch
        return String(raw)
    end
    formatted = _format_api_error_value(parsed)
    return (formatted !== nothing && !isempty(formatted)) ?
        formatted : String(raw)
end

function _api_error_hint(
            formatted::AbstractString, status_code::Union{Int,Nothing}
        )::Union{String,Nothing}
    if occursin("emulator_config", formatted) && occursin("Helios", formatted)
        return "Pass `emulator_config = HeliosEmulatorConfig(...)` inside " *
            "`HeliosConfig`, e.g. `HeliosConfig(; system_name = \"Helios-1E\", " *
            "emulator_config = HeliosEmulatorConfig(; error_model = QSystemErrorModel()))`."
    elseif occursin("DepolarizingErrorModel", formatted) &&
           occursin("only available for emulators in", formatted)
        return "On `\"Helios-1E\"`, use `error_model = QSystemErrorModel()` " *
            "(hardware-calibrated noise) or `NoErrorModel()`. For " *
            "`DepolarizingErrorModel`, use `system_name = \"Helios-1E-lite\"`, " *
            "`SeleneConfig`, or `SelenePlusConfig`."
    elseif occursin("You do not have access to this machine", formatted)
        return "Run `list_devices()` to check machines available to your " *
            "account, or pass the required `user_group = \"...\"` keyword argument."
    elseif status_code == 401
        return "Your session may have expired — call `login()` or " *
            "`login_with_token(...)` to re-authenticate."
    elseif status_code == 403
        return "Check your project or machine permissions, or pass the " *
            "appropriate `user_group = \"...\"` keyword argument."
    end
    return nothing
end

function _show_http_error(io::IO, typename::AbstractString, e)
    print(io, typename)
    if e.status_code !== nothing
        print(io, " (HTTP ", e.status_code, ")")
    end
    formatted = _format_api_error(e.msg)
    if startswith(formatted, '\n')
        print(io, ":", formatted)
    else
        print(io, ": ", formatted)
    end
    hint = _api_error_hint(formatted, e.status_code)
    if hint !== nothing
        print(io, "\nHint: ", hint)
    end
end

function _backend_config_hint(T)::Union{String,Nothing}
    T isa Type || return nothing
    if T <: HeliosEmulatorConfig
        return "`HeliosEmulatorConfig` is not a standalone backend config " *
            "(`<: AbstractBackendConfig`). Wrap it inside `HeliosConfig`, " *
            "e.g. `HeliosConfig(; system_name = \"Helios-1E\", " *
            "emulator_config = HeliosEmulatorConfig(; error_model = QSystemErrorModel()))`."
    elseif T <: AbstractSimulatorConfig || T <: AbstractErrorModel ||
           T <: AbstractRuntimeConfig
        return "`$(T)` is not a standalone backend config " *
            "(`<: AbstractBackendConfig`). Pass it inside `SeleneConfig`, " *
            "`SelenePlusConfig`, or `HeliosConfig(; system_name = \"Helios-1E\", " *
            "emulator_config = HeliosEmulatorConfig(...))`."
    end
    return nothing
end

function _register_error_hints()
    isdefined(Base.Experimental, :register_error_hint) || return nothing
    Base.Experimental.register_error_hint(MethodError) do io, exc, argtypes, kwargs
        if exc.f in (execute, execute_async, start_execute_job, start_compile_job, compile_circuit)
            for T in argtypes
                hint = _backend_config_hint(T)
                if hint !== nothing
                    print(io, "\nHint: ", hint)
                    break
                end
            end
        end
    end
    Base.Experimental.register_error_hint(TypeError) do io, exc
        if exc.expected === AbstractBackendConfig
            hint = _backend_config_hint(typeof(exc.got))
            if hint !== nothing
                print(io, "\nHint: ", hint)
            end
        end
    end
    return nothing
end

"""
    ResourceFetchFailed <: QNexusError

Raised when fetching a resource from Quantinuum Nexus returns an unexpected
HTTP status code.
"""
struct ResourceFetchFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceFetchFailed(msg::AbstractString) =
    ResourceFetchFailed(String(msg), nothing)

Base.showerror(io::IO, e::ResourceFetchFailed) =
    _show_http_error(io, "ResourceFetchFailed", e)

"""
    ResourceCreateFailed <: QNexusError

Raised when creating or uploading a resource returns an unexpected HTTP status.
"""
struct ResourceCreateFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceCreateFailed(msg::AbstractString) =
    ResourceCreateFailed(String(msg), nothing)

Base.showerror(io::IO, e::ResourceCreateFailed) =
    _show_http_error(io, "ResourceCreateFailed", e)

"""
    ResourceUpdateFailed <: QNexusError

Raised when updating a resource returns an unexpected HTTP status.
"""
struct ResourceUpdateFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceUpdateFailed(msg::AbstractString) =
    ResourceUpdateFailed(String(msg), nothing)

Base.showerror(io::IO, e::ResourceUpdateFailed) =
    _show_http_error(io, "ResourceUpdateFailed", e)

"""
    ResourceDeleteFailed <: QNexusError

Raised when deleting a resource returns an unexpected HTTP status.
"""
struct ResourceDeleteFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceDeleteFailed(msg::AbstractString) =
    ResourceDeleteFailed(String(msg), nothing)

Base.showerror(io::IO, e::ResourceDeleteFailed) =
    _show_http_error(io, "ResourceDeleteFailed", e)

"""
    ZeroMatches <: QNexusError

Raised when a unique-resource lookup matches zero items or returns HTTP 404.
"""
struct ZeroMatches <: QNexusError
    msg::String
end

ZeroMatches() = ZeroMatches("Query matched zero resources.")

Base.showerror(io::IO, e::ZeroMatches) =
    print(io, "ZeroMatches: ", e.msg)

"""
    MultipleMatches <: QNexusError

Raised when a unique-resource lookup matches more than one item.
"""
struct MultipleMatches <: QNexusError
    msg::String
end

MultipleMatches() = MultipleMatches("Query matched multiple resources.")

Base.showerror(io::IO, e::MultipleMatches) =
    print(io, "MultipleMatches: ", e.msg)

"""
    DataGone <: QNexusError

Raised when requested Nexus data has expired or been deleted (HTTP 410).
"""
struct DataGone <: QNexusError
    msg::String
end

DataGone() = DataGone("Requested data is no longer available.")

Base.showerror(io::IO, e::DataGone) =
    print(io, "DataGone: ", e.msg)

"""
    JobError <: QNexusError

Raised when a waited-on job finishes in a failure state (`ERROR`, `CANCELLED`,
`DEPLETED`, or `TERMINATED`).
"""
struct JobError <: QNexusError
    msg::String
    status::Any
end

JobError(msg::AbstractString) = JobError(String(msg), nothing)

function Base.showerror(io::IO, e::JobError)
    print(io, "JobError: ", e.msg)
    hint = _api_error_hint(e.msg, nothing)
    if hint !== nothing
        print(io, "\nHint: ", hint)
    end
end

"""
    JobTimeoutError <: QNexusError

Raised when [`wait_for`](@ref) exceeds its configured timeout.
"""
struct JobTimeoutError <: QNexusError
    msg::String
end

Base.showerror(io::IO, e::JobTimeoutError) =
    print(io, "JobTimeoutError: ", e.msg)
