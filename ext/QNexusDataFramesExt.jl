module QNexusDataFramesExt

using DataFrames: DataFrames
using QNexus: QNexus

"""
    DataFrame(t::QNexus.NexusTable) -> DataFrame

Convert a [`QNexus.NexusTable`](@ref) into a `DataFrames.DataFrame`, preserving
column names even when `t` has zero rows.
"""
function DataFrames.DataFrame(t::QNexus.NexusTable)
    cols = getfield(t, :columns)
    return DataFrames.DataFrame([c => getproperty(t, c) for c in cols])
end

DataFrames.DataFrame(xs::AbstractVector{<:QNexus.NexusRecord}) =
    DataFrames.DataFrame(QNexus.df(xs))

DataFrames.DataFrame(x::QNexus.NexusRecord) =
    DataFrames.DataFrame(QNexus.df(x))

end # module QNexusDataFramesExt
