# TKET circuit upload, listing, download, and annotation update API

function _to_circuit_dict(circuit)::Dict{String,Any}
    if circuit isa AbstractDict
        return _to_string_dict(circuit)
    elseif circuit isa AbstractString
        raw = isfile(circuit) ? read(circuit, String) : String(circuit)
        parsed = JSON.parse(raw)
        parsed isa AbstractDict || throw(ArgumentError(
            "Circuit JSON must decode to an object/dict; got $(typeof(parsed))."
        ))
        return _to_string_dict(parsed)
    end
    throw(ArgumentError(
        "Expected TKET circuit dict, JSON string, or path to a JSON file; " *
        "got $(typeof(circuit))."
    ))
end

"""
    upload_circuit(
        circuit;
        name, project = nothing, description = nothing, properties = nothing,
        client = default_client()
    ) -> CircuitRef

Upload a TKET circuit (JSON dictionary, JSON string, or path to a `.json` file)
to Quantinuum Nexus via `POST /api/circuits/v1beta2`.
"""
function upload_circuit(
            circuit;
            name::AbstractString,
            project::Union{ProjectRef,Nothing}         = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            client::NexusClient = default_client()
        )::CircuitRef
    proj = _resolve_project(project)
    contents = _to_circuit_dict(circuit)

    attrs = Dict{String,Any}(
        "name"       => String(name),
        "contents"   => contents,
        "properties" => _merge_properties(properties)
    )
    if description !== nothing
        attrs["description"] = String(description)
    end
    payload = Dict(
        "data" => Dict(
            "type"          => "circuit",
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
    resp = request_json(client, "POST", "/api/circuits/v1beta2"; body = payload)
    if resp.status != 201
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_circuit_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = proj
    )
end

"""
    list_circuits(;
        project = nothing, name_like = nothing, name_exact = nothing,
        properties = nothing, sort = ["-timestamps.created"],
        page_number = nothing, page_size = 50, all_pages = true,
        scope = nothing, client = default_client()
    ) -> Vector{CircuitRef}

List TKET circuits stored in Nexus matching the given filters
(`GET /api/circuits/v1beta2`).
"""
function list_circuits(;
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
        )::Vector{CircuitRef}
    sc = _resolve_scope(scope)
    proj = project === nothing ? get_active_project() : project
    results = CircuitRef[]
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
        resp = request_json(
            client, "GET", "/api/circuits/v1beta2"; query = params
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        items = get(parsed, "data", Any[])
        inc = get(parsed, "included", nothing)
        for item in items
            push!(results, _parse_circuit_ref(item, inc; fallback_project = proj))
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
    get_circuit(;
        id = nothing, name = nothing, name_like = nothing, project = nothing,
        scope = nothing, client = default_client()
    ) -> CircuitRef

Fetch a single [`CircuitRef`](@ref) by UUID `id` or unique filter match.
"""
function get_circuit(;
            id::Union{UUID,AbstractString,Nothing}   = nothing,
            name::Union{AbstractString,Nothing}      = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            project::Union{ProjectRef,Nothing}       = nothing,
            scope::Union{AbstractString,Nothing}     = nothing,
            client::NexusClient = default_client()
        )::CircuitRef
    sc = _resolve_scope(scope)
    if id !== nothing
        resp = request_json(
            client, "GET", "/api/circuits/v1beta2/$(_esc_seg(id))";
            query = Dict("scope" => sc)
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        return _parse_circuit_ref(
            parsed["data"], get(parsed, "included", nothing);
            fallback_project = project
        )
    end
    exact = name === nothing ? nothing : String[String(name)]
    matches = list_circuits(;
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
            "Expected 1 circuit, matched $(length(matches))."
        ))
    end
    return matches[1]
end

"""
    download_circuit(
        ref::CircuitRef; scope = nothing, client = default_client()
    ) -> Dict{String,Any}

Download the TKET JSON dictionary referenced by `ref`
(`GET /api/circuits/v1beta2/{id}`).
"""
function download_circuit(
            ref::CircuitRef;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::Dict{String,Any}
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/circuits/v1beta2/$(_esc_seg(ref.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    contents = parsed["data"]["attributes"]["contents"]
    return _to_string_dict(contents)
end

"""
    update_circuit(
        ref::CircuitRef;
        name = nothing, description = nothing, properties = nothing,
        client = default_client()
    ) -> CircuitRef

Update annotations on an existing [`CircuitRef`](@ref) via
`PATCH /api/circuits/v1beta2/{id}`, preserving existing properties.
"""
function update_circuit(
            ref::CircuitRef;
            name::Union{AbstractString,Nothing}        = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            client::NexusClient = default_client()
        )::CircuitRef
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
            "type"          => "circuit",
            "attributes"    => attrs,
            "relationships" => Dict{String,Any}()
        )
    )
    resp = request_json(
        client, "PATCH", "/api/circuits/v1beta2/$(_esc_seg(ref.id))";
        body = payload
    )
    if resp.status != 200
        throw(ResourceUpdateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_circuit_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = ref.project
    )
end
