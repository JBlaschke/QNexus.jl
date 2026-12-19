# Project management API (`/api/projects/v1beta2`)

const _PROPERTY_COLORS = [
    "#e69f00", "#56b4e9", "#009e73", "#f0e442",
    "#0072b2", "#d55e00", "#cc79a7"
]

function _format_property_filter(key::AbstractString, val)
    if val isa AbstractString
        escaped = replace(String(val), "\\" => "\\\\", "\"" => "\\\"")
        return "($key,\"$escaped\")"
    elseif val isa Bool
        return "($key,$(val ? "true" : "false"))"
    end
    return "($key,$val)"
end

function _project_query_params(;
            name_like::Union{AbstractString,Nothing} = nothing,
            name_exact::Union{AbstractVector{<:AbstractString},Nothing} = nothing,
            properties::Union{AbstractDict,Nothing} = nothing,
            is_archived::Union{Bool,Nothing} = false,
            sort::Union{AbstractVector{<:AbstractString},Nothing} = [
                "-timestamps.created"
            ],
            page_number::Union{Int,Nothing} = nothing,
            page_size::Int = 50,
            scope::AbstractString = "user"
        )
    params = Pair{String,Any}[
        "scope"      => scope,
        "page[size]" => page_size
    ]
    if page_number !== nothing
        push!(params, "page[number]" => page_number)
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
    if is_archived !== nothing
        push!(params, "filter[archived]" => is_archived)
    end
    if sort !== nothing
        push!(params, "sort" => [String(s) for s in sort])
    end
    return params
end

