# WebAssembly module upload, listing, download, and annotation update API

"""4-byte binary magic prefix identifying a WebAssembly module (`\\0asm`)."""
const WASM_MAGIC = UInt8[0x00, 0x61, 0x73, 0x6d]

"""
    to_wasm_bytes(x) -> Vector{UInt8}

Convert a WebAssembly module representation to raw bytes. Accepts raw bytes
(`AbstractVector{UInt8}`) or an existing `.wasm` file path (`AbstractString`).
"""
function to_wasm_bytes(x::AbstractVector{UInt8})::Vector{UInt8}
    return Vector{UInt8}(x)
end

function to_wasm_bytes(x::AbstractString)::Vector{UInt8}
    if isfile(x)
        return read(x)
    end
    throw(ArgumentError(
        "Expected WASM module bytes or an existing `.wasm` file path; " *
        "got $(repr(x))."
    ))
end

function _validate_wasm_magic(bytes::Vector{UInt8})
    if length(bytes) < length(WASM_MAGIC) ||
       bytes[1:length(WASM_MAGIC)] != WASM_MAGIC
        throw(ArgumentError(
            "Invalid WASM module: missing magic header \\0asm."
        ))
    end
    return bytes
end

"""
    upload_wasm(
        wasm;
        name, project = nothing, description = nothing, properties = nothing,
        validate_magic = true, client = default_client()
    ) -> WasmModuleRef

Upload a WebAssembly module (raw bytes or `.wasm` file path) to Quantinuum
Nexus via `POST /api/wasm/v1beta2`.
"""
function upload_wasm(
            wasm;
            name::AbstractString,
            project::Union{ProjectRef,Nothing}         = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            validate_magic::Bool                       = true,
            client::NexusClient = default_client()
        )::WasmModuleRef
    proj = _resolve_project(project)
    raw_bytes = to_wasm_bytes(wasm)
    validate_magic && _validate_wasm_magic(raw_bytes)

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
            "type"          => "wasm_module",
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
    resp = request_json(client, "POST", "/api/wasm/v1beta2"; body = payload)
    if resp.status != 201
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_wasm_module_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = proj
    )
end

"""
    list_wasm_modules(;
        project = nothing, name_like = nothing, name_exact = nothing,
        properties = nothing, sort = ["-timestamps.created"],
        page_number = nothing, page_size = 50, all_pages = true,
        scope = nothing, client = default_client()
    ) -> Vector{WasmModuleRef}

List WebAssembly modules stored in Nexus matching the given filters
(`GET /api/wasm/v1beta2`).
"""
function list_wasm_modules(;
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
        )::Vector{WasmModuleRef}
    sc = _resolve_scope(scope)
    proj = project === nothing ? get_active_project() : project
    results = WasmModuleRef[]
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
        resp = request_json(client, "GET", "/api/wasm/v1beta2"; query = params)
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        items = get(parsed, "data", Any[])
        inc = get(parsed, "included", nothing)
        for item in items
            push!(
                results,
                _parse_wasm_module_ref(item, inc; fallback_project = proj)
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
    get_wasm_module(;
        id = nothing, name = nothing, name_like = nothing, project = nothing,
        scope = nothing, client = default_client()
    ) -> WasmModuleRef

Fetch a single [`WasmModuleRef`](@ref) by UUID `id` or unique filter match.
"""
function get_wasm_module(;
            id::Union{UUID,AbstractString,Nothing}   = nothing,
            name::Union{AbstractString,Nothing}      = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            project::Union{ProjectRef,Nothing}       = nothing,
            scope::Union{AbstractString,Nothing}     = nothing,
            client::NexusClient = default_client()
        )::WasmModuleRef
    sc = _resolve_scope(scope)
    if id !== nothing
        resp = request_json(
            client, "GET", "/api/wasm/v1beta2/$(_esc_seg(id))";
            query = Dict("scope" => sc)
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        return _parse_wasm_module_ref(
            parsed["data"], get(parsed, "included", nothing);
            fallback_project = project
        )
    end
    exact = name === nothing ? nothing : String[String(name)]
    matches = list_wasm_modules(;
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
            "Expected 1 WASM module, matched $(length(matches))."
        ))
    end
    return matches[1]
end

"""
    download_wasm_bytes(
        ref::WasmModuleRef; scope = nothing, client = default_client()
    ) -> Vector{UInt8}

Download and Base64-decode the WebAssembly module bytes referenced by `ref`
(`GET /api/wasm/v1beta2/{id}`).
"""
function download_wasm_bytes(
            ref::WasmModuleRef;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::Vector{UInt8}
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "GET", "/api/wasm/v1beta2/$(_esc_seg(ref.id))";
        query = Dict("scope" => sc)
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    contents = String(parsed["data"]["attributes"]["contents"])
    return base64decode(contents)
end

"""
    update_wasm_module(
        ref::WasmModuleRef;
        name = nothing, description = nothing, properties = nothing,
        client = default_client()
    ) -> WasmModuleRef

Update annotations on an existing [`WasmModuleRef`](@ref) via
`PATCH /api/wasm/v1beta2/{id}`, preserving existing properties.
"""
function update_wasm_module(
            ref::WasmModuleRef;
            name::Union{AbstractString,Nothing}        = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            client::NexusClient = default_client()
        )::WasmModuleRef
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
            "type"          => "wasm_module",
            "attributes"    => attrs,
            "relationships" => Dict{String,Any}()
        )
    )
    resp = request_json(
        client, "PATCH", "/api/wasm/v1beta2/$(_esc_seg(ref.id))";
        body = payload
    )
    if resp.status != 200
        throw(ResourceUpdateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_wasm_module_ref(
        parsed["data"], get(parsed, "included", nothing);
        fallback_project = ref.project
    )
end
