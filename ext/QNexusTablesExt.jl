module QNexusTablesExt

using QNexus: QNexus
using Tables: Tables

# ---------------------------------------------------------------------------
# NexusTable
# ---------------------------------------------------------------------------

Tables.istable(::Type{QNexus.NexusTable}) = true
Tables.rowaccess(::Type{QNexus.NexusTable}) = true
Tables.rows(t::QNexus.NexusTable) = getfield(t, :rows)
Tables.columnaccess(::Type{QNexus.NexusTable}) = true
Tables.columns(t::QNexus.NexusTable) = t
Tables.columnnames(t::QNexus.NexusTable) = Tuple(getfield(t, :columns))
Tables.getcolumn(t::QNexus.NexusTable, nm::Symbol) = getproperty(t, nm)
Tables.getcolumn(t::QNexus.NexusTable, i::Int) =
    getproperty(t, getfield(t, :columns)[i])

function Tables.schema(t::QNexus.NexusTable)
    cols = getfield(t, :columns)
    rows = getfield(t, :rows)
    types = if isempty(rows)
        DataType[Any for _ in cols]
    else
        [eltype(getproperty(t, c)) for c in cols]
    end
    return Tables.Schema(Tuple(cols), types)
end

# ---------------------------------------------------------------------------
# QsysResult (wide row table over shots)
# ---------------------------------------------------------------------------

function _qsys_column_names(res::QNexus.QsysResult)::Vector{Symbol}
    seen = Set{String}()
    cols = Symbol[]
    for shot in res.shots
        for (tag, _) in shot.entries
            if !(tag in seen)
                push!(seen, tag)
                push!(cols, Symbol(tag))
            end
        end
    end
    return cols
end

function _last_shot_value(shot::QNexus.QsysShot, key::String)
    idx = findlast(p -> p.first == key, shot.entries)
    return idx === nothing ? nothing : shot.entries[idx].second
end

Tables.istable(::Type{QNexus.QsysResult}) = true
Tables.rowaccess(::Type{QNexus.QsysResult}) = true
Tables.columnaccess(::Type{QNexus.QsysResult}) = true
Tables.columns(res::QNexus.QsysResult) = res

function Tables.columnnames(res::QNexus.QsysResult)
    return Tuple(_qsys_column_names(res))
end

function Tables.getcolumn(res::QNexus.QsysResult, nm::Symbol)
    cols = _qsys_column_names(res)
    nm in cols || throw(ArgumentError(
        "QsysResult has no column $(repr(nm)); columns are $cols."
    ))
    key = String(nm)
    return Any[_last_shot_value(shot, key) for shot in res.shots]
end

function Tables.getcolumn(res::QNexus.QsysResult, i::Int)
    cols = _qsys_column_names(res)
    key = String(cols[i])
    return Any[_last_shot_value(shot, key) for shot in res.shots]
end

function Tables.rows(res::QNexus.QsysResult)
    isempty(res.shots) && return NamedTuple[]
    cols = _qsys_column_names(res)
    isempty(cols) && return fill(NamedTuple(), length(res.shots))
    names = Tuple(cols)
    str_cols = String[String(c) for c in cols]
    out = Vector{NamedTuple}(undef, length(res.shots))
    for (idx, shot) in enumerate(res.shots)
        vals = Tuple(_last_shot_value(shot, k) for k in str_cols)
        out[idx] = NamedTuple{names}(vals)
    end
    return out
end

function Tables.schema(res::QNexus.QsysResult)
    cols = _qsys_column_names(res)
    return Tables.Schema(Tuple(cols), DataType[Any for _ in cols])
end

end # module QNexusTablesExt
