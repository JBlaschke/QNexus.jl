# Tabular conversion (`to_row`, `to_table`, `df`) and Jupyter HTML rendering

const NexusRecord = Union{
    Device, ProjectRef, HUGRRef, CircuitRef, WasmModuleRef,
    GPUDecoderConfigRef, ExecuteJobRef, CompileJobRef,
    ExecutionResultRef, CompilationResultRef, IncompleteJobItemRef, JobStatus
}

_columns_for(::Type{Device}) = [:device_name, :backend_name, :nexus_hosted]
_columns_for(::Type{ProjectRef}) = [
    :name, :description, :id, :archived, :created, :modified
]
_columns_for(::Type{HUGRRef}) = [
    :name, :description, :id, :project, :created, :modified
]
_columns_for(::Type{CircuitRef}) = [
    :name, :description, :id, :project, :created, :modified
]
_columns_for(::Type{WasmModuleRef}) = [
    :name, :description, :id, :project, :created, :modified
]
_columns_for(::Type{GPUDecoderConfigRef}) = [
    :name, :description, :id, :project, :created, :modified
]
_columns_for(::Type{ExecuteJobRef}) = [
    :name, :job_type, :status, :message, :cost, :id, :project, :created
]
_columns_for(::Type{CompileJobRef}) = [
    :name, :job_type, :status, :message, :cost, :id, :project, :created
]
_columns_for(::Type{Union{ExecuteJobRef,CompileJobRef}}) = [
    :name, :job_type, :status, :message, :cost, :id, :project, :created
]
_columns_for(::Type{ExecutionResultRef}) = [
    :id, :result_type, :status, :cost, :job_item_id, :project
]
_columns_for(::Type{CompilationResultRef}) = [
    :id, :program_id, :compiled_circuit_id, :status, :project
]
_columns_for(::Type{IncompleteJobItemRef}) = [
    :program_id, :program_type, :status, :message, :job_item_id, :project
]
_columns_for(::Type{Union{ExecutionResultRef,IncompleteJobItemRef}}) = [
    :id, :result_type, :status, :cost, :job_item_id, :project,
    :program_id, :program_type, :message
]
_columns_for(::Type{Union{CompilationResultRef,IncompleteJobItemRef}}) = [
    :id, :program_id, :compiled_circuit_id, :status, :project,
    :program_type, :message, :job_item_id
]
_columns_for(::Type{JobStatus}) = [
    :status, :message, :cost, :queue_position, :error_detail
]
_columns_for(::Type) = Symbol[]

"""
    to_row(x) -> NamedTuple

Convert a Nexus reference, [`Device`](@ref), or [`JobStatus`](@ref) into a
flat `NamedTuple` row suitable for tabular display or `DataFrame` conversion.
"""
function to_row(d::Device)
    return (
        device_name  = d.device_name,
        backend_name = d.backend_name,
        nexus_hosted = d.nexus_hosted
    )
end

function to_row(p::ProjectRef)
    return (
        name        = p.annotations.name,
        description = p.annotations.description,
        id          = p.id,
        archived    = p.archived,
        created     = p.annotations.created,
        modified    = p.annotations.modified
    )
end

function to_row(h::HUGRRef)
    return (
        name        = h.annotations.name,
        description = h.annotations.description,
        id          = h.id,
        project     = h.project.annotations.name,
        created     = h.annotations.created,
        modified    = h.annotations.modified
    )
end

function to_row(c::CircuitRef)
    return (
        name        = c.annotations.name,
        description = c.annotations.description,
        id          = c.id,
        project     = c.project.annotations.name,
        created     = c.annotations.created,
        modified    = c.annotations.modified
    )
end

function to_row(w::WasmModuleRef)
    return (
        name        = w.annotations.name,
        description = w.annotations.description,
        id          = w.id,
        project     = w.project.annotations.name,
        created     = w.annotations.created,
        modified    = w.annotations.modified
    )
end

