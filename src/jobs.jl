# Job submission, polling, lifecycle management, and high-level `execute`

const _TERMINAL_ERROR_STATUS = Set{JobStatusEnum}([
    ERROR, CANCELLED, DEPLETED, TERMINATED
])

const _RESULT_READY_STATUS = Set{String}([
    "CANCELLED", "ERROR", "DEPLETED", "TERMINATED",
    "COMPLETED", "RUNNING", "QUEUED"
])

function _normalize_vec(x, n::Int, label::AbstractString; allow_nothing = true)
    if x === nothing
        allow_nothing || throw(ArgumentError("$label cannot be nothing."))
        return fill(nothing, n)
    elseif x isa AbstractVector
        length(x) == n || throw(ArgumentError(
            "Number of programs ($n) must equal length of $label " *
            "($(length(x)))."
        ))
        return collect(x)
    end
    return fill(x, n)
end

_default_n_qubits(c::SeleneConfig)     = c.n_qubits
_default_n_qubits(c::SelenePlusConfig) = c.n_qubits
_default_n_qubits(c::HeliosConfig)     = c.emulator_config === nothing ?
    nothing : c.emulator_config.n_qubits
_default_n_qubits(::AbstractBackendConfig) = nothing

_default_max_cost(c::HeliosConfig)     = c.max_cost
_default_max_cost(c::QuantinuumConfig) = c.max_cost
_default_max_cost(::AbstractBackendConfig) = nothing

_default_user_group(c::QuantinuumConfig) = c.user_group
_default_user_group(::AbstractBackendConfig) = nothing

function _apply_batch_context(cfg::AbstractBackendConfig)
    active_bid = get_active_batch_id()
    active_bid === nothing && return cfg
    active_mbc = get_active_max_batch_cost()
    if cfg isa HeliosConfig && cfg.batch_id === nothing
        mbc = cfg.max_batch_cost !== nothing ? cfg.max_batch_cost : active_mbc
        return HeliosConfig(
            cfg.system_name, cfg.emulator_config, cfg.max_cost,
            true, active_bid, mbc, cfg.options
        )
    elseif cfg isa QuantinuumConfig && cfg.batch_id === nothing
        mbc = cfg.max_batch_cost !== nothing ? cfg.max_batch_cost : active_mbc
        return QuantinuumConfig(
            cfg.device_name, true, active_bid,
            cfg.max_cost, mbc, cfg.noisy_simulation,
            cfg.compiler_options, cfg.user_group
        )
    end
    return cfg
end

"""
    start_execute_job(
        programs, n_shots, backend_config;
        name, project = nothing, description = "", properties = nothing,
        valid_check = true, language = "AUTO",
        wasm_module = nothing, wasm_module_id = nothing,
        gpu_decoder_config = nothing, gpu_decoder_config_id = nothing,
        user_group = nothing, target_region = nothing,
        max_cost = nothing, n_qubits = nothing,
        compiler_version = nothing, client = default_client()
    ) -> ExecuteJobRef

Submit an execute job to Quantinuum Nexus via `POST /api/jobs/v1beta3` and
return immediately with an [`ExecuteJobRef`](@ref). `programs` may be a single
[`HUGRRef`](@ref) / [`CircuitRef`](@ref) or a vector of them.
"""
function start_execute_job(
            programs, n_shots, backend_config::AbstractBackendConfig;
            name::AbstractString,
            project::Union{ProjectRef,Nothing}              = nothing,
            description::AbstractString                     = "",
            properties::Union{AbstractDict,Nothing}         = nothing,
            valid_check::Bool                               = true,
            language::AbstractString                        = "AUTO",
            wasm_module::Union{WasmModuleRef,Nothing}       = nothing,
            wasm_module_id::Union{UUID,AbstractString,Nothing} = nothing,
            gpu_decoder_config::Union{GPUDecoderConfigRef,Nothing} = nothing,
            gpu_decoder_config_id::Union{UUID,AbstractString,Nothing} = nothing,
            user_group::Union{AbstractString,Nothing}       = nothing,
            target_region::Union{AbstractString,Symbol,Nothing} = nothing,
            max_cost                                        = nothing,
            n_qubits                                        = nothing,
            compiler_version::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::ExecuteJobRef
    proj = _resolve_project(project)
    eff_backend = _apply_batch_context(backend_config)
    prog_list = programs isa AbstractVector ? collect(programs) : [programs]
    n = length(prog_list)
    n > 0 || throw(ArgumentError("`programs` must be non-empty."))

    eff_nq = n_qubits === nothing ?
        _default_n_qubits(eff_backend) : n_qubits
    eff_cost = max_cost === nothing ?
        _default_max_cost(eff_backend) : max_cost
    eff_ug = user_group === nothing ?
        _default_user_group(eff_backend) : String(user_group)
    eff_wasm_id = if wasm_module !== nothing
        string(wasm_module.id)
    elseif wasm_module_id !== nothing
        string(wasm_module_id)
    else
        nothing
    end
    eff_gpu_id = if gpu_decoder_config !== nothing
        string(gpu_decoder_config.id)
    elseif gpu_decoder_config_id !== nothing
        string(gpu_decoder_config_id)
    else
        nothing
    end
    shots_vec = _normalize_vec(n_shots, n, "n_shots"; allow_nothing = true)
    cost_vec  = _normalize_vec(eff_cost, n, "max_cost"; allow_nothing = true)
    nq_vec    = _normalize_vec(eff_nq, n, "n_qubits"; allow_nothing = true)

    items = Dict{String,Any}[]
    for i in 1:n
        p = prog_list[i]
        pid = (p isa HUGRRef || p isa CircuitRef) ? string(p.id) : string(p)
        item = Dict{String,Any}(
            "program_id" => pid,
            "n_shots"    => shots_vec[i]
        )
        if cost_vec[i] !== nothing
            item["max_cost"] = Float64(cost_vec[i])
        end
        if nq_vec[i] !== nothing
            item["n_qubits"] = Int(nq_vec[i])
        end
        push!(items, item)
    end

    attrs = Dict{String,Any}(
        "name"        => String(name),
        "description" => String(description),
        "properties"  => _merge_properties(properties),
        "job_type"    => "execute",
        "definition"  => Dict{String,Any}(
            "job_definition_type"   => "execute_job_definition",
            "backend_config"        => to_dict(eff_backend),
            "user_group"            => eff_ug,
            "target_region"         => _resolve_region(target_region),
            "valid_check"           => valid_check,
            "language"              => String(language),
            "wasm_module_id"        => eff_wasm_id,
            "gpu_decoder_config_id" => eff_gpu_id,
            "compiler_version"      => compiler_version === nothing ? nothing :
                String(compiler_version),
            "items"                 => items
        )
    )

    payload = Dict(
        "data" => Dict(
            "type"          => "job",
            "attributes"    => attrs,
            "relationships" => Dict(
                "project" => Dict(
                    "data" => Dict(
                        "id"   => string(proj.id),
                        "type" => "project"
                    )
                )
            )
        )
    )

    resp = request_json(client, "POST", "/api/jobs/v1beta3"; body = payload)
    if resp.status != 202
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_job_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = proj
    )::ExecuteJobRef
