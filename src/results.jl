# QsysResult representation, chunked download, and shot analysis helpers

const _REG_INDEX_PATTERN = r"^([a-zA-Z][\w_]*)\[(\d+)\]$"

function _normalize_qsys_val(v)
    if v isa AbstractVector
        return [_normalize_qsys_val(x) for x in v]
    end
    return v
end

function _cast_bit_char(x)::Char
    if x isa Bool
        return x ? '1' : '0'
    elseif x isa Integer && (x == 0 || x == 1)
        return x == 1 ? '1' : '0'
    end
    throw(ArgumentError("Expected bit value (Bool or 0/1), got $(repr(x))."))
end

function _as_bool_or_number(x)
    if x isa Bool
        return x ? 1.0 : 0.0
    elseif x isa Real
        return Float64(x)
    end
    throw(ArgumentError("Expected Bool or Real value, got $(typeof(x))."))
end

"""
    QsysShot(entries::Vector{Pair{String,Any}})

Single-shot tagged result stream returned by Quantinuum Helios/Selene Qsys
execution jobs.
"""
struct QsysShot
    entries::Vector{Pair{String,Any}}
end

QsysShot() = QsysShot(Pair{String,Any}[])

Base.length(s::QsysShot) = length(s.entries)
Base.iterate(s::QsysShot, state...) = iterate(s.entries, state...)
Base.getindex(s::QsysShot, i) = s.entries[i]

function Base.show(io::IO, s::QsysShot)
    print(io, "QsysShot(", s.entries, ")")
end

"""
    as_dict(shot::QsysShot) -> Dict{String,Any}

Convert `shot` entries into a dictionary mapping each tag to its last recorded
value.
"""
function as_dict(shot::QsysShot)::Dict{String,Any}
    out = Dict{String,Any}()
    for (tag, val) in shot.entries
        out[tag] = val
    end
    return out
end

"""
    collate_tags(shot::QsysShot) -> Dict{String,Vector{Any}}

Group all values in `shot` by tag, preserving entry order.
"""
function collate_tags(shot::QsysShot)::Dict{String,Vector{Any}}
    out = Dict{String,Vector{Any}}()
    for (tag, val) in shot.entries
        push!(get!(out, tag, Any[]), val)
    end
    return out
end

"""
    to_register_bits(shot::QsysShot) -> Dict{String,String}

Convert tagged `Bool`/`0`/`1` entries in `shot` to bitstring registers,
supporting both vector tags (`"bits" => [1, 0]`) and indexed tags
(`"reg[0]" => 1`, `"reg[1]" => 0`).
"""
function to_register_bits(shot::QsysShot)::Dict{String,String}
    bits_map = Dict{String,Vector{Char}}()
    for (tag, val) in as_dict(shot)
        m = match(_REG_INDEX_PATTERN, tag)
        if m !== nothing
            reg_name = String(m.captures[1])
            idx = parse(Int, m.captures[2]) + 1
            vec = get!(bits_map, reg_name, Char[])
            while length(vec) < idx
                push!(vec, '0')
            end
            vec[idx] = _cast_bit_char(val)
            continue
        end
        if val isa AbstractVector
            bits_map[tag] = Char[_cast_bit_char(x) for x in val]
        else
            bits_map[tag] = Char[_cast_bit_char(val)]
        end
    end
    return Dict{String,String}(k => String(v) for (k, v) in bits_map)
end

"""
    QsysResult

Shot collection downloaded from a Quantinuum Nexus Qsys execution job
(`/api/qsys_results/v1beta2/partial/{id}`).
"""
struct QsysResult
    shots::Vector{QsysShot}
    result_id::Union{UUID,Nothing}
    program_id::Union{UUID,Nothing}
    compiler_name::Union{String,Nothing}
    compiler_version::Union{String,Nothing}
    backend_info::Union{Dict{String,Any},Nothing}
end

function QsysResult(
            shots::Vector{QsysShot};
            result_id::Union{UUID,Nothing}              = nothing,
            program_id::Union{UUID,Nothing}             = nothing,
            compiler_name::Union{AbstractString,Nothing}    = nothing,
            compiler_version::Union{AbstractString,Nothing} = nothing,
            backend_info::Union{AbstractDict,Nothing}       = nothing
        )
    return QsysResult(
        shots,
        result_id,
        program_id,
        compiler_name === nothing ? nothing : String(compiler_name),
        compiler_version === nothing ? nothing : String(compiler_version),
        backend_info === nothing ? nothing : _to_string_dict(backend_info)
    )
