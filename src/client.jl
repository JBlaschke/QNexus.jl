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

const _RETRYABLE_STATUSES = Set{Int}([429, 502, 503, 504])
const _IDEMPOTENT_METHODS = Set{String}([
    "GET", "HEAD", "OPTIONS", "PUT", "DELETE"
])

_esc_seg(x) = URIs.escapeuri(string(x))

function _is_existing_filepath(s::AbstractString)::Bool
    (isempty(s) || sizeof(s) > 4096 ||
     occursin('\0', s) || occursin('\n', s) || occursin('\r', s)) &&
        return false
    return try
        isfile(s)
    catch err
        err isa Base.IOError && return false
        rethrow()
    end
end

const _USE_HTTP_V2_TIMEOUTS = pkgversion(HTTP) >= v"2"

"""
    default_http_transport(
        method, url, headers, body;
        verify_ssl = true, connect_timeout = 30.0, read_timeout = 60.0
    ) -> RawResponse

Execute an HTTP request via `HTTP.jl` without throwing on non-2xx statuses.
"""
function default_http_transport(
            method::AbstractString, url::AbstractString,
            headers::Vector{Pair{String,String}}, body::Vector{UInt8};
            verify_ssl::Bool      = true,
            connect_timeout::Real = 30.0,
            read_timeout::Real    = 60.0
        )::RawResponse
    ct = Int(ceil(connect_timeout))
    rt = Int(ceil(read_timeout))
    resp = if _USE_HTTP_V2_TIMEOUTS
        HTTP.request(
            method, url, headers, body;
            status_exception         = false,
            require_ssl_verification = verify_ssl,
            connect_timeout          = ct,
            read_idle_timeout        = rt
        )
    else
        HTTP.request(
            method, url, headers, body;
            status_exception         = false,
            require_ssl_verification = verify_ssl,
            connect_timeout          = ct,
            readtimeout              = rt
        )
    end
    hdrs = Pair{String,String}[String(k) => String(v) for (k, v) in resp.headers]
    return RawResponse(Int(resp.status), hdrs, Vector{UInt8}(resp.body))
end

function _is_ws_401(err)::Bool
    if hasproperty(err, :status) && getproperty(err, :status) == 401
        return true
    elseif hasproperty(err, :response)
        resp = getproperty(err, :response)
        if hasproperty(resp, :status) && getproperty(resp, :status) == 401
            return true
        end
    elseif err isa HTTP.WebSockets.WebSocketError &&
           occursin(r"\b401\b", string(err))
        return true
    end
    return false
end

"""
    default_ws_transport(
        handler, url, headers;
        verify_ssl = true, connect_timeout = 30.0
    )

Open a client WebSocket connection via `HTTP.WebSockets.open`, passing
`handler(ws)` and returning its result. On HTTP.jl v2+, closing is dispatched
asynchronously after `handler(ws)` returns so peers that do not immediately
echo a close frame do not stall the caller.
"""
function default_ws_transport(
            handler::Function, url::AbstractString,
            headers::Vector{Pair{String,String}};
            verify_ssl::Bool      = true,
            connect_timeout::Real = 30.0
        )
    ct = Int(ceil(connect_timeout))
    if !_USE_HTTP_V2_TIMEOUTS
        return HTTP.WebSockets.open(
            handler, url;
            headers                  = headers,
            suppress_close_error     = true,
            require_ssl_verification = verify_ssl,
            connect_timeout          = ct
        )
    end
    ws = HTTP.WebSockets.open(
        url;
        headers                  = headers,
        suppress_close_error     = true,
        require_ssl_verification = verify_ssl,
        connect_timeout          = ct
    )
    try
        return handler(ws)
    catch err
        if err isa HTTP.WebSockets.WebSocketError &&
           isdefined(HTTP.WebSockets, :isok) &&
           HTTP.WebSockets.isok(err)
            return nothing
        end
        rethrow()
    finally
        if !HTTP.WebSockets.isclosed(ws)
            @async try
                close(ws, HTTP.WebSockets.CloseFrameBody(1000, ""))
            catch
            end
        end
    end
end

# ---------------------------------------------------------------------------
# Token persistence (compatible with Python `qnx login` under ~/.qnx/auth/)
# ---------------------------------------------------------------------------