end

"""
    list_jobs(;
        project = nothing, name_like = nothing, name_exact = nothing,
        properties = nothing, status = nothing, job_type = nothing,
        sort = ["-timestamps.created"], page_number = nothing, page_size = 50,
        all_pages = true, scope = nothing, client = default_client()
    ) -> Vector{Union{ExecuteJobRef,CompileJobRef}}

List Nexus jobs matching the given filters (`GET /api/jobs/v1beta3`). Defaults
to newest-first ordering (`sort = ["-timestamps.created"]`).
"""
function list_jobs(;
            project::Union{ProjectRef,Nothing} = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            name_exact::Union{AbstractVector{<:AbstractString},Nothing} = nothing,
            properties::Union{AbstractDict,Nothing} = nothing,
            status::Union{AbstractVector{JobStatusEnum},Nothing} = nothing,
            job_type::Union{AbstractVector{<:AbstractString},Nothing} = nothing,
            sort::Union{AbstractVector{<:AbstractString},Nothing} = [
                "-timestamps.created"
            ],
            page_number::Union{Int,Nothing} = nothing,
            page_size::Int = 50,
            all_pages::Bool = true,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    sc = _resolve_scope(scope)
    proj = project === nothing ? get_active_project() : project
    params = Pair{String,Any}["scope" => sc]
    if sort !== nothing
        push!(params, "sort" => [String(s) for s in sort])
    end
    if proj !== nothing
        push!(params, "filter[project][id]" => string(proj.id))
    end
    if name_like !== nothing
        push!(params, "filter[name_fuzzy]" => String(name_like))
    end
    if name_exact !== nothing
        push!(params, "filter[name_exact]" => [String(n) for n in name_exact])
    end
    if properties !== nothing && !isempty(properties)
        push!(
            params,
            "filter[properties]" => [
                _format_property_filter(String(k), v)
                for (k, v) in properties
            ]
        )
    end
    if status !== nothing
        push!(
            params,
            "filter[status][status]" => [string(s) for s in status]
        )
    end
    if job_type !== nothing
        push!(params, "filter[job_type]" => [String(t) for t in job_type])
    end
    return _paginate_jsonapi(
        client, "/api/jobs/v1beta3", params,
        (item, inc) -> _parse_job_ref(item, inc; fallback_project = proj);
        page_number = page_number,
        page_size   = page_size,
        all_pages   = all_pages,
        result_type = Union{ExecuteJobRef,CompileJobRef}
    )
end

"""
    get_job(;
        id = nothing, name = nothing, name_like = nothing, project = nothing,
        scope = nothing, client = default_client()
    )

Fetch a single job reference by UUID `id` or unique filter match.
"""
function get_job(;
            id::Union{UUID,AbstractString,Nothing}   = nothing,
            name::Union{AbstractString,Nothing}      = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            project::Union{ProjectRef,Nothing}       = nothing,
            scope::Union{AbstractString,Nothing}     = nothing,
            client::NexusClient = default_client()
        )
    sc = _resolve_scope(scope)
    if id !== nothing
        resp = request_json(
            client, "GET", "/api/jobs/v1beta3/$(_esc_seg(id))";
            query = Dict("scope" => sc)
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        return _parse_job_ref(
            parsed["data"], get(parsed, "included", nothing);
            fallback_project = project
        )
    end
    exact = name === nothing ? nothing : String[String(name)]
    matches = list_jobs(;
        project    = project,
        name_like  = name_like,
        name_exact = exact,
        scope      = sc,
        client     = client
    )
    if isempty(matches)
        throw(ZeroMatches())
    elseif length(matches) > 1
        throw(MultipleMatches("Expected 1 job, matched $(length(matches))."))
    end
    return matches[1]
end

"""
    job_status(job; scope = nothing, client = default_client()) -> JobStatus

Fetch the current [`JobStatus`](@ref) for `job` via
`GET /api/jobs/v1beta3/{id}/attributes/status`.
"""
function job_status(
            job;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::JobStatus
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET",
        "/api/jobs/v1beta3/$(_esc_seg(job.id))/attributes/status";
        query = Dict("scope" => sc)
    )
    if resp.status != 200
        throw(ResourceFetchFailed(_body_text(resp), resp.status))
    end
    return _parse_job_status(_json_body(resp))
end

function _ws_close_safe(ws; immediate::Bool = false)
    ws === nothing && return nothing
    try
        if ws isa HTTP.WebSockets.WebSocket
            if !HTTP.WebSockets.isclosed(ws)
                if _USE_HTTP_V2_TIMEOUTS
                    if immediate
                        close(ws, HTTP.WebSockets.CloseFrameBody(1006, ""))
                    else
                        @async try
                            close(
                                ws, HTTP.WebSockets.CloseFrameBody(1000, "")
                            )
                        catch
                        end
                    end
                else
                    close(ws)
                end
            end
        else
            close(ws)
        end
    catch
    end
    return nothing
end

function _ws_ping_safe(ws)
    try
        if ws isa HTTP.WebSockets.WebSocket && !HTTP.WebSockets.isclosed(ws)
            HTTP.WebSockets.ping(ws)
        end
    catch
    end
    return nothing
end

_ws_status_path(job) =
    "/api/jobs/v1beta3/$(_esc_seg(job.id))/attributes/status/ws"

function _decode_ws_frame(raw)
    text = if raw isa AbstractString
        String(raw)
    elseif raw isa AbstractVector{UInt8}
        String(copy(raw))
    else
        return nothing
    end
    stripped = strip(text)
    isempty(stripped) && return nothing
    parsed = JSON.parse(stripped)
    if parsed isa AbstractDict && haskey(parsed, "status")
        return _parse_job_status(parsed)
    end
    return nothing
end

function _is_wait_finished(st::JobStatus, wait_for_status::JobStatusEnum)::Bool
    return !(st.status in WAITING_STATUS) || st.status == wait_for_status
end

function _check_terminal_status(
            job, st::JobStatus, wait_for_status::JobStatusEnum
        )::JobStatus
    if st.status in _TERMINAL_ERROR_STATUS && st.status != wait_for_status
        detail = st.error_detail === nothing ? st.message : st.error_detail
        throw(JobError(
            "Job $(job.id) finished with status $(st.status): $detail",
            st
        ))
    end
    return st
end

function _ws_listen_statuses(
            on_frame::Function, job;
            deadline::Union{Float64,Nothing}              = nothing,
            ping_interval::Union{Float64,Nothing}         = 30.0,
            scope::Union{AbstractString,Nothing}          = nothing,
            client::NexusClient                           = default_client(),
            ws_ref::Union{Base.RefValue{Any},Nothing}     = nothing,
            stop_flag::Union{Threads.Atomic{Bool},Nothing} = nothing
        )::Symbol
    if stop_flag !== nothing && stop_flag[]
        return :closed
    end
    if deadline !== nothing && time() >= deadline
        return :timeout
    end
    sc = _resolve_scope(scope)
    timed_out = Ref(false)
    done = Ref(false)
    open_ws(client, _ws_status_path(job); query = Dict("scope" => sc)) do ws
        ws_ref !== nothing && (ws_ref[] = ws)
        deadline_timer = nothing
        ping_timer = nothing
        try
            if stop_flag !== nothing && stop_flag[]
                _ws_close_safe(ws; immediate = true)
                return nothing
            end
            if deadline !== nothing
                remaining = max(0.0, deadline - time())
                deadline_timer = Timer(remaining) do _
                    timed_out[] = true
                    _ws_close_safe(ws; immediate = true)
                end
            end
            if ping_interval !== nothing && ws isa HTTP.WebSockets.WebSocket
                ping_timer = Timer(ping_interval; interval = ping_interval) do _
                    _ws_ping_safe(ws)
                end
            end
            for raw in ws
                if stop_flag !== nothing && stop_flag[]
                    _ws_close_safe(ws; immediate = true)
                    break
                end
                st = _decode_ws_frame(raw)
                st === nothing && continue
                keep_going = on_frame(st)::Bool
                if !keep_going
                    done[] = true
                    if !(ws isa HTTP.WebSockets.WebSocket &&
                         _USE_HTTP_V2_TIMEOUTS)
                        _ws_close_safe(ws)
                    end
                    break
                end
            end
        finally
            ping_timer !== nothing && close(ping_timer)
            deadline_timer !== nothing && close(deadline_timer)
            ws_ref !== nothing && (ws_ref[] = nothing)
        end
        return nothing
    end
    return done[] ? :done : (timed_out[] ? :timeout : :closed)
end

function _wait_for_polling(
            job, ps::PollingStrategy;
            wait_for_status::JobStatusEnum       = COMPLETED,
            t0::Float64                          = time(),
            eff_timeout::Union{Float64,Nothing}  = nothing,
            on_status                            = nothing,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient                  = default_client()
        )::JobStatus
    interval = ps.initial_interval
    while true
        st = job_status(job; scope = scope, client = client)
        on_status !== nothing && on_status(st)
        if _is_wait_finished(st, wait_for_status)
            return _check_terminal_status(job, st, wait_for_status)
        end

        if eff_timeout !== nothing && (time() - t0) >= eff_timeout
            throw(JobTimeoutError(
                "Timed out waiting for job $(job.id) after $(eff_timeout)s " *
                "(last status: $(st.status))."
            ))
        end

        max_iv = st.status == QUEUED ?
            ps.max_interval_queued : ps.max_interval_running
        wait_s = min(interval, max_iv)
        if eff_timeout !== nothing
            remaining = eff_timeout - (time() - t0)
            wait_s = min(wait_s, max(0.0, remaining))
        end
        ps.sleep_fn(wait_s)
        interval = min(interval * ps.backoff_factor, max_iv)
    end
end

"""
    wait_for(
        job;
        wait_for_status = COMPLETED, timeout = nothing,
        strategy = nothing, on_status = nothing,
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep, scope = nothing, client = default_client()
    ) -> JobStatus

Wait for `job` to reach `wait_for_status` or a terminal state. Defaults to
[`HybridStrategy`](@ref) (instant WebSocket push notifications with seamless
fallback to exponential-backoff polling). Pass `on_status` to observe each
[`JobStatus`](@ref) update as it arrives. Throws [`JobError`](@ref) on
unexpected terminal failure states and [`JobTimeoutError`](@ref) if `timeout`
seconds elapse.
"""
function wait_for(
            job;
            wait_for_status::JobStatusEnum                = COMPLETED,
            timeout::Union{Real,Nothing}                  = nothing,
            strategy::Union{AbstractWaitStrategy,Nothing} = nothing,
            on_status                                     = nothing,
            initial_interval::Real                        = 1.0,
            backoff_factor::Real                          = 1.5,
            max_interval_queued::Real                     = 30.0,
            max_interval_running::Real                    = 10.0,
            sleep_fn                                      = sleep,
            scope::Union{AbstractString,Nothing}          = nothing,
            client::NexusClient = default_client()
        )::JobStatus
    eff_timeout = timeout === nothing ?
        client.config.default_job_timeout : Float64(timeout)
    eff_strategy = strategy === nothing ? HybridStrategy(;
        initial_interval     = initial_interval,
        backoff_factor       = backoff_factor,
        max_interval_queued  = max_interval_queued,
        max_interval_running = max_interval_running,
        sleep_fn             = sleep_fn
    ) : strategy
    t0 = time()

    if eff_strategy isa PollingStrategy
        return _wait_for_polling(
            job, eff_strategy;
            wait_for_status = wait_for_status,
            t0              = t0,
            eff_timeout     = eff_timeout,
            on_status       = on_status,
            scope           = scope,
            client          = client
        )
    elseif eff_strategy isa WebsocketStrategy
        client.ws_transport === nothing && throw(ArgumentError(
            "WebsocketStrategy requires a NexusClient with `ws_transport` " *
            "configured."
        ))
        last_st = Ref{Union{JobStatus,Nothing}}(nothing)
        deadline = eff_timeout === nothing ? nothing : t0 + eff_timeout
        outcome = _ws_listen_statuses(
            job;
            deadline      = deadline,
            ping_interval = eff_strategy.ping_interval,
            scope         = scope,
            client        = client
        ) do st
            last_st[] = st
            on_status !== nothing && on_status(st)
            return !_is_wait_finished(st, wait_for_status)
        end
        if outcome == :done
            return _check_terminal_status(job, last_st[]::JobStatus, wait_for_status)
        elseif outcome == :timeout
            throw(JobTimeoutError(
                "Timed out waiting for job $(job.id) after $(eff_timeout)s" *
                (last_st[] === nothing ? "." :
                    " (last status: $(last_st[].status)).")
            ))
        end
        st = job_status(job; scope = scope, client = client)
        on_status !== nothing && on_status(st)
        if _is_wait_finished(st, wait_for_status)
            return _check_terminal_status(job, st, wait_for_status)
        end
        throw(ResourceFetchFailed(
            "WebSocket closed before job $(job.id) completed " *
            "(last status: $(st.status))."
        ))
    else
        hs = eff_strategy::HybridStrategy
        if client.ws_transport !== nothing
            last_st = Ref{Union{JobStatus,Nothing}}(nothing)
            ws_deadline = eff_timeout === nothing ?
                (t0 + hs.websocket_timeout) :
                min(t0 + eff_timeout, t0 + hs.websocket_timeout)
            outcome = try
                _ws_listen_statuses(
                    job;
                    deadline      = ws_deadline,
                    ping_interval = hs.ping_interval,
                    scope         = scope,
                    client        = client
                ) do st
                    last_st[] = st
                    on_status !== nothing && on_status(st)
                    return !_is_wait_finished(st, wait_for_status)
                end
            catch err
                if err isa AuthenticationError || err isa JobError
                    rethrow()
                end
                @debug(
                    "WebSocket wait failed; falling back to polling.",
                    job_id = job.id, exception = err
                )
                :error
            end
            if outcome == :done
                return _check_terminal_status(
                    job, last_st[]::JobStatus, wait_for_status
                )
            end
            if eff_timeout !== nothing && (time() - t0) >= eff_timeout
                st = job_status(job; scope = scope, client = client)
                on_status !== nothing && on_status(st)
                if _is_wait_finished(st, wait_for_status)
                    return _check_terminal_status(job, st, wait_for_status)
                end
                throw(JobTimeoutError(
                    "Timed out waiting for job $(job.id) after " *
                    "$(eff_timeout)s (last status: $(st.status))."
                ))
            end
        end
        return _wait_for_polling(
            job, hs.polling;
            wait_for_status = wait_for_status,
            t0              = t0,
            eff_timeout     = eff_timeout,
            on_status       = on_status,
            scope           = scope,
            client          = client
        )
    end
end

"""
    watch_job(
        job;
        wait_for_status = COMPLETED, timeout = nothing,
        strategy = nothing, raise_on_error = false,
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep, scope = nothing, client = default_client()
    ) -> Channel{JobStatus}

Return a `Channel{JobStatus}` streaming live status updates for `job` using
[`wait_for`](@ref) (defaulting to [`HybridStrategy`](@ref)). When
`raise_on_error = false` (default), terminal error states are yielded on the
channel and the channel closes cleanly; set `raise_on_error = true` to raise
[`JobError`](@ref) on failure.
"""
function watch_job(
            job;
            wait_for_status::JobStatusEnum                = COMPLETED,
            timeout::Union{Real,Nothing}                  = nothing,
            strategy::Union{AbstractWaitStrategy,Nothing} = nothing,
            raise_on_error::Bool                          = false,
            initial_interval::Real                        = 1.0,
            backoff_factor::Real                          = 1.5,
            max_interval_queued::Real                     = 30.0,
            max_interval_running::Real                    = 10.0,
            sleep_fn                                      = sleep,
            scope::Union{AbstractString,Nothing}          = nothing,
            client::NexusClient                           = default_client()
        )::Channel{JobStatus}
    return Channel{JobStatus}(32) do ch
        try
            wait_for(
                job;
                wait_for_status      = wait_for_status,
                timeout              = timeout,
                strategy             = strategy,
                on_status            = st -> put!(ch, st),
                initial_interval     = initial_interval,
                backoff_factor       = backoff_factor,
                max_interval_queued  = max_interval_queued,
                max_interval_running = max_interval_running,
                sleep_fn             = sleep_fn,
                scope                = scope,
                client               = client
            )
        catch err
            if err isa JobError && !raise_on_error
                return nothing
            end
            rethrow()
        end
    end
end

"""
    cancel_job(job; scope = nothing, client = default_client())

Request cancellation of `job` via `POST /api/jobs/v1beta3/{id}/rpc/cancel`.
"""
function cancel_job(
            job;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "POST", "/api/jobs/v1beta3/$(_esc_seg(job.id))/rpc/cancel";
        query = Dict("scope" => sc), body = Dict{String,Any}()
    )
    if resp.status != 202
        throw(ResourceUpdateFailed(_body_text(resp), resp.status))
    end
    return nothing
end

"""
    retry_job(
        job;
        retry_status = nothing, remote_retry_strategy = "FULL_RESTART",
        user_group = nothing, client = default_client()
    )

Retry `job` via `POST /api/jobs/v1beta3/{id}/rpc/retry`.
"""
function retry_job(
            job;
            retry_status::Union{AbstractVector{JobStatusEnum},Nothing} = nothing,
            remote_retry_strategy::AbstractString = "FULL_RESTART",
            user_group::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    body = Dict{String,Any}(
        "remote_retry_strategy" => String(remote_retry_strategy)
    )
    if user_group !== nothing
        body["user_group"] = String(user_group)
    end
    if retry_status !== nothing
        body["retry_status"] = [string(s) for s in retry_status]
    end
    resp = request_json(
        client, "POST", "/api/jobs/v1beta3/$(_esc_seg(job.id))/rpc/retry";
        body = body
    )
    if resp.status != 202
        throw(ResourceUpdateFailed(_body_text(resp), resp.status))
    end
    return nothing
end

"""
    delete_job(job; scope = nothing, client = default_client())

Delete `job` via `DELETE /api/jobs/v1beta3/{id}`.
"""
function delete_job(
            job;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "DELETE", "/api/jobs/v1beta3/$(_esc_seg(job.id))";
        query = Dict("scope" => sc)
    )
    if resp.status != 204
        throw(ResourceDeleteFailed(_body_text(resp), resp.status))
    end
    return nothing
end

function _parse_execute_job_items(
            data::AbstractDict, job::ExecuteJobRef;
            allow_incomplete::Bool = false
        )
    attrs = data["attributes"]
    st = _parse_job_status(attrs["status"])

    prog_types = Dict{String,String}()
    rels = get(data, "relationships", nothing)
    if rels isa AbstractDict && haskey(rels, "programs")
        for p in get(rels["programs"], "data", Any[])
            prog_types[String(p["id"])] = String(p["type"])
        end
    end

    out = Union{ExecutionResultRef,IncompleteJobItemRef}[]
    for item in attrs["definition"]["items"]
        ist = _parse_job_status(item["status"])
        rtype = get(item, "result_type", nothing)
        ext_id = get(item, "external_handle", nothing)
        int_id = get(item, "item_id", nothing)
        if String(item["status"]["status"]) in _RESULT_READY_STATUS &&
           rtype !== nothing && haskey(item, "result_id")
            push!(
                out,
                ExecutionResultRef(
                    UUID(String(item["result_id"])),
                    ext_id === nothing ? nothing : String(ext_id),
                    int_id === nothing ? nothing : Int(int_id),
                    job.annotations,
                    job.project,
                    String(rtype),
                    ist.cost,
                    ist
                )
            )
        elseif allow_incomplete
            pid = get(item, "program_id", nothing)
            ptype = pid === nothing ? nothing :
                get(prog_types, String(pid), nothing)
            push!(
                out,
                IncompleteJobItemRef(
                    ext_id === nothing ? nothing : String(ext_id),
                    int_id === nothing ? nothing : Int(int_id),
                    job.annotations,
                    job.project,
                    ptype,
                    pid === nothing ? nothing : String(pid),
                    ist.status,
                    ist.message,
                    ist
                )
            )
        end
    end
    return (st, out)
end

function _fetch_execute_job_snapshot(
            job::ExecuteJobRef;
            allow_incomplete::Bool               = false,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient                  = default_client()
        )
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/jobs/v1beta3/$(_esc_seg(job.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    return _parse_execute_job_items(
        parsed["data"], job; allow_incomplete = allow_incomplete
    )
end

"""
    job_results(
        job::ExecuteJobRef;
        allow_incomplete = false, scope = nothing, client = default_client()
    ) -> Vector{Union{ExecutionResultRef,IncompleteJobItemRef}}
    job_results(
        job::CompileJobRef;
        allow_incomplete = false, scope = nothing, client = default_client()
    ) -> Vector{Union{CompilationResultRef,IncompleteJobItemRef}}

Retrieve item result references for an [`ExecuteJobRef`](@ref) or
[`CompileJobRef`](@ref).
"""
function job_results(
            job::ExecuteJobRef;
            allow_incomplete::Bool = false,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    st, items = _fetch_execute_job_snapshot(
        job; allow_incomplete = allow_incomplete, scope = scope, client = client
    )
    if st.status != COMPLETED && !allow_incomplete
        throw(ResourceFetchFailed("Job status: $(st.status)"))
    end
    return items
end

function job_results(
            job::CompileJobRef;
            allow_incomplete::Bool = false,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/jobs/v1beta3/$(_esc_seg(job.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    data = parsed["data"]
    attrs = data["attributes"]
    st_str = String(attrs["status"]["status"])
    if st_str != "COMPLETED" && !allow_incomplete
        throw(ResourceFetchFailed("Job status: $st_str"))
    end

    prog_types = Dict{String,String}()
    rels = get(data, "relationships", nothing)
    if rels isa AbstractDict && haskey(rels, "programs")
        for p in get(rels["programs"], "data", Any[])
            prog_types[String(p["id"])] = String(p["type"])
        end
    end

    out = Union{CompilationResultRef,IncompleteJobItemRef}[]
    for item in attrs["definition"]["items"]
        ist = _parse_job_status(item["status"])
        ext_id = get(item, "external_handle", nothing)
        int_id = get(item, "item_id", nothing)
        pid_raw = get(item, "program_id", nothing)
        rid_raw = get(item, "compilation_id", get(item, "result_id", nothing))
        cid_raw = get(
            item, "compiled_circuit_id",
            get(item, "output_circuit_id", nothing)
        )
        if String(item["status"]["status"]) in _RESULT_READY_STATUS &&
           rid_raw !== nothing
            pid = pid_raw === nothing ? nothing : UUID(String(pid_raw))
            cid = cid_raw === nothing ? nothing : UUID(String(cid_raw))
            push!(
                out,
                CompilationResultRef(
                    UUID(String(rid_raw)), pid, cid,
                    job.annotations, job.project, ist
                )
            )
        elseif allow_incomplete
            ptype = pid_raw === nothing ? nothing :
                get(prog_types, String(pid_raw), nothing)
            push!(
                out,
                IncompleteJobItemRef(
                    ext_id === nothing ? nothing : String(ext_id),
                    int_id === nothing ? nothing : Int(int_id),
                    job.annotations,
                    job.project,
                    ptype,
                    pid_raw === nothing ? nothing : String(pid_raw),
                    ist.status,
                    ist.message,
                    ist
                )
            )
        end
    end
    return out
end

"""
    get_compilation_output(
        ref::CompilationResultRef;
        scope = nothing, client = default_client()
    ) -> CircuitRef

Resolve the compiled output [`CircuitRef`](@ref) for a
[`CompilationResultRef`](@ref). Uses `ref.compiled_circuit_id` when already
present, or queries `GET /api/compilations/v1beta3/{id}` to resolve the
`compiled_circuit` / `output_circuit` relationship.
"""
function get_compilation_output(
            ref::CompilationResultRef;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::CircuitRef
    if ref.compiled_circuit_id !== nothing
        return get_circuit(
            ; id = ref.compiled_circuit_id, project = ref.project,
            scope = scope, client = client
        )
    end
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/compilations/v1beta3/$(_esc_seg(ref.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    data = parsed["data"]
    included = get(parsed, "included", nothing)
    rels = get(data, "relationships", nothing)
    if rels isa AbstractDict
        for rel_key in ("compiled_circuit", "output_circuit")
            haskey(rels, rel_key) || continue
            cdata = get(rels[rel_key], "data", nothing)
            if cdata isa AbstractDict && haskey(cdata, "id")
                cid = String(cdata["id"])
                inc = _find_included(included, "circuit", cid)
                if inc !== nothing
                    return _parse_circuit_ref(
                        inc, included; fallback_project = ref.project
                    )
                end
                return get_circuit(
                    ; id = cid, project = ref.project,
                    scope = sc, client = client
                )
            end
        end
    end
    attrs = get(data, "attributes", nothing)
    if attrs isa AbstractDict
        for attr_key in ("compiled_circuit_id", "output_circuit_id")
            cid_raw = get(attrs, attr_key, nothing)
            if cid_raw !== nothing
                return get_circuit(
                    ; id = String(cid_raw), project = ref.project,
                    scope = sc, client = client
                )
            end
        end
    end
    throw(ResourceFetchFailed(
        "Compilation $(ref.id) did not contain a compiled/output circuit " *
        "reference."
    ))
end

"""
    job_cost(job; scope = nothing, client = default_client()) -> Float64

Return the total HQC cost reported for `job` (`0.0` if unset).
"""
function job_cost(
            job;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::Float64
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/jobs/v1beta3/$(_esc_seg(job.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    c = get(parsed["data"]["attributes"]["status"], "cost", nothing)
    return c === nothing ? 0.0 : Float64(c)
end

"""
    job_cost_confidence(job; scope = nothing, client = default_client()) -> Vector{Tuple{Float64,Float64}}

Return `(cost, confidence)` tuples for each item in `job` (defaulting to
`(0.0, -1.0)` when unavailable).
"""
function job_cost_confidence(
            job;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::Vector{Tuple{Float64,Float64}}
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/jobs/v1beta3/$(_esc_seg(job.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    items = parsed["data"]["attributes"]["definition"]["items"]
    out = Tuple{Float64,Float64}[]
    for item in items
        st = item["status"]
        c = get(st, "cost", 0.0)
        cf = get(st, "cost_confidence", -1.0)
        push!(
            out,
            (c === nothing ? 0.0 : Float64(c), cf === nothing ? -1.0 : Float64(cf))
        )
    end
    return out
end

function _ensure_uploaded_ref(
            program, name::AbstractString, proj::ProjectRef;
            description::AbstractString = "",
            properties::Union{AbstractDict,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    (program isa HUGRRef || program isa CircuitRef) && return program
    return upload_hugr(
        program;
        name        = name,
        project     = proj,
        description = isempty(description) ? nothing : description,
        properties  = properties,
        client      = client
    )
end

function _ensure_uploaded_circuit_ref(
            circuit, name::AbstractString, proj::ProjectRef;
            description::AbstractString = "",
            properties::Union{AbstractDict,Nothing} = nothing,
            client::NexusClient = default_client()
        )::CircuitRef
    circuit isa CircuitRef && return circuit
    return upload_circuit(
        circuit;
        name        = name,
        project     = proj,
        description = isempty(description) ? nothing : description,
        properties  = properties,
        client      = client
    )
end

"""
    start_compile_job(
        programs, backend_config;
        name, optimisation_level = 2, skip_intermediate_circuits = true,
        project = nothing, description = "", properties = nothing,
        user_group = nothing, target_region = nothing,
        client = default_client()
    ) -> CompileJobRef

Submit a TKET compilation job to Quantinuum Nexus via `POST /api/jobs/v1beta3`
and return immediately with a [`CompileJobRef`](@ref).
"""
function start_compile_job(
            programs, backend_config::AbstractBackendConfig;
            name::AbstractString,
            optimisation_level::Int                         = 2,
            skip_intermediate_circuits::Bool                = true,
            project::Union{ProjectRef,Nothing}              = nothing,
            description::AbstractString                     = "",
            properties::Union{AbstractDict,Nothing}         = nothing,
            user_group::Union{AbstractString,Nothing}       = nothing,
            target_region::Union{AbstractString,Symbol,Nothing} = nothing,
            client::NexusClient = default_client()
        )::CompileJobRef
    optimisation_level in (0, 1, 2, 3) || throw(ArgumentError(
        "optimisation_level must be 0, 1, 2, or 3; got $optimisation_level."
    ))
    proj = _resolve_project(project)
    prog_list = programs isa AbstractVector ? collect(programs) : [programs]
    n = length(prog_list)
    n > 0 || throw(ArgumentError("`programs` must be non-empty."))

    eff_ug = user_group === nothing ?
        _default_user_group(backend_config) : String(user_group)

    items = Dict{String,Any}[]
    for p in prog_list
        pid = (p isa CircuitRef || p isa HUGRRef) ? string(p.id) : string(p)
        push!(items, Dict{String,Any}("program_id" => pid))
    end

    attrs = Dict{String,Any}(
        "name"        => String(name),
        "description" => String(description),
        "properties"  => _merge_properties(properties),
        "job_type"    => "compile",
        "definition"  => Dict{String,Any}(
            "job_definition_type"        => "compile_job_definition",
            "backend_config"             => to_dict(backend_config),
            "optimisation_level"         => optimisation_level,
            "skip_intermediate_circuits" => skip_intermediate_circuits,
            "user_group"                 => eff_ug,
            "target_region"              => _resolve_region(target_region),
            "items"                      => items
        )
    )
    payload = Dict(
        "data" => Dict(
            "type"          => "job",
            "attributes"    => attrs,
            "relationships" => Dict(
                "project" => Dict(
                    "data" => Dict(
                        "id"   => string(proj.id),
                        "type" => "project"
                    )
                )
            )
        )
    )
    resp = request_json(client, "POST", "/api/jobs/v1beta3"; body = payload)
    if resp.status != 202
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_job_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = proj
    )::CompileJobRef
end

"""
    compile_circuit(
        programs, backend_config;
        name, optimisation_level = 2, skip_intermediate_circuits = true,
        project = nothing, timeout = nothing, description = "",
        properties = nothing, user_group = nothing, target_region = nothing,
        strategy = nothing, on_status = nothing,
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep, max_concurrency = 8, scope = nothing,
        client = default_client()
    )

Upload any local TKET circuit(s) (dict, JSON string, or file path), submit a
compile job, wait for completion, and return the compiled [`CircuitRef`](@ref)
(or `Vector{CircuitRef}` for a batch input). Batch uploads and result fetches
run concurrently up to `max_concurrency`.
"""
function compile_circuit(
            programs, backend_config::AbstractBackendConfig;
            name::AbstractString,
            optimisation_level::Int                 = 2,
            skip_intermediate_circuits::Bool        = true,
            project::Union{ProjectRef,Nothing}      = nothing,
            timeout::Union{Real,Nothing}            = nothing,
            description::AbstractString             = "",
            properties::Union{AbstractDict,Nothing} = nothing,
            user_group::Union{AbstractString,Nothing} = nothing,
            target_region::Union{AbstractString,Symbol,Nothing} = nothing,
            strategy::Union{AbstractWaitStrategy,Nothing} = nothing,
            on_status                               = nothing,
            initial_interval::Real                  = 1.0,
            backoff_factor::Real                    = 1.5,
            max_interval_queued::Real               = 30.0,
            max_interval_running::Real              = 10.0,
            sleep_fn                                = sleep,
            max_concurrency::Int                    = 8,
            scope::Union{AbstractString,Nothing}    = nothing,
            client::NexusClient = default_client()
        )
    proj = _resolve_project(project)
    is_batch = programs isa AbstractVector
    raw_list = is_batch ? collect(programs) : [programs]
    raw_refs = _map_concurrent(
        eachindex(raw_list); max_concurrency = max_concurrency
    ) do i
        _ensure_uploaded_circuit_ref(
            raw_list[i],
            is_batch ? "$(name)_$i" : String(name),
            proj;
            description = description,
            properties  = properties,
            client      = client
        )
    end
    refs = CircuitRef[r for r in raw_refs]
    job = start_compile_job(
        refs, backend_config;
        name                       = name,
        optimisation_level         = optimisation_level,
        skip_intermediate_circuits = skip_intermediate_circuits,
        project                    = proj,
        description                = description,
        properties                 = properties,
        user_group                 = user_group,
        target_region              = target_region,
        client                     = client
    )
    wait_for(
        job;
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
    res_refs = job_results(job; allow_incomplete = false, scope = scope, client = client)
    for r in res_refs
        if !(r isa CompilationResultRef)
            throw(ResourceFetchFailed(
                "Compile job item $(r.job_item_integer_id) is incomplete " *
                "(status: $(r.last_status))."
            ))
        end
    end
    raw_compiled = _map_concurrent(
        res_refs; max_concurrency = max_concurrency
    ) do r
        get_compilation_output(r; scope = scope, client = client)
    end
    compiled = CircuitRef[c for c in raw_compiled]
    return is_batch ? compiled : compiled[1]
end

"""
    execute(
        programs, n_shots, backend_config;
        name, project = nothing, timeout = nothing, allow_incomplete = false,
        version = RESULT_DEFAULT, description = "", properties = nothing,
        valid_check = true, language = "AUTO",
        wasm_module = nothing, wasm_module_id = nothing,
        gpu_decoder_config = nothing, gpu_decoder_config_id = nothing,
        compiler_version = nothing, max_cost = nothing, n_qubits = nothing,
        target_region = nothing, user_group = nothing,
        strategy = nothing, on_status = nothing,
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep, max_concurrency = 8, scope = nothing,
        client = default_client()
    )

Upload any local HUGR program(s) (bytes, `.hugr` path, or `Guppy.HUGRPackage`),
submit an execution job, wait for completion, and download the resulting
[`QsysResult`](@ref) (or `Vector{QsysResult}` when `programs` is a vector).
When `allow_incomplete = true`, incomplete items are returned as
[`IncompleteJobItemRef`](@ref) instead of raising an error. Batch uploads and
result downloads run concurrently up to `max_concurrency`.

When `Guppy.jl` is loaded, `QNexusGuppyExt` also adds
`execute(gf::GuppyFunction, args...; n_shots, backend_config, ...)`.
"""
function execute(
            programs, n_shots, backend_config::AbstractBackendConfig;
            name::AbstractString,
            project::Union{ProjectRef,Nothing}      = nothing,
            timeout::Union{Real,Nothing}            = nothing,
            allow_incomplete::Bool                  = false,
            version::Int                            = RESULT_DEFAULT,
            description::AbstractString             = "",
            properties::Union{AbstractDict,Nothing} = nothing,
            valid_check::Bool                       = true,
            language::AbstractString                = "AUTO",
            wasm_module::Union{WasmModuleRef,Nothing} = nothing,
            wasm_module_id::Union{UUID,AbstractString,Nothing} = nothing,
            gpu_decoder_config::Union{GPUDecoderConfigRef,Nothing} = nothing,
            gpu_decoder_config_id::Union{UUID,AbstractString,Nothing} = nothing,
            compiler_version::Union{AbstractString,Nothing} = nothing,
            max_cost                                = nothing,
            n_qubits                                = nothing,
            target_region::Union{AbstractString,Symbol,Nothing} = nothing,
            user_group::Union{AbstractString,Nothing} = nothing,
            strategy::Union{AbstractWaitStrategy,Nothing} = nothing,
            on_status                               = nothing,
            initial_interval::Real                  = 1.0,
            backoff_factor::Real                    = 1.5,
            max_interval_queued::Real               = 30.0,
            max_interval_running::Real              = 10.0,
            sleep_fn                                = sleep,
            max_concurrency::Int                    = 8,
            scope::Union{AbstractString,Nothing}    = nothing,
            client::NexusClient = default_client()
        )
    proj = _resolve_project(project)
    is_batch = programs isa AbstractVector &&
        !(programs isa AbstractVector{UInt8})
    raw_list = is_batch ? collect(programs) : [programs]
    refs = _map_concurrent(
        eachindex(raw_list); max_concurrency = max_concurrency
    ) do i
        _ensure_uploaded_ref(
            raw_list[i],
            is_batch ? "$(name)_$i" : String(name),
            proj;
            description = description,
            properties  = properties,
            client      = client
        )
    end

    job = start_execute_job(
        refs, n_shots, backend_config;
        name                  = name,
        project               = proj,
        description           = description,
        properties            = properties,
        valid_check           = valid_check,
        language              = language,
        wasm_module           = wasm_module,
        wasm_module_id        = wasm_module_id,
        gpu_decoder_config    = gpu_decoder_config,
        gpu_decoder_config_id = gpu_decoder_config_id,
        compiler_version      = compiler_version,
        max_cost              = max_cost,
        n_qubits              = n_qubits,
        target_region         = target_region,
        user_group            = user_group,
        client                = client
    )
    wait_for(
        job;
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
    res_refs = job_results(
        job;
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
    raw_downloaded = _map_concurrent(
        res_refs; max_concurrency = max_concurrency
    ) do r
        if r isa ExecutionResultRef
            return download_result(
                r; version = version, scope = scope, client = client
            )
        end
        return r
    end
    downloaded = allow_incomplete ?
        Union{QsysResult,IncompleteJobItemRef}[x for x in raw_downloaded] :
        QsysResult[x for x in raw_downloaded]
    return is_batch ? downloaded : downloaded[1]
end

"""
    execute_async(programs, n_shots, backend_config; kwargs...) -> Task

Snapshot the calling task's active client and `NexusContext` (project,
properties, scope, region, and batch session) and run [`execute`](@ref) in an
asynchronous Julia `Task`.
"""
function execute_async(
            programs, n_shots, backend_config::AbstractBackendConfig;
            kwargs...
        )::Task
    kw_client   = get(kwargs, :client, nothing)
    snap_client = kw_client !== nothing ? kw_client : default_client()
    snap_ctx    = _copy_context(_current_context())
    return @async begin
        with_client(snap_client) do
            _run_with_context(snap_ctx) do
                return execute(programs, n_shots, backend_config; kwargs...)
            end
        end
    end
end

function _emit_ready_stream_items!(
            ch::Channel{Tuple{Int,QsysResult}}, job::ExecuteJobRef,
            refs, emitted::Set{Int};
            version::Int,
            scope::Union{AbstractString,Nothing},
            client::NexusClient,
            max_concurrency::Int
        )
    ready = Tuple{Int,ExecutionResultRef}[]
    for (idx, r) in enumerate(refs)
        ist = r.last_status_detail
        if ist.status in _TERMINAL_ERROR_STATUS
            detail = ist.error_detail === nothing ?
                ist.message : ist.error_detail
            throw(JobError(
                "Job $(job.id) item $idx finished with status " *
                "$(ist.status): $detail",
                ist
            ))
        end
        if r isa ExecutionResultRef &&
           ist.status == COMPLETED &&
           !(idx in emitted)
            push!(ready, (idx, r))
        end
    end
    isempty(ready) && return nothing
    raw_results = _map_concurrent(
        ready; max_concurrency = max_concurrency
    ) do pair
        download_result(
            pair[2]; version = version, scope = scope, client = client
        )
    end
    for (k, (idx, _)) in enumerate(ready)
        put!(ch, (idx, raw_results[k]::QsysResult))
        push!(emitted, idx)
    end
    return nothing
end

"""
    stream_results(
        job::ExecuteJobRef;
        version = RESULT_DEFAULT, timeout = nothing, strategy = nothing,
        initial_interval = 1.0, backoff_factor = 1.5,
        max_interval_queued = 30.0, max_interval_running = 10.0,
        sleep_fn = sleep, max_concurrency = 8, scope = nothing,
        client = default_client()
    ) -> Channel{Tuple{Int,QsysResult}}

Stream `(item_index, QsysResult)` pairs over a `Channel` as each item in a
multi-item [`ExecuteJobRef`](@ref) reaches `COMPLETED`. Defaults to
[`HybridStrategy`](@ref), using WebSocket push frames to wake snapshot fetches
immediately when available and falling back to polling otherwise. Newly
completed items in each snapshot download concurrently up to `max_concurrency`.
Closes cleanly when the job reaches `COMPLETED`, or fails the channel with
[`JobError`](@ref) / [`JobTimeoutError`](@ref) if an item or job fails or
times out.
"""
function stream_results(
            job::ExecuteJobRef;
            version::Int                                  = RESULT_DEFAULT,
            timeout::Union{Real,Nothing}                  = nothing,
            strategy::Union{AbstractWaitStrategy,Nothing} = nothing,
            initial_interval::Real                        = 1.0,
            backoff_factor::Real                          = 1.5,
            max_interval_queued::Real                     = 30.0,
            max_interval_running::Real                    = 10.0,
            sleep_fn                                      = sleep,
            max_concurrency::Int                          = 8,
            scope::Union{AbstractString,Nothing}          = nothing,
            client::NexusClient = default_client()
        )::Channel{Tuple{Int,QsysResult}}
    max_concurrency >= 1 || throw(ArgumentError(
        "max_concurrency must be >= 1, got $max_concurrency."
    ))
    eff_timeout = timeout === nothing ?
        client.config.default_job_timeout : Float64(timeout)
    eff_strategy = strategy === nothing ? HybridStrategy(;
        initial_interval     = initial_interval,
        backoff_factor       = backoff_factor,
        max_interval_queued  = max_interval_queued,
        max_interval_running = max_interval_running,
        sleep_fn             = sleep_fn
    ) : strategy
    ps = if eff_strategy isa PollingStrategy
        eff_strategy
    elseif eff_strategy isa HybridStrategy
        eff_strategy.polling
    else
        PollingStrategy(;
            initial_interval     = initial_interval,
            backoff_factor       = backoff_factor,
            max_interval_queued  = max_interval_queued,
            max_interval_running = max_interval_running,
            sleep_fn             = sleep_fn
        )
    end
    use_ws = !(eff_strategy isa PollingStrategy) &&
        client.ws_transport !== nothing

    return Channel{Tuple{Int,QsysResult}}() do ch
        t0 = time()
        interval = ps.initial_interval
        emitted = Set{Int}()
        ws_active = use_ws
        wakeup = use_ws ? Channel{Symbol}(16) : nothing
        ws_ref = Ref{Any}(nothing)
        stop_ws = Threads.Atomic{Bool}(false)
        ws_task = nothing
        if use_ws
            ws_deadline = if eff_strategy isa WebsocketStrategy
                eff_timeout === nothing ? nothing : t0 + eff_timeout
            else
                hs = eff_strategy::HybridStrategy
                eff_timeout === nothing ?
                    (t0 + hs.websocket_timeout) :
                    min(t0 + eff_timeout, t0 + hs.websocket_timeout)
            end
            ws_ping = eff_strategy isa WebsocketStrategy ?
                eff_strategy.ping_interval :
                (eff_strategy::HybridStrategy).ping_interval
            wk = wakeup::Channel{Symbol}
            ws_task = @async begin
                try
                    _ws_listen_statuses(
                        job;
                        deadline      = ws_deadline,
                        ping_interval = ws_ping,
                        scope         = scope,
                        client        = client,
                        ws_ref        = ws_ref,
                        stop_flag     = stop_ws
                    ) do _st
                        if isopen(wk) && Base.n_avail(wk) == 0
                            try
                                put!(wk, :event)
                            catch
                            end
                        end
                        return !stop_ws[]
                    end
                catch err
                    if err isa AuthenticationError && isopen(wk)
                        try
                            close(wk, err)
                        catch
                        end
                        return nothing
                    end
                    @debug(
                        "WebSocket wakeup stream ended; falling back.",
                        job_id = job.id, exception = err
                    )
                finally
                    if isopen(wk)
                        try
                            put!(wk, :closed)
                        catch
                        end
                    end
                end
                return nothing
            end
        end

        try
            while true
                st, refs = _fetch_execute_job_snapshot(
                    job; allow_incomplete = true,
                    scope = scope, client = client
                )
                _emit_ready_stream_items!(
                    ch, job, refs, emitted;
                    version         = version,
                    scope           = scope,
                    client          = client,
                    max_concurrency = max_concurrency
                )

                if !(st.status in WAITING_STATUS)
                    if st.status in _TERMINAL_ERROR_STATUS
                        detail = st.error_detail === nothing ?
                            st.message : st.error_detail
                        throw(JobError(
                            "Job $(job.id) finished with status " *
                            "$(st.status): $detail",
                            st
                        ))
                    end
                    break
                end

                if eff_timeout !== nothing && (time() - t0) >= eff_timeout
                    throw(JobTimeoutError(
                        "Timed out streaming job $(job.id) after " *
                        "$(eff_timeout)s (last status: $(st.status))."
                    ))
                end

                max_iv = st.status == QUEUED ?
                    ps.max_interval_queued : ps.max_interval_running
                wait_s = min(interval, max_iv)
                if eff_timeout !== nothing
                    remaining = eff_timeout - (time() - t0)
                    wait_s = min(wait_s, max(0.0, remaining))
                end

                if ws_active
                    wk = wakeup::Channel{Symbol}
                    timer = Timer(wait_s) do _
                        if isopen(wk) && Base.n_avail(wk) == 0
                            try
                                put!(wk, :timer)
                            catch
                            end
                        end
                    end
                    sig = try
                        take!(wk)
                    finally
                        close(timer)
                    end
                    while isready(wk)
                        extra = take!(wk)
                        if extra == :closed
                            sig = :closed
                        end
                    end
                    if sig == :closed
                        ws_active = false
                        if eff_strategy isa WebsocketStrategy
                            st2, refs2 = _fetch_execute_job_snapshot(
                                job; allow_incomplete = true,
                                scope = scope, client = client
                            )
                            _emit_ready_stream_items!(
                                ch, job, refs2, emitted;
                                version         = version,
                                scope           = scope,
                                client          = client,
                                max_concurrency = max_concurrency
                            )
                            if !(st2.status in WAITING_STATUS)
                                if st2.status in _TERMINAL_ERROR_STATUS
                                    detail = st2.error_detail === nothing ?
                                        st2.message : st2.error_detail
                                    throw(JobError(
                                        "Job $(job.id) finished with status " *
                                        "$(st2.status): $detail",
                                        st2
                                    ))
                                end
                                break
                            end
                            throw(ResourceFetchFailed(
                                "WebSocket closed before job $(job.id) " *
                                "completed (last status: $(st2.status))."
                            ))
                        end
                    end
                else
                    ps.sleep_fn(wait_s)
                end
                interval = min(interval * ps.backoff_factor, max_iv)
            end
        finally
            stop_ws[] = true
            wakeup !== nothing && close(wakeup)
            _ws_close_safe(ws_ref[]; immediate = true)
            ws_task !== nothing && yield()
        end
    end
end