function to_row(g::GPUDecoderConfigRef)
    return (
        name        = g.annotations.name,
        description = g.annotations.description,
        id          = g.id,
        project     = g.project.annotations.name,
        created     = g.annotations.created,
        modified    = g.annotations.modified
    )
end

function to_row(j::ExecuteJobRef)
    return (
        name     = j.annotations.name,
        job_type = "execute",
        status   = j.last_status,
        message  = j.last_message,
        cost     = j.last_status_detail.cost,
        id       = j.id,
        project  = j.project.annotations.name,
        created  = j.annotations.created
    )
end

function to_row(j::CompileJobRef)
    return (
        name     = j.annotations.name,
        job_type = "compile",
        status   = j.last_status,
        message  = j.last_message,
        cost     = j.last_status_detail.cost,
        id       = j.id,
        project  = j.project.annotations.name,
        created  = j.annotations.created
    )
end

function to_row(r::ExecutionResultRef)
    return (
        id          = r.id,
        result_type = r.result_type,
        status      = r.last_status_detail.status,
        cost        = r.cost,
        job_item_id = r.job_item_id,
        project     = r.project.annotations.name
    )
end

function to_row(r::CompilationResultRef)
    return (
        id                  = r.id,
        program_id          = r.program_id,
        compiled_circuit_id = r.compiled_circuit_id,
        status              = r.last_status_detail.status,
        project             = r.project.annotations.name
    )
end

function to_row(r::IncompleteJobItemRef)
    return (
        program_id   = r.program_id,
        program_type = r.program_type,
        status       = r.last_status,
        message      = r.last_message,
        job_item_id  = r.job_item_id,
        project      = r.project.annotations.name
    )
end

function to_row(st::JobStatus)
    return (
        status         = st.status,
        message        = st.message,
        cost           = st.cost,
        queue_position = st.queue_position,
        error_detail   = st.error_detail
    )
end

"""
    to_table(xs) -> Vector{NamedTuple}

Convert a Nexus record or vector of records into a `Vector{NamedTuple}` via
[`to_row`](@ref).
"""
function to_table(xs::AbstractVector{<:NexusRecord})::Vector{NamedTuple}
    return NamedTuple[to_row(x) for x in xs]
end

to_table(x::NexusRecord)::Vector{NamedTuple} = NamedTuple[to_row(x)]

"""
    NexusTable(columns::Vector{Symbol}, rows::Vector{NamedTuple})

Lightweight zero-dependency tabular view returned by [`df`](@ref). Renders as
an aligned plain-text table in the REPL and as an HTML `<table>` in Jupyter
notebooks. Supports column lookup via property syntax (`t.device_name`). When
`DataFrames.jl` is loaded, convert with `DataFrame(t)`.
"""
struct NexusTable
    columns::Vector{Symbol}
    rows::Vector{NamedTuple}
end

Base.length(t::NexusTable) = length(getfield(t, :rows))
Base.isempty(t::NexusTable) = isempty(getfield(t, :rows))
Base.getindex(t::NexusTable, i) = getfield(t, :rows)[i]
Base.iterate(t::NexusTable, state...) = iterate(getfield(t, :rows), state...)

function Base.propertynames(t::NexusTable, private::Bool = false)
    cols = Tuple(getfield(t, :columns))
    return private ? (cols..., :columns, :rows) : cols
end

function Base.getproperty(t::NexusTable, name::Symbol)
    if name === :columns || name === :rows
        return getfield(t, name)
    end
    cols = getfield(t, :columns)
    name in cols || throw(ArgumentError(
        "NexusTable has no column $(repr(name)); columns are $cols."
    ))
    return [get(row, name, nothing) for row in getfield(t, :rows)]
end

_fmt_cell(v) = v === nothing ? "" : string(v)

function _fmt_plain_cell(v; max_width::Int = 80)::String
    s = _fmt_cell(v)
    s = replace(s, "\r\n" => " ", "\r" => " ", "\n" => " ", "\t" => " ")
    textwidth(s) <= max_width && return s
    buf = IOBuffer()
    w = 0
    for ch in s
        cw = textwidth(ch)
        w + cw > max_width - 1 && break
        print(buf, ch)
        w += cw
    end
    print(buf, "…")
    return String(take!(buf))
