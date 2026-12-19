# HTTP transport, token persistence, cookie auth refresh, and JSON helpers

const _TOKEN_FILES = Dict{String,String}(
    "access_token"  => "id.json",
    "refresh_token" => "token.json"
)

"""
    RawResponse(status, headers, body)

Lightweight HTTP response container returned by client transports, enabling
mocking and unit testing without network access.
"""
struct RawResponse
    status::Int
    headers::Vector{Pair{String,String}}
    body::Vector{UInt8}
end

function _json_body(resp::RawResponse)
    isempty(resp.body) && return nothing
    return JSON.parse(String(resp.body))
end

function _body_text(resp::RawResponse)
    return String(copy(resp.body))
end

function _extract_cookie(
            headers::Vector{Pair{String,String}}, name::AbstractString
        )
    prefix = "$(name)="
    found = nothing
    for (k, v) in headers
        lowercase(k) == "set-cookie" || continue
        first_part = strip(split(v, ';'; limit = 2)[1])
        if startswith(first_part, prefix)
            found = String(first_part[(length(prefix) + 1):end])
        end
    end
    return found
end

function _header_value(
            headers::Vector{Pair{String,String}}, name::AbstractString
        )
    target = lowercase(name)
    for (k, v) in headers
        if lowercase(k) == target
            return v
        end
    end
    return nothing
end

"""
    default_http_transport(method, url, headers, body; verify_ssl = true) -> RawResponse

Execute an HTTP request via `HTTP.jl` without throwing on non-2xx statuses.
"""
function default_http_transport(
            method::AbstractString, url::AbstractString,
            headers::Vector{Pair{String,String}}, body::Vector{UInt8};
            verify_ssl::Bool = true
        )::RawResponse
    resp = HTTP.request(
        method, url, headers, body;
        status_exception         = false,
        require_ssl_verification = verify_ssl
    )
    hdrs = Pair{String,String}[String(k) => String(v) for (k, v) in resp.headers]
    return RawResponse(Int(resp.status), hdrs, Vector{UInt8}(resp.body))
end

# ---------------------------------------------------------------------------
# Token persistence (compatible with Python `qnx login` under ~/.qnx/auth/)
# ---------------------------------------------------------------------------

function _token_dir(cfg::NexusConfig, token_type::AbstractString)
    if token_type == "access_token" && _is_managed_token_env()
        return joinpath(homedir(), cfg.managed_token_path)
    end
    return joinpath(homedir(), cfg.token_path)
end

function _read_token(cfg::NexusConfig, token_type::AbstractString)
    haskey(_TOKEN_FILES, token_type) || throw(ArgumentError(
        "Unknown token type: $(repr(token_type))"
    ))
    path = joinpath(_token_dir(cfg, token_type), _TOKEN_FILES[token_type])
    isfile(path) || return nothing
    parsed = JSON.parse(read(path, String))
    data = get(parsed, "data", nothing)
    data isa AbstractDict || return nothing
    tok = get(data, token_type, nothing)
    return tok === nothing ? nothing : String(tok)
end

function _write_token(
            cfg::NexusConfig, token_type::AbstractString, token::AbstractString
        )
    cfg.store_tokens || return
    if _is_managed_token_env() && token_type == "refresh_token"
        return
    end
    dir = _token_dir(cfg, token_type)
    mkpath(dir)
    path = joinpath(dir, _TOKEN_FILES[token_type])
    payload = if token_type == "access_token"
        Dict("data" => Dict("access_token" => String(token)))
    else
        Dict(
            "data" => Dict(
                "refresh_token"        => String(token),
                "delete_version_after" => nothing
            )
        )
    end
    write(path, JSON.json(payload))
    return
end

function _remove_token(cfg::NexusConfig, token_type::AbstractString)
    cfg.store_tokens || return
    if _is_managed_token_env() && token_type == "refresh_token"
        return
    end
    path = joinpath(_token_dir(cfg, token_type), _TOKEN_FILES[token_type])
    isfile(path) && rm(path)
    return
end

# ---------------------------------------------------------------------------
# Client struct & task-local / global default client
# ---------------------------------------------------------------------------

