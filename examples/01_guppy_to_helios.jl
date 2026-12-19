# Example 1: Compile a `@guppy` Bell state with Guppy.jl and run it on
# Quantinuum Helios via QNexus.jl.
#
# Run offline with `--mock` to exercise the full HTTP wire protocol locally:
#   julia --project=examples examples/01_guppy_to_helios.jl --mock

using Guppy
using HTTP
using JSON
using QNexus
using URIs
using UUIDs

@guppy function bell()
    q0 = qubit()
    q1 = qubit()
    h(q0)
    cx(q0, q1)
    result("c0", measure(q0))
    result("c1", measure(q1))
end

function run_with_mock()
    proj_id = uuid4()
    hugr_id = uuid4()
    job_id  = uuid4()
    res_id  = uuid4()
    ts = Dict(
        "created"  => "2026-10-23T12:00:00Z",
        "modified" => "2026-10-23T12:00:00Z"
    )
    proj_obj = Dict(
        "type" => "project", "id" => string(proj_id),
        "attributes" => Dict(
            "name" => "Guppy-Demo", "properties" => Dict(),
            "timestamps" => ts, "archived" => false
        )
    )

    handler = req -> begin
        uri = URIs.URI(req.target)
        q = URIs.queryparams(uri)
        hdrs = ["Content-Type" => "application/json"]
        if req.method == "POST" && uri.path == "/api/projects/v1beta2"
            return HTTP.Response(201, hdrs, JSON.json(Dict("data" => proj_obj)))
        elseif req.method == "POST" && uri.path == "/api/hugr/v1beta2"
            b = JSON.parse(String(req.body))
            h = Dict(
                "type" => "hugr", "id" => string(hugr_id),
                "attributes" => Dict(
                    "name"       => b["data"]["attributes"]["name"],
                    "properties" => Dict(),
                    "timestamps" => ts
                )
            )
            return HTTP.Response(
                201, hdrs,
                JSON.json(Dict("data" => h, "included" => [proj_obj]))
            )
        elseif req.method == "POST" && uri.path == "/api/jobs/v1beta3"
            j = Dict(
                "type" => "job", "id" => string(job_id),
                "attributes" => Dict(
                    "name" => "bell", "properties" => Dict(),
                    "timestamps" => ts, "job_type" => "execute",
                    "status" => Dict("status" => "SUBMITTED", "message" => "ok"),
                    "definition" => Dict("items" => Any[])
                )
            )
            return HTTP.Response(
                202, hdrs,
                JSON.json(Dict("data" => j, "included" => [proj_obj]))
            )
        elseif req.method == "GET" &&
               uri.path == "/api/jobs/v1beta3/$job_id/attributes/status"
            return HTTP.Response(
                200, hdrs,
                JSON.json(Dict("status" => "COMPLETED", "message" => "done"))
            )
        elseif req.method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
            j = Dict(
                "type" => "job", "id" => string(job_id),
                "attributes" => Dict(
                    "name" => "bell", "properties" => Dict(),
                    "timestamps" => ts, "job_type" => "execute",
                    "status" => Dict("status" => "COMPLETED", "message" => "done"),
                    "definition" => Dict(
                        "items" => [
                            Dict(
                                "program_id"  => string(hugr_id),
                                "result_id"   => string(res_id),
                                "result_type" => "QSYS",
                                "item_id"     => 1,
                                "status"      => Dict(
                                    "status" => "COMPLETED", "message" => "done"
                                )
                            )
                        ]
                    )
                )
            )
            return HTTP.Response(
                200, hdrs,
                JSON.json(Dict("data" => j, "included" => [proj_obj]))
            )
        elseif req.method == "GET" &&
               uri.path == "/api/qsys_results/v1beta2/partial/$res_id"
            if get(q, "chunk_number", "0") == "0"
                shots = [
                    [["c0", 0], ["c1", 0]],
                    [["c0", 1], ["c1", 1]],
                    [["c0", 0], ["c1", 0]],
                    [["c0", 1], ["c1", 1]]
                ]
                body = Dict(
                    "data" => Dict(
                        "id" => string(res_id), "type" => "partialqsysresult",
                        "attributes" => Dict("results" => shots)
                    )
                )
                return HTTP.Response(200, hdrs, JSON.json(body))
            end
            return HTTP.Response(404, hdrs, JSON.json(Dict("error" => "done")))
        end
        return HTTP.Response(404, hdrs, JSON.json(Dict("error" => "unhandled")))
    end

    srv = HTTP.serve!(handler, "127.0.0.1", 0; verbose = false)
    try
        cfg = NexusConfig(;
            protocol = "http", domain = "127.0.0.1",
            port = Int(HTTP.port(srv)), store_tokens = false
        )
        client = NexusClient(;
            config = cfg, access_token = "mock-id", refresh_token = "mock-oat",
            load_tokens = false
        )
        with_client(client) do
            proj = create_project("Guppy-Demo")
            with_project(proj) do
                res = execute(
                    bell;
                    n_shots        = 4,
                    backend_config = HeliosConfig(; system_name = "Helios-1E"),
                    name           = "bell_helios",
                    sleep_fn       = _ -> nothing
                )
                println("Bitstrings: ", QNexus.bitstring_counts(res, ["c0", "c1"]))
            end
        end
    finally
        close(srv)
    end
end

function main()
    if "--mock" in ARGS
        run_with_mock()
    else
        # Real Quantinuum Nexus execution (requires valid credentials/token)
        login()
        proj = get_or_create_project("Guppy-Demo")
        with_project(proj) do
            res = execute(
                bell;
                n_shots        = 1000,
                backend_config = HeliosConfig(; system_name = "Helios-1E"),
                name           = "bell_helios"
            )
            println("Bitstrings: ", QNexus.bitstring_counts(res, ["c0", "c1"]))
        end
    end
end

main()