end

function _html_escape(s::AbstractString)
    out = replace(s, "&" => "&amp;")
    out = replace(out, "<" => "&lt;")
    out = replace(out, ">" => "&gt;")
    out = replace(out, "\"" => "&quot;")
    return out
end

function Base.show(io::IO, ::MIME"text/plain", t::NexusTable)
    cols = getfield(t, :columns)
    rows = getfield(t, :rows)
    if isempty(cols)
        print(io, "NexusTable(0 rows, 0 columns)")
        return
    end
    headers = [string(c) for c in cols]
    widths = [textwidth(h) for h in headers]
    formatted = Vector{Vector{String}}(undef, length(rows))
    for (i, r) in enumerate(rows)
        cells = [_fmt_plain_cell(get(r, c, nothing)) for c in cols]
        formatted[i] = cells
        for j in eachindex(cols)
            widths[j] = max(widths[j], textwidth(cells[j]))
        end
    end
    println(
        io,
        join([rpad(headers[j], widths[j]) for j in eachindex(cols)], " | ")
    )
    println(io, join([repeat("-", widths[j]) for j in eachindex(cols)], "-+-"))
    if isempty(rows)
        print(io, "(0 rows)")
        return
    end
    for (i, cells) in enumerate(formatted)
        print(
            io,
            join([rpad(cells[j], widths[j]) for j in eachindex(cols)], " | ")
        )
        i < length(formatted) && println(io)
    end
end

function Base.show(io::IO, t::NexusTable)
    ncols = length(getfield(t, :columns))
    nrows = length(getfield(t, :rows))
    print(io, "NexusTable($nrows rows, $ncols columns)")
end

function Base.show(io::IO, ::MIME"text/html", t::NexusTable)
    cols = getfield(t, :columns)
    rows = getfield(t, :rows)
    print(io, "<table><thead><tr>")
    for c in cols
        print(io, "<th>", _html_escape(string(c)), "</th>")
    end
    print(io, "</tr></thead><tbody>")
    if isempty(rows)
        span = max(length(cols), 1)
        print(
            io,
            "<tr><td colspan=\"$span\"><em>(0 rows)</em></td></tr>"
        )
    else
        for r in rows
            print(io, "<tr>")
            for c in cols
                val = _html_escape(_fmt_cell(get(r, c, nothing)))
                print(io, "<td>", val, "</td>")
            end
            print(io, "</tr>")
        end
    end
    print(io, "</tbody></table>")
end

"""
    df(xs) -> NexusTable

Convert a Nexus record or vector of records (e.g. `qnx.devices.get_all()`,
`list_projects()`, `list_jobs()`) into a [`NexusTable`](@ref) mirroring
Python `qnexus`'s `.df()` display helper. Preserves column headers even for
empty typed vectors such as `Device[]`.
"""
function df(xs::AbstractVector{T})::NexusTable where {T<:NexusRecord}
    rows = to_table(xs)
    if isempty(rows)
        return NexusTable(copy(_columns_for(T)), rows)
    end
    cols = Symbol[]
    seen = Set{Symbol}()
    for r in rows
        for k in keys(r)
            if !(k in seen)
                push!(seen, k)
                push!(cols, k)
            end
        end
    end
    col_tup = Tuple(cols)
    normalized = if all(r -> keys(r) == col_tup, rows)
        rows
    else
        NamedTuple[
            NamedTuple{col_tup}(Tuple(get(r, c, nothing) for c in cols))
            for r in rows
        ]
    end
    return NexusTable(cols, normalized)
end

function df(x::NexusRecord)::NexusTable
    row = to_row(x)
    return NexusTable(collect(keys(row)), NamedTuple[row])
end

function Base.show(
            io::IO, mime::MIME"text/html",
            xs::AbstractVector{<:NexusRecord}
        )
    return show(io, mime, df(xs))
end