"""
    NexusClient(; config = NexusConfig(), access_token = nothing, refresh_token = nothing, transport = nothing, load_tokens = true)

HTTP client holding a [`NexusConfig`](@ref), session cookies (`myqos_id` and
`myqos_oat`), a thread-safe refresh lock, and a pluggable `transport` callable
`(method, url, headers, body) -> RawResponse`.
"""
mutable struct NexusClient
    config::NexusConfig
    access_token::Union{String,Nothing}
    refresh_token::Union{String,Nothing}
    transport::Any
    lock::ReentrantLock
end

function NexusClient(;
            config::NexusConfig = NexusConfig(),
            access_token::Union{AbstractString,Nothing}  = nothing,
            refresh_token::Union{AbstractString,Nothing} = nothing,
            transport   = nothing,
            load_tokens::Bool = true
        )
    acc = access_token === nothing ? nothing : String(access_token)
    ref = refresh_token === nothing ? nothing : String(refresh_token)
    if load_tokens
        if acc === nothing
            acc = _read_token(config, "access_token")
        end
        if ref === nothing
            ref = _read_token(config, "refresh_token")
        end
    end
    tr = if transport !== nothing
        transport
    else
        (m, u, h, b) -> default_http_transport(
            m, u, h, b; verify_ssl = config.verify_ssl
        )
    end
    return NexusClient(config, acc, ref, tr, ReentrantLock())
end

const _DEFAULT_CLIENT = Ref{Union{NexusClient,Nothing}}(nothing)
const _CLIENT_KEY = :__qnexus_client__

"""
    default_client(; reload::Bool = false) -> NexusClient

Return the active [`NexusClient`](@ref) from task-local storage (if set via
[`with_client`](@ref)) or the process-global default client. Pass
`reload = true` to reconstruct the global client from config and disk tokens.
"""
function default_client(; reload::Bool = false)::NexusClient
    tl = get(task_local_storage(), _CLIENT_KEY, nothing)
    if tl !== nothing && !reload
        return tl::NexusClient
    end
    if _DEFAULT_CLIENT[] === nothing || reload
        _DEFAULT_CLIENT[] = NexusClient()
    end
    return _DEFAULT_CLIENT[]::NexusClient
end

"""
    with_client(f::Function, client::NexusClient)

Execute `f()` with `client` bound as the task-local default client (safe for
multi-user or multi-task HPC workflows).
"""
function with_client(f::Function, client::NexusClient)
    prev = get(task_local_storage(), _CLIENT_KEY, nothing)
    task_local_storage(_CLIENT_KEY, client)
    try
        return f()
    finally
        if prev === nothing
            delete!(task_local_storage(), _CLIENT_KEY)
        else
            task_local_storage(_CLIENT_KEY, prev)
        end
    end
end

# ---------------------------------------------------------------------------
# URL encoding, cookies, automatic 401 refresh & error handling
# ---------------------------------------------------------------------------

function _encode_query(query::Union{AbstractDict,Vector,Nothing})
    query === nothing && return ""
    parts = String[]
    for (k, v) in query
        v === nothing && continue
        ek = URIs.escapeuri(String(k))
        if v isa AbstractVector
            for item in v
                item === nothing && continue
                push!(parts, "$ek=$(URIs.escapeuri(string(item)))")
            end
        elseif v isa Bool
            push!(parts, "$ek=$(v ? "true" : "false")")
        else
            push!(parts, "$ek=$(URIs.escapeuri(string(v)))")
        end
    end
    return isempty(parts) ? "" : "?" * join(parts, "&")
end

function _build_url(
            cfg::NexusConfig, path::AbstractString,
            query::Union{AbstractDict,Vector,Nothing}
        )
    p = startswith(path, "/") ? String(path) : "/$path"
    return base_url(cfg) * p * _encode_query(query)
end

function _cookie_header(client::NexusClient; include_access::Bool = true)
    parts = String[]
    if client.refresh_token !== nothing && !isempty(client.refresh_token)
        push!(parts, "myqos_oat=$(client.refresh_token)")
    end
    if include_access &&
       client.access_token !== nothing && !isempty(client.access_token)
        push!(parts, "myqos_id=$(client.access_token)")
    end
    return join(parts, "; ")
end

