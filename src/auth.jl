# Authentication workflows matching Quantinuum Nexus `/auth/*` endpoints

function _auth_response_check(resp::RawResponse, description::AbstractString)
    if resp.status == 401
        throw(AuthenticationError(
            "Authorization failure attempting: $description.\n" *
            "Server Response: $(_format_api_error(_body_text(resp)))"
        ))
    elseif resp.status != 200
        throw(AuthenticationError(
            "HTTP $(resp.status) attempting: $description.\n" *
            "Server Response: $(_format_api_error(_body_text(resp)))"
        ))
    end
end

function _store_tokens!(
            client::NexusClient, oat::AbstractString, id::AbstractString
        )
    lock(client.lock) do
        client.refresh_token    = String(oat)
        client.access_token     = String(id)
        client.in_memory_tokens = false
    end
    _write_token(client.config, "refresh_token", oat)
    _write_token(client.config, "access_token", id)
    return nothing
end

function _store_auth_cookies!(client::NexusClient, resp::RawResponse)
    oat = _extract_cookie(resp.headers, "myqos_oat")
    id  = _extract_cookie(resp.headers, "myqos_id")
    if oat === nothing || isempty(oat) || id === nothing || isempty(id)
        throw(AuthenticationError(
            "Authorization cookies (`myqos_oat`, `myqos_id`) missing from " *
            "response."
        ))
    end
    return _store_tokens!(client, oat, id)
end

function _open_url_in_browser(url::AbstractString)
    try
        if Sys.isapple()
            run(detach(pipeline(`open $url`; stdout = devnull, stderr = devnull)))
        elseif Sys.islinux()
            run(detach(pipeline(
                `xdg-open $url`; stdout = devnull, stderr = devnull
            )))
        elseif Sys.iswindows()
            run(detach(`rundll32 url.dll,FileProtocolHandler $url`))
        end
    catch
        # Headless/HPC node: caller prints the verification URI
    end
    return nothing
end