function _token_dir(cfg::NexusConfig, token_type::AbstractString)
    raw = if token_type == "access_token" && _is_managed_token_env()
        cfg.managed_token_path
    else
        cfg.token_path
    end
    expanded = expanduser(raw)
    return isabspath(expanded) ? expanded : joinpath(homedir(), expanded)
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
    if !Sys.iswindows()
        try
            chmod(dir, 0o700)
        catch
            # Ignore chmod failures on filesystems that disallow mode changes
        end
    end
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
    tmp_path, io = mktemp(dir)
    try
        write(io, JSON.json(payload))
        close(io)
        if !Sys.iswindows()
            chmod(tmp_path, 0o600)
        end
        mv(tmp_path, path; force = true)
    catch
        isopen(io) && close(io)
        isfile(tmp_path) && rm(tmp_path; force = true)
        rethrow()
    end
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
    NexusClient(;
        config = NexusConfig(), access_token = nothing, refresh_token = nothing,
        transport = nothing, ws_transport = missing, load_tokens = true,
        in_memory_tokens = false
    )

HTTP client holding a [`NexusConfig`](@ref), session cookies (`myqos_id` and
`myqos_oat`), a thread-safe refresh lock, a pluggable HTTP `transport` callable
`(method, url, headers, body) -> RawResponse`, and an optional WebSocket
`ws_transport` callable `(handler, url, headers) -> result`. When a custom HTTP
`transport` is supplied and `ws_transport` is omitted, `ws_transport` defaults
to `nothing` so [`HybridStrategy`](@ref) seamlessly uses polling.
"""
mutable struct NexusClient
    config::NexusConfig
    access_token::Union{String,Nothing}
    refresh_token::Union{String,Nothing}
    transport::Any
    ws_transport::Any
    lock::ReentrantLock
    in_memory_tokens::Bool
end

_should_persist_tokens(client::NexusClient)::Bool =
    client.config.store_tokens && !client.in_memory_tokens

function NexusClient(;
            config::NexusConfig = NexusConfig(),
            access_token::Union{AbstractString,Nothing}  = nothing,
            refresh_token::Union{AbstractString,Nothing} = nothing,
            transport              = nothing,
            ws_transport           = missing,
            load_tokens::Bool      = true,
            in_memory_tokens::Bool = false
        )
    acc = access_token === nothing ? nothing : String(access_token)
    ref = refresh_token === nothing ? nothing : String(refresh_token)
    if load_tokens && !in_memory_tokens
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
            m, u, h, b;
            verify_ssl      = config.verify_ssl,
            connect_timeout = config.connect_timeout,
            read_timeout    = config.read_timeout
        )
    end
    wtr = if ws_transport !== missing
        ws_transport
    elseif transport !== nothing
        nothing
    else
        (handler, u, h) -> default_ws_transport(
            handler, u, h;
            verify_ssl      = config.verify_ssl,
            connect_timeout = config.connect_timeout
        )
    end
    return NexusClient(
        config, acc, ref, tr, wtr, ReentrantLock(), in_memory_tokens
    )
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

function _build_ws_url(
            cfg::NexusConfig, path::AbstractString,
            query::Union{AbstractDict,Vector,Nothing}
        )
    p = startswith(path, "/") ? String(path) : "/$path"
    return ws_url(cfg) * p * _encode_query(query)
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

function _build_transient_error_types()
    types = Type[EOFError, Base.IOError]
    for sym in (:ConnectError, :TimeoutError, :RequestError)
        if isdefined(HTTP, sym)
            t = getfield(HTTP, sym)
            t isa Type && !(t in types) && push!(types, t)
        elseif isdefined(HTTP.Exceptions, sym)
            t = getfield(HTTP.Exceptions, sym)
            t isa Type && !(t in types) && push!(types, t)
        end
    end
    return Tuple(types)
end

const _TRANSIENT_ERROR_TYPES = _build_transient_error_types()

function _is_transient_error(err)::Bool
    return any(T -> err isa T, _TRANSIENT_ERROR_TYPES)
end

function _retry_delay(
            resp::Union{RawResponse,Nothing}, attempt::Int, base_backoff::Float64
        )::Float64
    if resp !== nothing
        ra = _header_value(resp.headers, "retry-after")
        if ra !== nothing
            parsed = tryparse(Float64, strip(ra))
            if parsed !== nothing && parsed >= 0
                return min(parsed, 60.0)
            end
        end
    end
    return base_backoff * (2.0^(attempt - 1)) * (0.75 + 0.5 * rand())
end

function _execute_with_retry(
            client::NexusClient, method::AbstractString, url::AbstractString,
            headers::Vector{Pair{String,String}}, payload::Vector{UInt8};
            allow_retry::Bool, retry_sleep_fn
        )::RawResponse
    max_attempts = allow_retry ? client.config.max_retries + 1 : 1
    for attempt in 1:max_attempts
        resp = try
            client.transport(method, url, headers, payload)
        catch err
            if attempt < max_attempts && _is_transient_error(err)
                retry_sleep_fn(_retry_delay(
                    nothing, attempt, client.config.retry_backoff
                ))
                continue
            end
            rethrow()
        end
        if attempt < max_attempts && resp.status in _RETRYABLE_STATUSES
            retry_sleep_fn(_retry_delay(
                resp, attempt, client.config.retry_backoff
            ))
            continue
        end
        return resp
    end
    error("unreachable retry loop termination")
end

function _refresh_access_token!(
            client::NexusClient,
            failed_access_token::Union{String,Nothing} = nothing;
            retry_sleep_fn = sleep
        )
    lock(client.lock) do
        if failed_access_token !== nothing &&
           client.access_token !== nothing &&
           client.access_token != failed_access_token
            return client.access_token
        end
        if client.refresh_token === nothing || isempty(client.refresh_token)
            tok = client.in_memory_tokens ? nothing :
                _read_token(client.config, "refresh_token")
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
        resp = _execute_with_retry(
            client, "POST", url, headers, UInt8[];
            allow_retry = true, retry_sleep_fn = retry_sleep_fn
        )
        _check_sunset("/auth/tokens/refresh", resp)
        if resp.status == 401
            throw(AuthenticationError(
                "Refresh token is invalid or expired. Please log in again."
            ))
        elseif resp.status < 200 || resp.status >= 300
            throw(AuthenticationError(
                "Token refresh failed (HTTP $(resp.status)): " *
                _format_api_error(_body_text(resp))
            ))
        end
        new_id  = _extract_cookie(resp.headers, "myqos_id")
        new_oat = _extract_cookie(resp.headers, "myqos_oat")
        if new_id === nothing || isempty(new_id)
            throw(AuthenticationError(
                "Authorization cookie (`myqos_id`) missing from token " *
                "refresh response."
            ))
        end
        persist = _should_persist_tokens(client)
        if new_oat !== nothing && !isempty(new_oat)
            client.refresh_token = new_oat
            persist && _write_token(client.config, "refresh_token", new_oat)
        end
        client.access_token = new_id
        persist && _write_token(client.config, "access_token", new_id)
        return client.access_token
    end
end

function _paginate_jsonapi(
            client::NexusClient, path::AbstractString,
            base_params::Vector{Pair{String,Any}},
            parse_item::Function;
            page_number::Union{Int,Nothing} = nothing,
            page_size::Int                  = 50,
            all_pages::Bool                 = true,
            result_type::Type               = Any
        )
    results = Vector{result_type}()
    page = page_number === nothing ? 0 : page_number
    while true
        params = copy(base_params)
        push!(params, "page[number]" => page)
        push!(params, "page[size]" => page_size)
        resp = request_json(client, "GET", path; query = params)
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        items = get(parsed, "data", Any[])
        inc = get(parsed, "included", nothing)
        for item in items
            push!(results, parse_item(item, inc))
        end
        if page_number !== nothing || !all_pages || isempty(items)
            break
        end
        links = get(parsed, "links", nothing)
        if links isa AbstractDict && haskey(links, "next")
            nxt = links["next"]
            if nxt === nothing || isempty(strip(string(nxt)))
                break
            end
        elseif length(items) < page_size
            break
        end
        page += 1
    end
    return results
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
    request_json(
        client, method, path;
        query = nothing, body = nothing, form = nothing, auth = true,
        extra_headers = Pair{String,String}[], retry = nothing,
        retry_sleep_fn = sleep
    ) -> RawResponse

Send an HTTP request to `path` on `client`, encoding JSON or form payloads,
attaching session cookies when `auth = true`, retrying transient HTTP/network
errors on idempotent requests (or when `retry = true`), refreshing `myqos_id`
once on HTTP `401` (deduplicated across concurrent tasks), and warning on
`Sunset` headers.
"""
function request_json(
            client::NexusClient, method::AbstractString, path::AbstractString;
            query::Union{AbstractDict,Vector,Nothing} = nothing,
            body  = nothing,
            form::Union{AbstractDict,Nothing}         = nothing,
            auth::Bool = true,
            extra_headers::Vector{Pair{String,String}} = Pair{String,String}[],
            retry::Union{Bool,Nothing} = nothing,
            retry_sleep_fn             = sleep
        )::RawResponse
    if body !== nothing && form !== nothing
        throw(ArgumentError("Cannot specify both `body` and `form`."))
    end
    url = _build_url(client.config, path, query)
    base_headers = Pair{String,String}["X-qnexus-version" => _CLIENT_VERSION]
    append!(base_headers, extra_headers)

    payload = UInt8[]
    has_ct = _header_value(base_headers, "content-type") !== nothing
    if body !== nothing
        if !has_ct
            push!(base_headers, "Content-Type" => "application/json")
        end
        payload = Vector{UInt8}(codeunits(JSON.json(body)))
    elseif form !== nothing
        if !has_ct
            push!(
                base_headers,
                "Content-Type" => "application/x-www-form-urlencoded"
            )
        end
        encoded = join(
            [
                "$(URIs.escapeuri(String(k)))=$(URIs.escapeuri(string(v)))"
                for (k, v) in form
            ],
            "&"
        )
        payload = Vector{UInt8}(codeunits(encoded))
    end

    allow_retry = retry === nothing ?
        (uppercase(String(method)) in _IDEMPOTENT_METHODS) : retry

    headers = copy(base_headers)
    used_access_token = nothing
    if auth
        cookie, used_access_token = lock(client.lock) do
            (_cookie_header(client; include_access = true), client.access_token)
        end
        if !isempty(cookie)
            push!(headers, "Cookie" => cookie)
        end
    end

    resp = _execute_with_retry(
        client, method, url, headers, payload;
        allow_retry = allow_retry, retry_sleep_fn = retry_sleep_fn
    )
    _check_sunset(path, resp)

    if auth && resp.status == 401
        _refresh_access_token!(
            client, used_access_token; retry_sleep_fn = retry_sleep_fn
        )
        retry_headers = copy(base_headers)
        cookie = lock(client.lock) do
            _cookie_header(client; include_access = true)
        end
        if !isempty(cookie)
            push!(retry_headers, "Cookie" => cookie)
        end
        resp = _execute_with_retry(
            client, method, url, retry_headers, payload;
            allow_retry = allow_retry, retry_sleep_fn = retry_sleep_fn
        )
        _check_sunset(path, resp)
    end
    return resp
