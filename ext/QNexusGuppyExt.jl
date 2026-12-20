module QNexusGuppyExt

using QNexus
using Guppy

"""
    to_hugr_bytes(pkg::Guppy.HUGRPackage) -> Vector{UInt8}

Serialize a compiled `Guppy.HUGRPackage` into HUGR envelope bytes for upload
to Quantinuum Nexus.
"""
QNexus.to_hugr_bytes(pkg::Guppy.HUGRPackage) = Guppy.to_bytes(pkg)

"""
    to_hugr_bytes(gf::Guppy.GuppyFunction) -> Vector{UInt8}

Compile a zero-argument `@guppy` function and serialize it into HUGR envelope
bytes for upload to Quantinuum Nexus.
"""
QNexus.to_hugr_bytes(gf::Guppy.GuppyFunction) =
    Guppy.to_bytes(Guppy.compile(gf))

"""
    execute(gf::Guppy.GuppyFunction, args...; n_shots, backend_config, name = string(gf.name), kwargs...) -> QsysResult

Compile a `@guppy` function `gf` with host arguments `args...`, upload the
resulting HUGR envelope to Quantinuum Nexus, wait for execution, and download
the [`QsysResult`](@ref).
"""
function QNexus.execute(
            gf::Guppy.GuppyFunction, args...;
            n_shots,
            backend_config::QNexus.AbstractBackendConfig,
            name::AbstractString = string(gf.name),
            kwargs...
        )
    pkg = Guppy.compile(gf, args...)
    return QNexus.execute(pkg, n_shots, backend_config; name = name, kwargs...)
end

"""
    execute_async(
        gf::Guppy.GuppyFunction, args...;
        n_shots, backend_config, name = string(gf.name), kwargs...
    ) -> Task

Compile a `@guppy` function `gf` with host arguments `args...` on the calling
task, then submit and await execution asynchronously via
[`QNexus.execute_async`](@ref).
"""
function QNexus.execute_async(
            gf::Guppy.GuppyFunction, args...;
            n_shots,
            backend_config::QNexus.AbstractBackendConfig,
            name::AbstractString = string(gf.name),
            kwargs...
        )::Task
    pkg = Guppy.compile(gf, args...)
    return QNexus.execute_async(
        pkg, n_shots, backend_config; name = name, kwargs...
    )
end

"""
    estimate_cost(
        gf::Guppy.GuppyFunction, args...; n_shots, kwargs...
    ) -> Vector{Tuple{Float64,Float64}}

Compile a `@guppy` function `gf` with host arguments `args...` and estimate its
HQC cost via [`QNexus.estimate_cost`](@ref).
"""
function QNexus.estimate_cost(
            gf::Guppy.GuppyFunction, args...;
            n_shots,
            kwargs...
        )::Vector{Tuple{Float64,Float64}}
    pkg = Guppy.compile(gf, args...)
    return QNexus.estimate_cost(pkg, n_shots; kwargs...)
end

end # module QNexusGuppyExt
