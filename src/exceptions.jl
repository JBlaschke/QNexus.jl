# Exception hierarchy for QNexus.jl

"""
    QNexusError <: Exception

Abstract supertype for all errors raised by `QNexus.jl`.
"""
abstract type QNexusError <: Exception end

"""
    AuthenticationError <: QNexusError

Raised when authentication fails, cookies/tokens are missing or expired, or
terms and conditions have not been accepted.
"""
struct AuthenticationError <: QNexusError
    msg::String
end

Base.showerror(io::IO, e::AuthenticationError) =
    print(io, "AuthenticationError: ", e.msg)

"""
    ResourceFetchFailed <: QNexusError

Raised when fetching a resource from Quantinuum Nexus returns an unexpected
HTTP status code.
"""
struct ResourceFetchFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceFetchFailed(msg::AbstractString) =
    ResourceFetchFailed(String(msg), nothing)

function Base.showerror(io::IO, e::ResourceFetchFailed)
    print(io, "ResourceFetchFailed")
    if e.status_code !== nothing
        print(io, " (HTTP ", e.status_code, ")")
    end
    print(io, ": ", e.msg)
end

"""
    ResourceCreateFailed <: QNexusError

Raised when creating or uploading a resource returns an unexpected HTTP status.
"""
struct ResourceCreateFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceCreateFailed(msg::AbstractString) =
    ResourceCreateFailed(String(msg), nothing)

function Base.showerror(io::IO, e::ResourceCreateFailed)
    print(io, "ResourceCreateFailed")
    if e.status_code !== nothing
        print(io, " (HTTP ", e.status_code, ")")
    end
    print(io, ": ", e.msg)
end

"""
    ResourceUpdateFailed <: QNexusError

Raised when updating a resource returns an unexpected HTTP status.
"""
struct ResourceUpdateFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceUpdateFailed(msg::AbstractString) =
    ResourceUpdateFailed(String(msg), nothing)

function Base.showerror(io::IO, e::ResourceUpdateFailed)
    print(io, "ResourceUpdateFailed")
    if e.status_code !== nothing
        print(io, " (HTTP ", e.status_code, ")")
    end
    print(io, ": ", e.msg)
end

"""
    ResourceDeleteFailed <: QNexusError

Raised when deleting a resource returns an unexpected HTTP status.
"""
struct ResourceDeleteFailed <: QNexusError
    msg::String
    status_code::Union{Int,Nothing}
end

ResourceDeleteFailed(msg::AbstractString) =
    ResourceDeleteFailed(String(msg), nothing)

function Base.showerror(io::IO, e::ResourceDeleteFailed)
    print(io, "ResourceDeleteFailed")
    if e.status_code !== nothing
        print(io, " (HTTP ", e.status_code, ")")
    end
    print(io, ": ", e.msg)
end

"""
    ZeroMatches <: QNexusError

Raised when a unique-resource lookup matches zero items or returns HTTP 404.
"""
struct ZeroMatches <: QNexusError
    msg::String
end

ZeroMatches() = ZeroMatches("Query matched zero resources.")

Base.showerror(io::IO, e::ZeroMatches) =
    print(io, "ZeroMatches: ", e.msg)

"""
    MultipleMatches <: QNexusError

Raised when a unique-resource lookup matches more than one item.
"""
struct MultipleMatches <: QNexusError
    msg::String
end

MultipleMatches() = MultipleMatches("Query matched multiple resources.")

Base.showerror(io::IO, e::MultipleMatches) =
    print(io, "MultipleMatches: ", e.msg)

"""
    DataGone <: QNexusError

Raised when requested Nexus data has expired or been deleted (HTTP 410).
"""
struct DataGone <: QNexusError
    msg::String
end

DataGone() = DataGone("Requested data is no longer available.")

Base.showerror(io::IO, e::DataGone) =
    print(io, "DataGone: ", e.msg)

"""
    JobError <: QNexusError

Raised when a waited-on job finishes in a failure state (`ERROR`, `CANCELLED`,
`DEPLETED`, or `TERMINATED`).
"""
struct JobError <: QNexusError
    msg::String
    status::Any
end

JobError(msg::AbstractString) = JobError(String(msg), nothing)

Base.showerror(io::IO, e::JobError) =
    print(io, "JobError: ", e.msg)

"""
    JobTimeoutError <: QNexusError

Raised when [`wait_for`](@ref) exceeds its configured timeout.
"""
struct JobTimeoutError <: QNexusError
    msg::String
end

Base.showerror(io::IO, e::JobTimeoutError) =
    print(io, "JobTimeoutError: ", e.msg)