end

"""
    open_ws(
        f::Function, client::NexusClient, path::AbstractString;
        query = nothing, auth = true,
        extra_headers = Pair{String,String}[]
    )

Open a WebSocket connection to `path` on `client`, attaching session cookies
when `auth = true` and refreshing `myqos_id` once if the handshake fails with
HTTP `401`.
"""
function open_ws(
            f::Function, client::NexusClient, path::AbstractString;
            query::Union{AbstractDict,Vector,Nothing} = nothing,
            auth::Bool = true,
            extra_headers::Vector{Pair{String,String}} = Pair{String,String}[]
        )
    client.ws_transport === nothing && throw(ArgumentError(
        "NexusClient has no WebSocket transport configured."
    ))
    url = _build_ws_url(client.config, path, query)
    base_headers = Pair{String,String}["X-qnexus-version" => _CLIENT_VERSION]
    append!(base_headers, extra_headers)

    headers = copy(base_headers)
    used_access_token = nothing
    if auth
        cookie, used_access_token = lock(client.lock) do
            (
                _cookie_header(client; include_access = true),
                client.access_token
            )
        end
        if !isempty(cookie)
            push!(headers, "Cookie" => cookie)
        end
    end

    try
        return client.ws_transport(f, url, headers)
    catch err
        if auth && _is_ws_401(err)
            _refresh_access_token!(client, used_access_token)
            retry_headers = copy(base_headers)
            cookie = lock(client.lock) do
                _cookie_header(client; include_access = true)
            end
            if !isempty(cookie)
                push!(retry_headers, "Cookie" => cookie)
            end
            return client.ws_transport(f, url, retry_headers)
        end
        rethrow()
    end