end

Base.length(r::QsysResult) = length(r.shots)
Base.iterate(r::QsysResult, state...) = iterate(r.shots, state...)
Base.getindex(r::QsysResult, i) = r.shots[i]

function Base.show(io::IO, r::QsysResult)
    print(io, "QsysResult(shots=$(length(r.shots))")
    if r.result_id !== nothing
        print(io, ", id=$(r.result_id)")
    end
    print(io, ")")
end

function _parse_qsys_shots(raw_shots)
    shots = QsysShot[]
    raw_shots === nothing && return shots
    for raw_shot in raw_shots
        entries = Pair{String,Any}[]
        for pair in raw_shot
            push!(entries, String(pair[1]) => _normalize_qsys_val(pair[2]))
        end
        push!(shots, QsysShot(entries))
    end
    return shots
end

function _extract_backend_snapshot(included)
    included === nothing && return nothing
    for item in included
        if get(item, "type", nothing) == "backend_snapshot"
            attrs = get(item, "attributes", nothing)
            return attrs isa AbstractDict ? _to_string_dict(attrs) : nothing
        end
    end
    return nothing
end

"""
    fetch_qsys_result(id; version = RESULT_DEFAULT, scope = nothing, client = default_client()) -> QsysResult

Download all chunks of a Qsys execution result from
`GET /api/qsys_results/v1beta2/partial/{id}`, looping `chunk_number = 0, 1, ...`
until HTTP `404`. Throws [`DataGone`](@ref) on HTTP `410`.
"""
function fetch_qsys_result(
            id::Union{UUID,AbstractString};
            version::Int = RESULT_DEFAULT,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::QsysResult
    sc = _resolve_scope(scope)
    chunk = 0
    params = Dict{String,Any}(
        "version"      => version,
        "chunk_number" => chunk,
        "scope"        => sc
    )
    resp = request_json(
        client, "GET", "/api/qsys_results/v1beta2/partial/$id";
        query = params
    )
    _handle_fetch_errors(resp)
    parsed = _json_body(resp)
    data = parsed["data"]
    attrs = get(data, "attributes", Dict{String,Any}())
    shots = _parse_qsys_shots(get(attrs, "results", nothing))

    prog_id = nothing
    rels = get(data, "relationships", nothing)
    if rels isa AbstractDict && haskey(rels, "program")
        pdata = get(rels["program"], "data", nothing)
        if pdata isa AbstractDict && haskey(pdata, "id")
            prog_id = UUID(String(pdata["id"]))
        end
    end
    binfo = _extract_backend_snapshot(get(parsed, "included", nothing))

    while true
        chunk += 1
        params["chunk_number"] = chunk
        part = request_json(
            client, "GET", "/api/qsys_results/v1beta2/partial/$id";
            query = params
        )
        if part.status == 404
            break
        elseif part.status == 410
            throw(DataGone())
        elseif part.status != 200
            throw(ResourceFetchFailed(_body_text(part), part.status))
        end
        p_json = _json_body(part)
        p_attrs = get(p_json["data"], "attributes", Dict{String,Any}())
        append!(shots, _parse_qsys_shots(get(p_attrs, "results", nothing)))
    end

    return QsysResult(
        shots;
        result_id        = UUID(String(data["id"])),
        program_id       = prog_id,
        compiler_name    = get(attrs, "compiler_name", nothing),
        compiler_version = get(attrs, "compiler_version", nothing),
        backend_info     = binfo
    )
end

"""
    download_result(ref::ExecutionResultRef; version = RESULT_DEFAULT, scope = nothing, client = default_client()) -> QsysResult

Download the [`QsysResult`](@ref) associated with `ref`.
"""
function download_result(
            ref::ExecutionResultRef;
            version::Int = RESULT_DEFAULT,
            scope::Union{AbstractString,Nothing} = nothing,
            client::NexusClient = default_client()
        )::QsysResult
    if ref.result_type !== nothing && ref.result_type != "QSYS"
        throw(ArgumentError(
            "Only \"QSYS\" results are supported by `download_result`; " *
            "got $(repr(ref.result_type))."
        ))
    end
    return fetch_qsys_result(
        ref.id; version = version, scope = scope, client = client
    )
end

# ---------------------------------------------------------------------------
# Analysis helpers (aligned with `hugr-py` QsysResult and `Guppy.jl`)
# ---------------------------------------------------------------------------

"""
    register_bitstrings(res::QsysResult) -> Dict{String,Vector{String}}

Convert every shot in `res` via [`to_register_bits`](@ref) and collect the
resulting bitstrings per register name.
"""
function register_bitstrings(res::QsysResult)::Dict{String,Vector{String}}
    out = Dict{String,Vector{String}}()
    for shot in res.shots
        for (reg, bits) in to_register_bits(shot)
            push!(get!(out, reg, String[]), bits)
        end
    end
    return out
end

"""
    register_counts(res::QsysResult) -> Dict{String,Dict{String,Int}}

Tabulate bitstring frequency histograms for each register in `res`.
"""
function register_counts(res::QsysResult)::Dict{String,Dict{String,Int}}
    out = Dict{String,Dict{String,Int}}()
    for (reg, bitstrs) in register_bitstrings(res)
        hist = Dict{String,Int}()
        for bs in bitstrs
            hist[bs] = get(hist, bs, 0) + 1
        end
        out[reg] = hist
    end
    return out
end

"""
    counts(res::QsysResult, tag::AbstractString) -> Dict{Any,Int}
    counts(res::QsysResult) -> Dict{Vector{Pair{String,Any}},Int}

Tabulate outcome frequencies for a specific result `tag` or full shot tuples.
"""
function counts(res::QsysResult, tag::AbstractString)::Dict{Any,Int}
    hist = Dict{Any,Int}()
    for shot in res.shots
        for (k, v) in shot.entries
            if k == tag
                hist[v] = get(hist, v, 0) + 1
            end
        end
    end
    return hist
end

function counts(res::QsysResult)::Dict{Vector{Pair{String,Any}},Int}
    hist = Dict{Vector{Pair{String,Any}},Int}()
    for shot in res.shots
        hist[shot.entries] = get(hist, shot.entries, 0) + 1
    end
    return hist
end

"""
    bitstring_counts(res::QsysResult, tags::AbstractVector{<:AbstractString}) -> Dict{String,Int}
    bitstring_counts(res::QsysResult, tag::AbstractString) -> Dict{String,Int}

Format boolean / `0`/`1` outcomes across `tags` (or a single vector-valued
`tag`) as `"010..."` bitstring histograms.
"""
function bitstring_counts(
            res::QsysResult, tags::AbstractVector{<:AbstractString}
        )::Dict{String,Int}
    hist = Dict{String,Int}()
    for shot in res.shots
        d = as_dict(shot)
        chars = Char[_cast_bit_char(d[String(t)]) for t in tags]
        bs = String(chars)
        hist[bs] = get(hist, bs, 0) + 1
    end
    return hist
end

function bitstring_counts(
            res::QsysResult, tag::AbstractString
        )::Dict{String,Int}
    hist = Dict{String,Int}()
    for shot in res.shots
        d = as_dict(shot)
        if haskey(d, tag)
            val = d[tag]
            bs = if val isa AbstractVector
                String(Char[_cast_bit_char(x) for x in val])
            else
                string(_cast_bit_char(val))
            end
            hist[bs] = get(hist, bs, 0) + 1
        end
    end
    return hist
end

"""
    z_expectation(res::QsysResult, tag::AbstractString) -> Float64

Estimate the Pauli-Z (or multi-qubit Z⊗⋯⊗Z parity) expectation value in
`[-1, +1]` from a `Bool`, `0`/`1`, or vector result tag (`0`/`false` → `+1`,
`1`/`true` → `-1`).
"""
function z_expectation(res::QsysResult, tag::AbstractString)::Float64
    total = 0.0
    n = 0
    for shot in res.shots
        for (k, v) in shot.entries
            if k == tag
                parity = if v isa AbstractVector
                    isodd(count(x -> _cast_bit_char(x) == '1', v)) ? -1.0 : 1.0
                else
                    _cast_bit_char(v) == '1' ? -1.0 : 1.0
                end
                total += parity
                n += 1
            end
        end
    end
    n == 0 && return 0.0
    return total / n
end

"""
    mean_result(res::QsysResult, tag::AbstractString) -> Float64

Compute the sample mean of numeric (`Bool`, `Int`, `Float64`) outcomes recorded
under `tag`.
"""
function mean_result(res::QsysResult, tag::AbstractString)::Float64
    total = 0.0
    n = 0
    for shot in res.shots
        for (k, v) in shot.entries
            if k == tag
                total += _as_bool_or_number(v)
                n += 1
            end
        end
    end
    n == 0 && return 0.0
    return total / n
end
