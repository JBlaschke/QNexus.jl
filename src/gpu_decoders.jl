# GPU decoder configuration upload, listing, download, and update API

function _to_decoder_config_string(config_data::AbstractString)::String
    if !occursin('\n', config_data) && isfile(config_data)
        return read(config_data, String)
    end
    return String(config_data)
end

"""
    upload_gpu_decoder_config(
        config_data;
        name, project = nothing, description = nothing, properties = nothing,
        client = default_client()
    ) -> GPUDecoderConfigRef

Upload a GPU decoder configuration (YAML/config string or file path) to
Quantinuum Nexus via `POST /api/gpu_decoder_configs/v1beta`.
"""
function upload_gpu_decoder_config(
            config_data::AbstractString;
            name::AbstractString,
            project::Union{ProjectRef,Nothing}         = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            client::NexusClient = default_client()
        )::GPUDecoderConfigRef
    proj = _resolve_project(project)
    contents = _to_decoder_config_string(config_data)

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
            "type"          => "gpu_decoder_config",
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
    resp = request_json(
        client, "POST", "/api/gpu_decoder_configs/v1beta"; body = payload
    )
    if resp.status != 201
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_gpu_decoder_config_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = proj
    )
end

"""
    list_gpu_decoder_configs(;
        project = nothing, name_like = nothing, name_exact = nothing,
        properties = nothing, sort = ["-timestamps.created"],
        page_number = nothing, page_size = 50, all_pages = true,
        scope = nothing, client = default_client()
    ) -> Vector{GPUDecoderConfigRef}

List GPU decoder configurations stored in Nexus matching the given filters
(`GET /api/gpu_decoder_configs/v1beta`).
"""
function list_gpu_decoder_configs(;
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
        )::Vector{GPUDecoderConfigRef}
    sc = _resolve_scope(scope)
    proj = project === nothing ? get_active_project() : project
    results = GPUDecoderConfigRef[]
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
            client, "GET", "/api/gpu_decoder_configs/v1beta"; query = params
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        items = get(parsed, "data", Any[])
        inc = get(parsed, "included", nothing)
        for item in items
            push!(
                results,
                _parse_gpu_decoder_config_ref(
                    item, inc; fallback_project = proj
                )
            )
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
    get_gpu_decoder_config(;
        id = nothing, name = nothing, name_like = nothing, project = nothing,
        scope = nothing, client = default_client()
    ) -> GPUDecoderConfigRef

Fetch a single [`GPUDecoderConfigRef`](@ref) by UUID `id` or unique filter
match.
"""
function get_gpu_decoder_config(;
            id::Union{UUID,AbstractString,Nothing}   = nothing,
            name::Union{AbstractString,Nothing}      = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            project::Union{ProjectRef,Nothing}       = nothing,
            scope::Union{AbstractString,Nothing}     = nothing,
            client::NexusClient = default_client()
        )::GPUDecoderConfigRef
    sc = _resolve_scope(scope)
    if id !== nothing
        resp = request_json(
            client, "GET", "/api/gpu_decoder_configs/v1beta/$(_esc_seg(id))";
            query = Dict("scope" => sc)
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        return _parse_gpu_decoder_config_ref(
            parsed["data"], get(parsed, "included", nothing);
            fallback_project = project
        )
    end
    exact = name === nothing ? nothing : String[String(name)]
    matches = list_gpu_decoder_configs(;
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
            "Expected 1 GPU decoder config, matched $(length(matches))."
        ))
    end
    return matches[1]
end

"""
    download_gpu_decoder_config(
        ref::GPUDecoderConfigRef; scope = nothing, client = default_client()
    ) -> String

Download the raw configuration string referenced by `ref`
(`GET /api/gpu_decoder_configs/v1beta/{id}`).
"""
function download_gpu_decoder_config(
            ref::GPUDecoderConfigRef;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::String
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/gpu_decoder_configs/v1beta/$(_esc_seg(ref.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    return String(parsed["data"]["attributes"]["contents"])
end

"""
    update_gpu_decoder_config(
        ref::GPUDecoderConfigRef;
        name = nothing, description = nothing, properties = nothing,
        client = default_client()
    ) -> GPUDecoderConfigRef

Update annotations on an existing [`GPUDecoderConfigRef`](@ref) via
`PATCH /api/gpu_decoder_configs/v1beta/{id}`, preserving existing properties.
"""
function update_gpu_decoder_config(
            ref::GPUDecoderConfigRef;
            name::Union{AbstractString,Nothing}        = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            client::NexusClient = default_client()
        )::GPUDecoderConfigRef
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
            "type"          => "gpu_decoder_config",
            "attributes"    => attrs,
            "relationships" => Dict{String,Any}()
        )
    )
    resp = request_json(
        client, "PATCH",
        "/api/gpu_decoder_configs/v1beta/$(_esc_seg(ref.id))";
        body = payload
    )
    if resp.status != 200
        throw(ResourceUpdateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_gpu_decoder_config_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = ref.project
    )
end