end

function _map_concurrent(
            f::Function, items::AbstractVector;
            max_concurrency::Int = 8
        )::Vector{Any}
    max_concurrency >= 1 || throw(ArgumentError(
        "max_concurrency must be >= 1, got $max_concurrency."
    ))
    n = length(items)
    if n <= 1 || max_concurrency == 1
        return Any[f(item) for item in items]
    end
    eff = min(max_concurrency, n)
    snap_ctx = _copy_context(_current_context())
    snap_client = get(task_local_storage(), _CLIENT_KEY, nothing)
    results = Vector{Any}(undef, n)
    sem = Base.Semaphore(eff)
    first_err = Ref{Any}(nothing)
    err_lock = ReentrantLock()
    @sync begin
        for i in 1:n
            Base.acquire(sem)
            has_err = lock(err_lock) do
                first_err[] !== nothing
            end
            if has_err
                Base.release(sem)
                break
            end
            @async begin
                try
                    val = _run_with_context(_copy_context(snap_ctx)) do
                        if snap_client === nothing
                            return f(items[i])
                        else
                            return with_client(() -> f(items[i]), snap_client)
                        end
                    end
                    results[i] = val
                catch err
                    lock(err_lock) do
                        if first_err[] === nothing
                            first_err[] = err
                        end
                    end
                finally
                    Base.release(sem)
                end
            end
        end
    end
    if first_err[] !== nothing
        throw(first_err[])
    end
    return results
end
