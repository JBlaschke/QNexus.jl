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
    for (tag, val) in shot.entries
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
    fetch_qsys_result(
        id;
        version = RESULT_DEFAULT, scope = nothing, client = default_client()
    ) -> QsysResult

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
    esc_id = _esc_seg(id)
    resp = request_json(
        client, "GET", "/api/qsys_results/v1beta2/partial/$esc_id";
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
            client, "GET", "/api/qsys_results/v1beta2/partial/$esc_id";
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

function _sample_mean_stderr(vals::Vector{Float64})::Tuple{Float64,Float64}
    n = length(vals)
    n == 0 && return (0.0, 0.0)
    mu = sum(vals) / n
    n == 1 && return (mu, 0.0)
    ss = sum((x - mu)^2 for x in vals)
    return (mu, sqrt(ss / (n * (n - 1))))
end

function _z_parity(v)::Float64
    if v isa AbstractVector
        return isodd(count(x -> _cast_bit_char(x) == '1', v)) ? -1.0 : 1.0
    end
    return _cast_bit_char(v) == '1' ? -1.0 : 1.0
end

function _push_tag_values!(
            out::Vector, shot::QsysShot, tag::AbstractString,
            convert_fn, last_only::Bool
        )
    if last_only
        found = false
        last_val = nothing
        for (k, v) in shot.entries
            if k == tag
                found = true
                last_val = v
            end
        end
        found && push!(out, convert_fn(last_val))
    else
        for (k, v) in shot.entries
            if k == tag
                push!(out, convert_fn(v))
            end
        end
    end
    return out
end

"""
    filter_shots(pred::Function, res::QsysResult) -> QsysResult

Return a new [`QsysResult`](@ref) containing only shots for which
`pred(shot)` returns `true` (useful for post-selection and syndrome filtering).
Preserves result metadata.
"""
function filter_shots(pred::Function, res::QsysResult)::QsysResult
    kept = QsysShot[s for s in res.shots if pred(s)]
    return QsysResult(
        kept,
        res.result_id,
        res.program_id,
        res.compiler_name,
        res.compiler_version,
        res.backend_info
    )
end

"""
    counts(res::QsysResult, tag::AbstractString; last_only = false) -> Dict{Any,Int}
    counts(res::QsysResult) -> Dict{Vector{Pair{String,Any}},Int}

Tabulate outcome frequencies for a specific result `tag` or full shot tuples.
When `last_only = true`, only the final occurrence of `tag` per shot is counted.
"""
function counts(
            res::QsysResult, tag::AbstractString; last_only::Bool = false
        )::Dict{Any,Int}
    hist = Dict{Any,Int}()
    for shot in res.shots
        if last_only
            d = as_dict(shot)
            if haskey(d, tag)
                v = d[tag]
                hist[v] = get(hist, v, 0) + 1
            end
        else
            for (k, v) in shot.entries
                if k == tag
                    hist[v] = get(hist, v, 0) + 1
                end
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
    bitstring_counts(
        res::QsysResult, tags::AbstractVector{<:AbstractString};
        skip_missing = true
    ) -> Dict{String,Int}
    bitstring_counts(res::QsysResult, tag::AbstractString) -> Dict{String,Int}

Format boolean / `0`/`1` outcomes across `tags` (or a single vector-valued
`tag`) as `"010..."` bitstring histograms. When `skip_missing = true`
(default), shots missing any requested tag are skipped; set
`skip_missing = false` to raise `ArgumentError` instead.
"""
function bitstring_counts(
            res::QsysResult, tags::AbstractVector{<:AbstractString};
            skip_missing::Bool = true
        )::Dict{String,Int}
    hist = Dict{String,Int}()
    str_tags = String[String(t) for t in tags]
    for shot in res.shots
        d = as_dict(shot)
        missing_tag = findfirst(t -> !haskey(d, t), str_tags)
        if missing_tag !== nothing
            if skip_missing
                continue
            end
            throw(ArgumentError(
                "Shot is missing requested tag $(repr(str_tags[missing_tag]))."
            ))
        end
        chars = Char[_cast_bit_char(d[t]) for t in str_tags]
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
    z_expectation(
        res::QsysResult, tag::AbstractString; last_only = false
    ) -> Float64

Estimate the Pauli-Z (or multi-qubit Z⊗⋯⊗Z parity) expectation value in
`[-1, +1]` from a `Bool`, `0`/`1`, or vector result tag (`0`/`false` → `+1`,
`1`/`true` → `-1`). When `last_only = true`, uses only the final emission of
`tag` per shot.
"""
function z_expectation(
            res::QsysResult, tag::AbstractString; last_only::Bool = false
        )::Float64
    return z_expectation_stderr(res, tag; last_only = last_only)[1]
end

"""
    z_expectation_stderr(
        res::QsysResult, tag::AbstractString; last_only = false
    ) -> Tuple{Float64,Float64}

Estimate `(mean, stderr)` for the Pauli-Z (or multi-qubit Z⊗⋯⊗Z parity)
expectation value recorded under `tag`. Returns `(0.0, 0.0)` when no matching
entries exist and `(mean, 0.0)` for a single sample.
"""
function z_expectation_stderr(
            res::QsysResult, tag::AbstractString; last_only::Bool = false
        )::Tuple{Float64,Float64}
    vals = Float64[]
    for shot in res.shots
        _push_tag_values!(vals, shot, tag, _z_parity, last_only)
    end
    return _sample_mean_stderr(vals)
end

"""
    mean_result(
        res::QsysResult, tag::AbstractString; last_only = false
    ) -> Float64

Compute the sample mean of numeric (`Bool`, `Int`, `Float64`) outcomes recorded
under `tag`. When `last_only = true`, uses only the final emission of `tag` per
shot.
"""
function mean_result(
            res::QsysResult, tag::AbstractString; last_only::Bool = false
        )::Float64
    return mean_result_stderr(res, tag; last_only = last_only)[1]
end

"""
    mean_result_stderr(
        res::QsysResult, tag::AbstractString; last_only = false
    ) -> Tuple{Float64,Float64}

Compute `(mean, stderr)` of numeric (`Bool`, `Int`, `Float64`) outcomes
recorded under `tag`. Returns `(0.0, 0.0)` when no matching entries exist and
`(mean, 0.0)` for a single sample.
"""
function mean_result_stderr(
            res::QsysResult, tag::AbstractString; last_only::Bool = false
        )::Tuple{Float64,Float64}
    vals = Float64[]
    for shot in res.shots
        _push_tag_values!(vals, shot, tag, _as_bool_or_number, last_only)
    end
    return _sample_mean_stderr(vals)
end

"""
    pauli_expectation(
        terms::AbstractVector{<:Pair{<:Real,QsysResult}},
        tag::AbstractString; last_only = false
    ) -> Tuple{Float64,Float64}
    pauli_expectation(
        coeffs::AbstractVector{<:Real}, results::AbstractVector{QsysResult},
        tag::AbstractString; last_only = false
    ) -> Tuple{Float64,Float64}

Compute `(energy, stderr)` for a linear combination of Pauli expectation values
`∑ cₖ ⟨Pₖ⟩`, propagating independent shot standard errors in quadrature.
"""
function pauli_expectation(
            coeffs::AbstractVector{<:Real},
            results::AbstractVector{QsysResult},
            tag::AbstractString;
            last_only::Bool = false
        )::Tuple{Float64,Float64}
    length(coeffs) == length(results) || throw(ArgumentError(
        "Length of coeffs ($(length(coeffs))) must equal length of results " *
        "($(length(results)))."
    ))
    energy = 0.0
    var_sum = 0.0
    for (c, res) in zip(coeffs, results)
        cf = Float64(c)
        mu, se = z_expectation_stderr(res, tag; last_only = last_only)
        energy += cf * mu
        var_sum += (cf * se)^2
    end
    return (energy, sqrt(var_sum))
end

function pauli_expectation(
            terms::AbstractVector{<:Pair{<:Real,QsysResult}},
            tag::AbstractString;
            last_only::Bool = false
        )::Tuple{Float64,Float64}
    coeffs = Float64[Float64(p.first) for p in terms]
    results = QsysResult[p.second for p in terms]
    return pauli_expectation(coeffs, results, tag; last_only = last_only)
end