"""
    list_projects(;
        name_like = nothing, name_exact = nothing, properties = nothing,
        is_archived = false, sort = ["-timestamps.created"],
        page_number = nothing, page_size = 50, all_pages = true,
        scope = nothing, client = default_client()
    ) -> Vector{ProjectRef}

List Quantinuum Nexus projects matching the given filters. When
`page_number === nothing` and `all_pages = true`, fetches all result pages
automatically.
"""
function list_projects(;
            name_like::Union{AbstractString,Nothing} = nothing,
            name_exact::Union{AbstractVector{<:AbstractString},Nothing} = nothing,
            properties::Union{AbstractDict,Nothing} = nothing,
            is_archived::Union{Bool,Nothing} = false,
            sort::Union{AbstractVector{<:AbstractString},Nothing} = [
                "-timestamps.created"
            ],
            page_number::Union{Int,Nothing} = nothing,
            page_size::Int = 50,
            all_pages::Bool = true,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::Vector{ProjectRef}
    sc = _resolve_scope(scope)
    results = ProjectRef[]
    page = page_number === nothing ? 0 : page_number
    while true
        params = _project_query_params(;
            name_like   = name_like,
            name_exact  = name_exact,
            properties  = properties,
            is_archived = is_archived,
            sort        = sort,
            page_number = page,
            page_size   = page_size,
            scope       = sc
        )
        resp = request_json(client, "GET", "/api/projects/v1beta2"; query = params)
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        items = get(parsed, "data", Any[])
        for item in items
            push!(results, _parse_project_ref(item))
        end
        if page_number !== nothing || !all_pages
            break
        end
        links = get(parsed, "links", nothing)
        has_next = links isa AbstractDict &&
            get(links, "next", nothing) !== nothing
        if !has_next && length(items) < page_size
            break
        end
        if isempty(items)
            break
        end
        page += 1
    end
    return results
end

"""
    get_project(;
        id = nothing, name = nothing, name_like = nothing,
        is_archived = false, scope = nothing, client = default_client()
    ) -> ProjectRef

Fetch a single project by UUID `id` or unique filter match (throws
[`ZeroMatches`](@ref) or [`MultipleMatches`](@ref) if not unique).
"""
function get_project(;
            id::Union{UUID,AbstractString,Nothing}   = nothing,
            name::Union{AbstractString,Nothing}      = nothing,
            name_like::Union{AbstractString,Nothing} = nothing,
            is_archived::Union{Bool,Nothing}         = false,
            scope::Union{AbstractString,Nothing}     = nothing,
            client::NexusClient = default_client()
        )::ProjectRef
    sc = _resolve_scope(scope)
    if id !== nothing
        resp = request_json(
            client, "GET", "/api/projects/v1beta2/$(_esc_seg(id))";
            query = Dict("scope" => sc)
        )
        _handle_fetch_errors(resp)
        parsed = _json_body(resp)
        return _parse_project_ref(parsed["data"])
    end
    exact = name === nothing ? nothing : String[String(name)]
    matches = list_projects(;
        name_like   = name_like,
        name_exact  = exact,
        is_archived = is_archived,
        scope       = sc,
        client      = client
    )
    if isempty(matches)
        throw(ZeroMatches())
    elseif length(matches) > 1
        throw(MultipleMatches(
            "Expected 1 project, matched $(length(matches))."
        ))
    end
    return matches[1]
end

"""
    create_project(
        name;
        description = nothing, properties = nothing, client = default_client()
    ) -> ProjectRef

Create a new Quantinuum Nexus project (`POST /api/projects/v1beta2`).
"""
function create_project(
            name::AbstractString;
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            client::NexusClient = default_client()
        )::ProjectRef
    attrs = Dict{String,Any}(
        "name"       => String(name),
        "properties" => _merge_properties(properties)
    )
    if description !== nothing
        attrs["description"] = String(description)
    end
    payload = Dict(
        "data" => Dict(
            "type"          => "project",
            "attributes"    => attrs,
            "relationships" => Dict{String,Any}()
        )
    )
    resp = request_json(
        client, "POST", "/api/projects/v1beta2"; body = payload
    )
    if resp.status != 201
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_project_ref(parsed["data"])
end

"""
    get_or_create_project(name; description = nothing, properties = nothing, scope = nothing, client = default_client()) -> ProjectRef

Return the existing project named `name`, or create it if none exists.
"""
function get_or_create_project(
            name::AbstractString;
            description::Union{AbstractString,Nothing} = nothing,
            properties::Union{AbstractDict,Nothing}    = nothing,
            scope::Union{AbstractString,Nothing}       = nothing,
            client::NexusClient = default_client()
        )::ProjectRef
    try
        return get_project(; name = name, scope = scope, client = client)
    catch err
        if err isa ZeroMatches
            return create_project(
                name;
                description = description,
                properties  = properties,
                client      = client
            )
        end
        rethrow()
    end
end

"""
    update_project(
        project::ProjectRef;
        name = nothing, description = nothing, archive = nothing,
        scope = nothing, client = default_client()
    ) -> ProjectRef

Update project metadata or archive status (`PATCH /api/projects/v1beta2/{id}`).
Only explicitly supplied (`!== nothing`) fields are included in the request
payload.
"""
function update_project(
            project::ProjectRef;
            name::Union{AbstractString,Nothing}        = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            archive::Union{Bool,Nothing}               = nothing,
            scope::Union{AbstractString,Nothing}       = nothing,
            client::NexusClient = default_client()
        )::ProjectRef
    sc = _resolve_scope(scope)
    attrs = Dict{String,Any}()
    if name !== nothing
        attrs["name"] = String(name)
    end
    if description !== nothing
        attrs["description"] = String(description)
    end
    if archive !== nothing
        attrs["archived"] = archive
    end
    payload = Dict(
        "data" => Dict(
            "type"          => "project",
            "attributes"    => attrs,
            "relationships" => Dict{String,Any}()
        )
    )
    resp = request_json(
        client, "PATCH", "/api/projects/v1beta2/$(_esc_seg(project.id))";
        query = Dict("scope" => sc), body = payload
    )
    if resp.status != 200
        throw(ResourceUpdateFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return _parse_project_ref(parsed["data"])
end

"""
    delete_project(project::ProjectRef; scope = nothing, client = default_client())

Delete a project (must be archived first) via `DELETE /api/projects/v1beta2/{id}`.
"""
function delete_project(
            project::ProjectRef;
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )
    sc = _resolve_scope(scope)
    resp = request_json(
        client, "DELETE", "/api/projects/v1beta2/$(_esc_seg(project.id))";
        query = Dict("scope" => sc)
    )
    if resp.status != 204
        throw(ResourceDeleteFailed(_body_text(resp), resp.status))
    end
    return nothing
end

"""
    add_property(name, property_type; project = nothing, description = nothing, required = false, color = nothing, client = default_client())

Add a typed property definition (`"bool"`, `"int"`, `"float"`, or `"string"`)
to `project` via `POST /api/property_definitions/v1beta2`.
"""
function add_property(
            name::AbstractString, property_type::AbstractString;
            project::Union{ProjectRef,Nothing}         = nothing,
            description::Union{AbstractString,Nothing} = nothing,
            required::Bool                             = false,
            color::Union{AbstractString,Nothing}       = nothing,
            client::NexusClient = default_client()
        )
    property_type in ("bool", "int", "float", "string") || throw(ArgumentError(
        "property_type must be one of \"bool\", \"int\", \"float\", " *
        "\"string\"; got $(repr(property_type))"
    ))
    proj = _resolve_project(project)
    chosen_color = color === nothing ? _PROPERTY_COLORS[1] : String(color)
    payload = Dict(
        "data" => Dict(
            "type" => "property",
            "attributes" => Dict{String,Any}(
                "name"          => String(name),
                "description"   => description === nothing ? nothing :
                    String(description),
                "property_type" => String(property_type),
                "required"      => required,
                "color"         => chosen_color
            ),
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
        client, "POST", "/api/property_definitions/v1beta2"; body = payload
    )
    if resp.status != 201
        throw(ResourceCreateFailed(_body_text(resp), resp.status))
    end
    return nothing
end