"""
    get_token_expiry(; client = default_client()) -> Int

Return the remaining TTL (in seconds) of the current refresh token (`myqos_oat`)
via `GET /auth/tokens`.
"""
function get_token_expiry(; client::NexusClient = default_client())::Int
    resp = request_json(client, "GET", "/auth/tokens")
    if resp.status == 401
        throw(AuthenticationError("Not authenticated or token expired."))
    elseif resp.status != 200
        throw(ResourceFetchFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    ttl = parsed["token_status"]["ttl"]
    ttl isa Integer || throw(ArgumentError(
        "Expected integer TTL, got $(typeof(ttl)): $ttl"
    ))
    return Int(ttl)
end

"""
    is_logged_in(; client = default_client()) -> Bool

Return `true` if valid authentication tokens are active and accepted by the
Nexus server, warning if the refresh token expires within 24 hours.
"""
function is_logged_in(; client::NexusClient = default_client())::Bool
    has_tokens = lock(client.lock) do
        (client.refresh_token !== nothing && !isempty(client.refresh_token)) ||
        (client.access_token !== nothing && !isempty(client.access_token))
    end
    if !has_tokens
        if client.in_memory_tokens || !client.config.store_tokens
            return false
        end
        tok = _read_token(client.config, "refresh_token")
        acc = _read_token(client.config, "access_token")
        (tok === nothing || acc === nothing) && return false
    end
    try
        ttl = get_token_expiry(; client = client)
        if ttl / 3600 < 24
            @warn(
                "Your Nexus refresh token expires in less than 24 hours " *
                "($ttl s left). Run `login(force = true)` to refresh."
            )
        end
        return true
    catch err
        if err isa AuthenticationError || err isa ResourceFetchFailed
            return false
        end
        rethrow()
    end
end

"""
    login(;
        force = false, region = nothing, open_browser = true,
        poll_fn = sleep, client = default_client()
    )

Authenticate with Quantinuum Nexus using the OAuth device-authorization flow
(`/auth/device/device_authorization` and `/auth/device/token`). Compatible with
tokens stored by Python `qnx login` in `~/.qnx/auth/`.
"""
function login(;
            force::Bool = false,
            region::Union{Symbol,Nothing} = nothing,
            open_browser::Bool = true,
            poll_fn = sleep,
            client::NexusClient = default_client()
        )
    domain_changed = false
    if region !== nothing
        new_domain = region_hostname(region)
        if new_domain != client.config.domain
            client.config.domain = new_domain
            domain_changed = true
        end
    end
    if !force && !domain_changed && is_logged_in(; client = client)
        return nothing
    end

    init_resp = request_json(
        client, "POST", "/auth/device/device_authorization";
        form = Dict("client_id" => "scales", "scope" => "myqos"),
        auth = false
    )
    _auth_response_check(init_resp, "device authorization")
    data = _json_body(init_resp)
    user_code   = String(data["user_code"])
    device_code = String(data["device_code"])
    verify_uri  = String(data["verification_uri_complete"])
    expires_in  = Float64(data["expires_in"])
    interval    = Float64(data["interval"])

    println("Browser log in initiated.")
    println("Verification code: ", user_code)
    println("Verification URL:  ", verify_uri)
    open_browser && _open_url_in_browser(verify_uri)

    elapsed = 0.0
    while elapsed < expires_in
        poll_fn(interval)
        elapsed += interval
        tok_resp = request_json(
            client, "POST", "/auth/device/token";
            form = Dict(
                "grant_type"  => "urn:ietf:params:oauth:grant-type:device_code",
                "device_code" => device_code,
                "client_id"   => "scales"
            ),
            auth = false
        )
        if tok_resp.status == 400
            err_body = _json_body(tok_resp)
            err_code = err_body isa AbstractDict ?
                uppercase(string(get(err_body, "error", ""))) : ""
            if err_code == "AUTHORIZATION_PENDING"
                continue
            elseif err_code == "SLOW_DOWN"
                interval += 5.0
                continue
            end
        elseif tok_resp.status == 429
            interval += 5.0
            continue
        end
        _auth_response_check(tok_resp, "device token exchange")
        tok_body = _json_body(tok_resp)
        oat = if tok_body isa AbstractDict &&
                 haskey(tok_body, "refresh_token")
            String(tok_body["refresh_token"])
        else
            _extract_cookie(tok_resp.headers, "myqos_oat")
        end
        id = if tok_body isa AbstractDict &&
                haskey(tok_body, "access_token")
            String(tok_body["access_token"])
        else
            _extract_cookie(tok_resp.headers, "myqos_id")
        end
        if oat === nothing || isempty(oat) || id === nothing || isempty(id)
            throw(AuthenticationError(
                "Authorization tokens (`refresh_token`, `access_token`) " *
                "missing from device token response."
            ))
        end
        _store_tokens!(client, oat, id)
        if tok_body isa AbstractDict && haskey(tok_body, "email")
            println("Successfully logged in as $(tok_body["email"]).")
        end
        return nothing
    end
    throw(AuthenticationError("Device authorization timed out."))
end

"""
    login_with_credentials(
        email, password;
        mfa_code = nothing, mfa_callback = nothing, client = default_client()
    )

Authenticate directly with `email` and `password` via `POST /auth/login`.
Supports MFA challenges via `mfa_code` or a zero-argument `mfa_callback`.
"""
function login_with_credentials(
            email::AbstractString, password::AbstractString;
            mfa_code::Union{AbstractString,Nothing} = nothing,
            mfa_callback = nothing,
            client::NexusClient = default_client()
        )
    resp = request_json(
        client, "POST", "/auth/login";
        body = Dict("email" => String(email), "password" => String(password)),
        auth = false
    )
    parsed = _json_body(resp)
    redirect_uri = parsed isa AbstractDict ?
        String(get(parsed, "redirect_uri", "")) : ""

    if startswith(redirect_uri, "/auth/mfa_challenge/")
        code = if mfa_code !== nothing
            String(mfa_code)
        elseif mfa_callback !== nothing
            String(mfa_callback())
        else
            throw(AuthenticationError(
                "MFA verification required. Pass `mfa_code` or `mfa_callback`."
            ))
        end
        resp = request_json(
            client, "POST", "/auth/mfa_challenge";
            body = Dict("email" => String(email), "code" => code),
            auth = false
        )
        parsed = _json_body(resp)
        redirect_uri = parsed isa AbstractDict ?
            String(get(parsed, "redirect_uri", "")) : ""
    end

    if startswith(redirect_uri, "/auth/terms_challenge")
        throw(AuthenticationError(
            "Terms and conditions not accepted. Sign in at " *
            "https://$(client.config.domain)/auth/login to accept them."
        ))
    end

    _auth_response_check(resp, "login")
    _store_auth_cookies!(client, resp)
    return nothing
end

"""
    login_with_token(
        refresh_token; retry_sleep_fn = sleep, client = default_client()
    )

Authenticate in memory using a refresh token (`myqos_oat`) and immediately
exchange it for a fresh access token (`myqos_id`) via `POST /auth/tokens/refresh`.
No tokens are written to disk — ideal for HPC jobs and multi-account workflows.
"""
function login_with_token(
            refresh_token::AbstractString;
            retry_sleep_fn      = sleep,
            client::NexusClient = default_client()
        )
    lock(client.lock) do
        client.refresh_token    = String(refresh_token)
        client.access_token     = nothing
        client.in_memory_tokens = true
    end
    url = _build_url(client.config, "/auth/tokens/refresh", nothing)
    headers = Pair{String,String}[
        "X-qnexus-version" => _CLIENT_VERSION,
        "Cookie"           => "myqos_oat=$(refresh_token)"
    ]
    resp = _execute_with_retry(
        client, "POST", url, headers, UInt8[];
        allow_retry = true, retry_sleep_fn = retry_sleep_fn
    )
    _check_sunset("/auth/tokens/refresh", resp)
    if resp.status == 401
        throw(AuthenticationError("Refresh token is invalid or expired."))
    elseif resp.status < 200 || resp.status >= 300
        throw(AuthenticationError(
            "Token refresh failed (HTTP $(resp.status)): $(_format_api_error(_body_text(resp)))"
        ))
    end
    new_id  = _extract_cookie(resp.headers, "myqos_id")
    new_oat = _extract_cookie(resp.headers, "myqos_oat")
    if new_id === nothing || isempty(new_id)
        throw(AuthenticationError(
            "Authorization cookie (`myqos_id`) missing from token refresh " *
            "response."
        ))
    end
    lock(client.lock) do
        client.access_token = new_id
        if new_oat !== nothing && !isempty(new_oat)
            client.refresh_token = new_oat
        end
    end
    return nothing
end

"""
    logout(; client = default_client())

Clear in-memory authentication cookies and remove stored token files (when
`store_tokens = true` and the session was not started via
[`login_with_token`](@ref)).
"""
function logout(; client::NexusClient = default_client())
    persist = lock(client.lock) do
        p = _should_persist_tokens(client)
        client.access_token     = nothing
        client.refresh_token    = nothing
        client.in_memory_tokens = false
        p
    end
    if persist
        _remove_token(client.config, "access_token")
        _remove_token(client.config, "refresh_token")
    end
    return nothing
end
