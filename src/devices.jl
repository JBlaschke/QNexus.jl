# Device discovery and status endpoints

const _ISSUER_CONFIGS = Dict{Symbol,Vector{String}}(
    :quantinuum => ["QuantinuumConfig"],
    :qiskit     => [
        "IBMQEmulatorConfig", "AerConfig", "AerStateConfig", "AerUnitaryConfig"
    ],
    :qulacs     => ["QulacsConfig"]
)

function _expand_issuers(issuers)
    out = String[]
    for x in issuers
        if x isa Symbol
            key = Symbol(lowercase(string(x)))
            haskey(_ISSUER_CONFIGS, key) || throw(ArgumentError(
                "Unknown issuer symbol $(repr(x)); expected :quantinuum, " *
                ":qiskit, :qulacs, or a backend config name string."
            ))
            append!(out, _ISSUER_CONFIGS[key])
        else
            push!(out, String(x))
        end
    end
    return out
end

"""
    list_devices(; issuers = nothing, aws_region = nothing, nexus_hosted = nothing, client = default_client()) -> Vector{Device}

Fetch available execution devices via `GET /api/v5/available_devices`.
`issuers` accepts symbols (`:quantinuum`, `:qiskit`, `:qulacs`) or backend
config name strings (e.g. `"QuantinuumConfig"`).
"""
function list_devices(;
            issuers::Union{
                AbstractVector{<:Union{Symbol,AbstractString}},Nothing
            } = nothing,
            aws_region::Union{AbstractString,Nothing} = nothing,
            nexus_hosted::Union{Bool,Nothing}         = nothing,
            client::NexusClient = default_client()
        )::Vector{Device}
    params = Pair{String,Any}[]
    if issuers !== nothing
        push!(params, "backend" => _expand_issuers(issuers))
    end
    if aws_region !== nothing
        push!(params, "region" => String(aws_region))
    end
    if nexus_hosted !== nothing
        push!(params, "is_local" => nexus_hosted)
    end
    resp = request_json(
        client, "GET", "/api/v5/available_devices"; query = params
    )
    if resp.status != 200
        throw(ResourceFetchFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    devices = Device[]
    for group in parsed
        is_local = Bool(get(group, "is_local", false))
        for info in get(group, "backend_info_list", Any[])
            raw_name = String(get(info, "name", ""))
            clean_name = replace(raw_name, "Backend" => "")
            clean_name = replace(clean_name, "EmulatorEnabled" => "")
            dname = get(info, "device_name", nothing)
            push!(
                devices,
                Device(
                    clean_name,
                    dname === nothing ? nothing : String(dname),
                    is_local,
                    _to_string_dict(info)
                )
            )
        end
    end
    return devices
end

"""
    device_status(device_name::AbstractString; client = default_client()) -> String
    device_status(cfg::QuantinuumConfig; client = default_client()) -> String

Query the live state (`"online"`, `"offline"`, `"in maintenance"`, etc.) of a
hardware-hosted Quantinuum device via `GET /api/machines/v1beta/{device_name}/status`.
"""
function device_status(
            device_name::AbstractString;
            client::NexusClient = default_client()
        )::String
    resp = request_json(
        client, "GET", "/api/machines/v1beta/$(_esc_seg(device_name))/status"
    )
    if resp.status != 200
        throw(ResourceFetchFailed(_body_text(resp), resp.status))
    end
    parsed = _json_body(resp)
    return String(parsed["state"])
end

function device_status(
            cfg::QuantinuumConfig;
            client::NexusClient = default_client()
        )::String
    return device_status(cfg.device_name; client = client)
end