function _check_sunset(path::AbstractString, resp::RawResponse)
    sunset = _header_value(resp.headers, "sunset")
    if sunset !== nothing
        @warn(
            "Nexus API endpoint ($path) is deprecated and will be removed " *
            "on $sunset."
        )
    end
end

function _refresh_access_token!(client::NexusClient)
    lock(client.lock) do
        if client.refresh_token === nothing || isempty(client.refresh_token)
            tok = _read_token(client.config, "refresh_token")
            if tok === nothing || isempty(tok)
                throw(AuthenticationError(
                    "Not authenticated. Call `login()`, " *
                    "`login_with_credentials(...)`, or " *
                    "`login_with_token(...)`."
                ))
            end
            client.refresh_token = tok
        end
        url = _build_url(client.config, "/auth/tokens/refresh", nothing)
        headers = Pair{String,String}[
            "X-qnexus-version" => _CLIENT_VERSION,
            "Cookie"           => _cookie_header(client; include_access = false)
        ]
        resp = client.transport("POST", url, headers, UInt8[])
        if resp.status == 401
            throw(AuthenticationError(
                "Refresh token is invalid or expired. Please log in again."
            ))
        elseif resp.status < 200 || resp.status >= 300
            throw(AuthenticationError(
                "Token refresh failed (HTTP $(resp.status)): " *
                _body_text(resp)
            ))
        end
        new_id  = _extract_cookie(resp.headers, "myqos_id")
        new_oat = _extract_cookie(resp.headers, "myqos_oat")
        if new_oat !== nothing && !isempty(new_oat)
            client.refresh_token = new_oat
            _write_token(client.config, "refresh_token", new_oat)
        end
        if new_id !== nothing && !isempty(new_id)
            client.access_token = new_id
            _write_token(client.config, "access_token", new_id)
        end
        return client.access_token
    end
end

function _handle_fetch_errors(resp::RawResponse)
    if resp.status == 404
        throw(ZeroMatches())
    elseif resp.status == 410
        throw(DataGone())
    elseif resp.status != 200
        throw(ResourceFetchFailed(_body_text(resp), resp.status))
    end
    return nothing
end

"""
    request_json(client, method, path; query = nothing, body = nothing, form = nothing, auth = true, extra_headers = Pair{String,String}[]) -> RawResponse

Send an HTTP request to `path` on `client`, encoding JSON or form payloads,
attaching session cookies when `auth = true`, refreshing `myqos_id` once on
HTTP `401`, and warning on `Sunset` headers.
"""
function request_json(
            client::NexusClient, method::AbstractString, path::AbstractString;
            query::Union{AbstractDict,Vector,Nothing} = nothing,
            body  = nothing,
            form::Union{AbstractDict,Nothing}         = nothing,
            auth::Bool = true,
            extra_headers::Vector{Pair{String,String}} = Pair{String,String}[]
        )::RawResponse
    url = _build_url(client.config, path, query)
    base_headers = Pair{String,String}["X-qnexus-version" => _CLIENT_VERSION]
    append!(base_headers, extra_headers)

    payload = UInt8[]
    if body !== nothing
        push!(base_headers, "Content-Type" => "application/json")
        payload = Vector{UInt8}(codeunits(JSON.json(body)))
    elseif form !== nothing
        push!(
            base_headers,
            "Content-Type" => "application/x-www-form-urlencoded"
        )
        encoded = join(
            [
                "$(URIs.escapeuri(String(k)))=$(URIs.escapeuri(string(v)))"
                for (k, v) in form
            ],
            "&"
        )
        payload = Vector{UInt8}(codeunits(encoded))
    end

    headers = copy(base_headers)
    if auth
        cookie = lock(client.lock) do
            _cookie_header(client; include_access = true)
        end
        if !isempty(cookie)
            push!(headers, "Cookie" => cookie)
        end
    end

    resp = client.transport(method, url, headers, payload)
    _check_sunset(path, resp)

    if auth && resp.status == 401
        _refresh_access_token!(client)
        retry_headers = copy(base_headers)
        cookie = lock(client.lock) do
            _cookie_header(client; include_access = true)
        end
        if !isempty(cookie)
            push!(retry_headers, "Cookie" => cookie)
        end
        resp = client.transport(method, url, retry_headers, payload)
    end
    return resp
end
