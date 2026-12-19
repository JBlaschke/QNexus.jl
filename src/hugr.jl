# HUGR program upload, listing, download, update, and cost estimation

"""8-byte magic prefix identifying a Quantinuum HUGR envelope."""
const HUGR_MAGIC = b"HUGRiHJv"

"""
    to_hugr_bytes(x) -> Vector{UInt8}

Convert a HUGR representation to raw envelope bytes. Built-in methods accept:
- `AbstractVector{UInt8}`: returned as a `Vector{UInt8}`
- `AbstractString`: treated as raw envelope bytes if starting with
  `"HUGRiHJv"`, or read from disk if `isfile(x)`

When `Guppy.jl` is loaded, the `QNexusGuppyExt` extension adds methods for
`Guppy.HUGRPackage` and `Guppy.GuppyFunction`.
"""
function to_hugr_bytes(x::AbstractVector{UInt8})::Vector{UInt8}
    return Vector{UInt8}(x)
end

function to_hugr_bytes(x::AbstractString)::Vector{UInt8}
    if startswith(x, "HUGRiHJv")
        return Vector{UInt8}(codeunits(x))
    elseif isfile(x)
        return read(x)
    end
    throw(ArgumentError(
        "Expected HUGR envelope bytes/string starting with \"HUGRiHJv\" or " *
        "an existing `.hugr` file path; got $(repr(x))."
    ))
end

function _validate_hugr_magic(bytes::Vector{UInt8})
    if length(bytes) < length(HUGR_MAGIC) ||
       bytes[1:length(HUGR_MAGIC)] != HUGR_MAGIC
        throw(ArgumentError(
            "Invalid HUGR envelope: missing magic header \"HUGRiHJv\"."
        ))
    end
    return bytes
end

function _merge_ref_properties(
            existing::AbstractDict, extra::Union{AbstractDict,Nothing}
        )::Dict{String,Any}
    merged = _to_string_dict(existing)
    for (k, v) in _merge_properties(extra)
        merged[k] = v
    end
    return merged
end

"""
    upload_hugr(
        program;
        name, project = nothing, description = nothing, properties = nothing,
        validate_magic = true, client = default_client()
    ) -> HUGRRef

Upload a HUGR envelope (bytes, magic-prefixed string, `.hugr` file path, or a
`Guppy.HUGRPackage` / `Guppy.GuppyFunction` when `Guppy` is loaded) to Nexus
via `POST /api/hugr/v1beta2`.
"""
function upload_hugr(
            program;
            name::AbstractString,
            project::Union{ProjectRef,Nothing}         = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            validate_magic::Bool                       = true,
            client::NexusClient = default_client()
        )::HUGRRef
    proj = _resolve_project(project)
    raw_bytes = to_hugr_bytes(program)
    validate_magic && _validate_hugr_magic(raw_bytes)

    attrs = Dict{String,Any}(
        "name"       => String(name),
        "contents"   => base64encode(raw_bytes),
        "properties" => _merge_properties(properties)
    )
    if description !== nothing
        attrs["description"] = String(description)
    end
    payload = Dict(
        "data" => Dict(
            "type"          => "hugr",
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
    resp = request_json(client, "POST", "/api/hugr/v1beta2"; body = payload)
    if resp.status != 201
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_hugr_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = proj
    )
end

"""
    list_hugrs(;
        project = nothing, name_like = nothing, name_exact = nothing,
        properties = nothing, sort = ["-timestamps.created"],
        page_number = nothing, page_size = 50, all_pages = true,
        scope = nothing, client = default_client()
    ) -> Vector{HUGRRef}

List HUGR programs in Nexus matching the given filters (`GET /api/hugr/v1beta`).
Defaults to newest-first ordering (`sort = ["-timestamps.created"]`).
"""
function list_hugrs(;
            project::Union{ProjectRef,Nothing} = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            name_exact::Union{AbstractVector{<:AbstractString},Nothing} = nothing,
            properties::Union{AbstractDict,Nothing} = nothing,
            sort::Union{AbstractVector{<:AbstractString},Nothing} = [
                "-timestamps.created"
            ],
            page_number::Union{Int,Nothing} = nothing,
            page_size::Int = 50,
            all_pages::Bool = true,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::Vector{HUGRRef}
    sc = _resolve_scope(scope)
    proj = project === nothing ? get_active_project() : project
    results = HUGRRef[]
    page = page_number === nothing ? 0 : page_number
    while true
        params = Pair{String,Any}[
            "scope"        => sc,
            "page[number]" => page,
            "page[size]"   => page_size
        ]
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
        resp = request_json(client, "GET", "/api/hugr/v1beta"; query = params)
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        items = get(parsed, "data", Any[])
        inc = get(parsed, "included", nothing)
        for item in items
            push!(results, _parse_hugr_ref(item, inc; fallback_project = proj))
        end
        if page_number !== nothing || !all_pages
            break
        end
        links = get(parsed, "links", nothing)
        has_next = links isa AbstractDict &&
            get(links, "next", nothing) !== nothing
        if (!has_next && length(items) < page_size) || isempty(items)
            break
        end
        page += 1
    end
    return results
end

"""
    get_hugr(;
        id = nothing, name = nothing, name_like = nothing, project = nothing,
        scope = nothing, client = default_client()
    ) -> HUGRRef

Fetch a single [`HUGRRef`](@ref) by UUID `id` or unique filter match.
"""
function get_hugr(;
            id::Union{UUID,AbstractString,Nothing}   = nothing,
            name::Union{AbstractString,Nothing}      = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            project::Union{ProjectRef,Nothing}       = nothing,
            scope::Union{AbstractString,Nothing}     = nothing,
            client::NexusClient = default_client()
        )::HUGRRef
    sc = _resolve_scope(scope)
    if id !== nothing
        resp = request_json(
            client, "GET", "/api/hugr/v1beta/$(_esc_seg(id))";
            query = Dict("scope" => sc)
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        return _parse_hugr_ref(
            parsed["data"], get(parsed, "included", nothing);
            fallback_project = project
        )
    end
    exact = name === nothing ? nothing : String[String(name)]
    matches = list_hugrs(;
        project    = project,
        name_like  = name_like,
        name_exact = exact,
        scope      = sc,
        client     = client
    )
    if isempty(matches)
        throw(ZeroMatches())
    elseif length(matches) > 1
        throw(MultipleMatches(
            "Expected 1 HUGR program, matched $(length(matches))."
        ))
    end
    return matches[1]
end

"""
    download_hugr_bytes(ref::HUGRRef; scope = nothing, client = default_client()) -> Vector{UInt8}

Download and Base64-decode the HUGR envelope bytes referenced by `ref`
(`GET /api/hugr/v1beta/{id}`).
"""
function download_hugr_bytes(
            ref::HUGRRef;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::Vector{UInt8}
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/hugr/v1beta/$(_esc_seg(ref.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    contents = String(parsed["data"]["attributes"]["contents"])
    return base64decode(contents)
end

"""
    update_hugr(
        ref::HUGRRef;
        name = nothing, description = nothing, properties = nothing,
        client = default_client()
    ) -> HUGRRef

Update annotations on an existing [`HUGRRef`](@ref) via
`PATCH /api/hugr/v1beta/{id}`. Existing properties on `ref` are preserved and
merged with task-local and explicitly passed `properties`.
"""
function update_hugr(
            ref::HUGRRef;
            name::Union{AbstractString,Nothing}        = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            client::NexusClient = default_client()
        )::HUGRRef
    attrs = Dict{String,Any}(
        "properties" => _merge_ref_properties(
            ref.annotations.properties, properties
        )
    )
    if name !== nothing
        attrs["name"] = String(name)
    end
    if description !== nothing
        attrs["description"] = String(description)
    end
    payload = Dict(
        "data" => Dict(
            "type"          => "hugr",
            "attributes"    => attrs,
            "relationships" => Dict{String,Any}()
        )
    )
    resp = request_json(
        client, "PATCH", "/api/hugr/v1beta/$(_esc_seg(ref.id))"; body = payload
    )
    if resp.status != 200
        throw(ResourceUpdateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_hugr_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = ref.project
    )
end

"""
    estimate_cost(
        programs, n_shots;
        project = nothing, system_name = "Helios-1", timeout = nothing,
        target_region = nothing, poll_interval = 1.0, client = default_client()
    ) -> Vector{Tuple{Float64,Float64}}

Run a syntax-checker costing job on `"\$(system_name)SC"` and return `(cost,
confidence)` tuples for each program item. Local HUGR bytes, `.hugr` file
paths, and `Guppy.jl` objects are uploaded automatically.
"""
function estimate_cost(
            programs, n_shots;
            project::Union{ProjectRef,Nothing}         = nothing,
            system_name::AbstractString                = "Helios-1",
            timeout::Union{Real,Nothing}               = nothing,
            target_region::Union{AbstractString,Symbol,Nothing} = nothing,
            poll_interval::Real                        = 1.0,
            client::NexusClient = default_client()
        )::Vector{Tuple{Float64,Float64}}
    proj = _resolve_project(project)
    is_batch = programs isa AbstractVector &&
        !(programs isa AbstractVector{UInt8})
    raw_list = is_batch ? collect(programs) : [programs]
    refs = HUGRRef[
        _ensure_uploaded_ref(
            raw_list[i],
            is_batch ? "cost_estimate_$i" : "cost_estimate",
            proj;
            client = client
        )
        for i in eachindex(raw_list)
    ]
    job = start_execute_job(
        refs, n_shots, HeliosConfig(; system_name = "$(system_name)SC");
        name          = "HUGR cost confidence estimation job",
        project       = proj,
        target_region = target_region,
        client        = client
    )
    wait_for(
        job;
        timeout = timeout, initial_interval = poll_interval, client = client
    )
    return job_cost_confidence(job; client = client)
end
