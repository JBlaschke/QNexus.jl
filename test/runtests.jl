using Test
using Aqua: Aqua
using Base64: base64decode, base64encode
using DataFrames: DataFrame, nrow
using Dates: DateTime
using HTTP: HTTP
using JSON: JSON
using Tables: Tables
using URIs: URIs
using UUIDs: UUID, uuid4
using QNexus

const SAMPLE_TS = Dict(
    "created"  => "2026-10-23T13:26:44.416736Z",
    "modified" => "2026-10-23T13:26:45.100000Z"
)

struct MockWS
    ch::Channel{Any}
end
Base.iterate(ws::MockWS) = iterate(ws.ch)
Base.iterate(ws::MockWS, st) = iterate(ws.ch, st)
Base.close(ws::MockWS) = close(ws.ch)

function json_resp(
            status::Int, payload;
            headers::Vector{Pair{String,String}} = Pair{String,String}[]
        )
    hdrs = vcat(Pair{String,String}["Content-Type" => "application/json"], headers)
    body = payload === nothing ? UInt8[] : Vector{UInt8}(codeunits(JSON.json(payload)))
    return RawResponse(status, hdrs, body)
end

function make_project_data(id::UUID, name::String; archived::Bool = false)
    return Dict(
        "type" => "project",
        "id"   => string(id),
        "attributes" => Dict(
            "name"              => name,
            "description"       => "desc",
            "properties"        => Dict("team" => "hpc"),
            "timestamps"        => SAMPLE_TS,
            "contents_modified" => "2026-10-23T13:26:45.316847Z",
            "archived"          => archived
        )
    )
end

function make_hugr_data(id::UUID, name::String, proj_id::UUID, b64::String)
    return Dict(
        "type" => "hugr",
        "id"   => string(id),
        "attributes" => Dict(
            "name"        => name,
            "description" => "hugr desc",
            "properties"  => Dict{String,Any}(),
            "contents"    => b64,
            "timestamps"  => SAMPLE_TS
        ),
        "relationships" => Dict(
            "project" => Dict(
                "data" => Dict("id" => string(proj_id), "type" => "project")
            )
        )
    )
end

function make_job_data(
            job_id::UUID, proj_id::UUID, status_str::String;
            items = Any[], job_type::String = "execute",
            cost = 1.25, error_detail = nothing
        )
    st = Dict{String,Any}(
        "status"  => status_str,
        "message" => "state=$status_str",
        "cost"    => cost
    )
    if error_detail !== nothing
        st["error_detail"] = error_detail
    end
    return Dict(
        "type" => "job",
        "id"   => string(job_id),
        "attributes" => Dict(
            "name"       => "test-job",
            "properties" => Dict{String,Any}(),
            "timestamps" => SAMPLE_TS,
            "job_type"   => job_type,
            "status"     => st,
            "definition" => Dict("items" => items)
        ),
        "relationships" => Dict(
            "project" => Dict(
                "data" => Dict("id" => string(proj_id), "type" => "project")
            )
        )
    )
end

@testset "QNexus.jl" begin

    @testset "Config, Regions & Context" begin
        @test region_hostname(:us) == PROD_US_DOMAIN
        @test region_hostname(:sg) == PROD_SG_DOMAIN
        @test_throws ArgumentError region_hostname(:eu)

        withenv("NEXUS_US_DOMAIN" => "custom.nexus.example") do
            @test region_hostname(:us) == "custom.nexus.example"
        end

        mktempdir() do dir
            cfg_path = joinpath(dir, "config")
            write(cfg_path, """
            # comment line
            NEXUS_PROTOCOL=http
            NEXUS_DOMAIN="local.nexus.test"
            NEXUS_PORT=8080
            NEXUS_VERIFY=false
            NEXUS_STORE_TOKENS=false
            NEXUS_DEFAULT_JOB_TIMEOUT_SECONDS=42.5
            """)
            withenv(
                "NEXUS_PROTOCOL" => nothing,
                "NEXUS_DOMAIN"   => nothing,
                "NEXUS_HOST"     => nothing,
                "NEXUS_PORT"     => nothing,
                "NEXUS_VERIFY"   => nothing,
                "NEXUS_STORE_TOKENS" => nothing,
                "NEXUS_DEFAULT_JOB_TIMEOUT_SECONDS" => nothing
            ) do
                cfg = NexusConfig(; config_file = cfg_path)
                @test cfg.protocol == "http"
                @test cfg.domain == "local.nexus.test"
                @test cfg.port == 8080
                @test cfg.verify_ssl == false
                @test cfg.store_tokens == false
                @test cfg.default_job_timeout == 42.5
                @test base_url(cfg) == "http://local.nexus.test:8080"
            end
        end

        @test base_url(NexusConfig(; protocol = "https", domain = "x.test", port = 443)) ==
            "https://x.test"
        @test base_url(NexusConfig(; protocol = "http", domain = "x.test", port = 80)) ==
            "http://x.test"

        # Task-local project & property scoping
        p1 = ProjectRef(uuid4(), Annotations(; name = "p1"), nothing, false)
        p2 = ProjectRef(uuid4(), Annotations(; name = "p2"), nothing, false)
        set_active_project!(nothing)
        @test get_active_project() === nothing
        @test_throws ArgumentError get_active_project(; required = true)

        set_active_project!(p1)
        @test get_active_project() === p1
        with_project(p2) do
            @test get_active_project() === p2
            t = @async begin
                @test get_active_project() === p1
            end
            wait(t)
        end
        @test get_active_project() === p1
        set_active_project!(nothing)

        with_properties(Dict("exp" => "vqe")) do
            with_properties(Dict("iter" => 3)) do
                @test QNexus._merge_properties(Dict("extra" => true)) ==
                    Dict{String,Any}("exp" => "vqe", "iter" => 3, "extra" => true)
            end
        end
    end

    @testset "Token Persistence" begin
        mktempdir() do fake_home
            withenv("HOME" => fake_home, "NEXUS_MANAGED_TOKENS" => nothing) do
                cfg = NexusConfig(; store_tokens = true)
                QNexus._write_token(cfg, "refresh_token", "oat-123")
                QNexus._write_token(cfg, "access_token", "id-456")

                tok_path = joinpath(fake_home, ".qnx", "auth", "token.json")
                id_path  = joinpath(fake_home, ".qnx", "auth", "id.json")
                @test isfile(tok_path)
                @test isfile(id_path)

                tok_json = JSON.parse(read(tok_path, String))
                id_json  = JSON.parse(read(id_path, String))
                @test tok_json["data"]["refresh_token"] == "oat-123"
                @test tok_json["data"]["delete_version_after"] === nothing
                @test id_json["data"]["access_token"] == "id-456"

                @test QNexus._read_token(cfg, "refresh_token") == "oat-123"
                @test QNexus._read_token(cfg, "access_token") == "id-456"

                # Managed token env redirects access_token writes
                withenv("NEXUS_MANAGED_TOKENS" => "1") do
                    QNexus._write_token(cfg, "access_token", "managed-id")
                    QNexus._write_token(cfg, "refresh_token", "should-skip")
                    mpath = joinpath(fake_home, ".qnx", "managed_auth", "id.json")
                    @test isfile(mpath)
                    @test QNexus._read_token(cfg, "access_token") == "managed-id"
                    @test QNexus._read_token(cfg, "refresh_token") == "oat-123"
                end

                QNexus._remove_token(cfg, "access_token")
                @test !isfile(id_path)
            end
        end
    end

    @testset "Authentication & 401 Refresh" begin
        calls = Tuple{String,String,Vector{Pair{String,String}},String}[]
        refreshed = Ref(false)
        pending_count = Ref(0)
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )

        transport = (method, url, headers, body) -> begin
            bstr = String(copy(body))
            push!(calls, (method, url, headers, bstr))
            uri = URIs.URI(url)
            if method == "POST" && uri.path == "/auth/tokens/refresh"
                cookie = QNexus._header_value(headers, "cookie")
                @test cookie !== nothing
                @test occursin("myqos_oat=", cookie)
                @test !occursin("myqos_id=", cookie)
                refreshed[] = true
                return json_resp(
                    200, Dict("ok" => true);
                    headers = ["Set-Cookie" => "myqos_id=fresh-id; Path=/; HttpOnly"]
                )
            elseif method == "GET" && uri.path == "/auth/tokens"
                cookie = QNexus._header_value(headers, "cookie")
                if cookie !== nothing && occursin("myqos_id=expired-id", cookie)
                    return json_resp(401, Dict("error" => "expired"))
                end
                return json_resp(200, Dict("token_status" => Dict("ttl" => 172800)))
            elseif method == "POST" && uri.path == "/auth/login"
                parsed = JSON.parse(bstr)
                if parsed["email"] == "mfa@test.com"
                    return json_resp(
                        200, Dict("redirect_uri" => "/auth/mfa_challenge/abc")
                    )
                elseif parsed["email"] == "terms@test.com"
                    return json_resp(
                        200, Dict("redirect_uri" => "/auth/terms_challenge")
                    )
                end
                return json_resp(
                    200, Dict("ok" => true);
                    headers = [
                        "Set-Cookie" => "myqos_oat=oat-login; Path=/",
                        "Set-Cookie" => "myqos_id=id-login; Path=/"
                    ]
                )
            elseif method == "POST" && uri.path == "/auth/mfa_challenge"
                parsed = JSON.parse(bstr)
                @test parsed["code"] == "123456"
                return json_resp(
                    200, Dict("ok" => true);
                    headers = [
                        "Set-Cookie" => "myqos_oat=oat-mfa; Path=/",
                        "Set-Cookie" => "myqos_id=id-mfa; Path=/"
                    ]
                )
            elseif method == "POST" && uri.path == "/auth/device/device_authorization"
                return json_resp(
                    200, Dict(
                        "user_code"                 => "ABCD-1234",
                        "device_code"               => "dev-xyz",
                        "verification_uri_complete" => "https://mock.nexus.test/verify?c=ABCD",
                        "expires_in"                => 30,
                        "interval"                  => 5
                    )
                )
            elseif method == "POST" && uri.path == "/auth/device/token"
                pending_count[] += 1
                if pending_count[] == 1
                    return json_resp(400, Dict("error" => "AUTHORIZATION_PENDING"))
                elseif pending_count[] == 2
                    return json_resp(429, Dict("error" => "TOO_MANY_REQUESTS"))
                end
                return json_resp(
                    200,
                    Dict(
                        "refresh_token" => "oat-dev",
                        "access_token"  => "id-dev",
                        "email"         => "alice@test.com"
                    )
                )
            end
            return json_resp(404, Dict("error" => "not found"))
        end

        client = NexusClient(; config = cfg, transport = transport, load_tokens = false)

        # login_with_token
        login_with_token("oat-hpc"; client = client)
        @test client.refresh_token == "oat-hpc"
        @test client.access_token == "fresh-id"
        @test refreshed[] == true
        @test get_token_expiry(; client = client) == 172800
        @test is_logged_in(; client = client) == true

        # Automatic 401 refresh + single retry
        refreshed[] = false
        client.access_token = "expired-id"
        @test get_token_expiry(; client = client) == 172800
        @test refreshed[] == true
        @test client.access_token == "fresh-id"

        # Credentials login
        login_with_credentials("alice@test.com", "pw"; client = client)
        @test client.refresh_token == "oat-login"
        @test client.access_token == "id-login"

        # MFA challenge
        login_with_credentials(
            "mfa@test.com", "pw"; mfa_code = "123456", client = client
        )
        @test client.refresh_token == "oat-mfa"
        @test client.access_token == "id-mfa"

        # Terms challenge raises AuthenticationError
        @test_throws AuthenticationError login_with_credentials(
            "terms@test.com", "pw"; client = client
        )

        # Device flow with AUTHORIZATION_PENDING -> 429 -> 200 JSON tokens
        slept = Float64[]
        redirect_stdout(devnull) do
            login(;
                force        = true,
                open_browser = false,
                poll_fn      = s -> push!(slept, s),
                client       = client
            )
        end
        @test slept == [5.0, 5.0, 10.0]
        @test client.refresh_token == "oat-dev"
        @test client.access_token == "id-dev"

        logout(; client = client)
        @test client.refresh_token === nothing
        @test client.access_token === nothing
    end

    @testset "Backend Config Serialization" begin
        hc = HeliosConfig(;
            system_name = "Helios-1E",
            max_cost    = 25.0,
            emulator_config = HeliosEmulatorConfig(;
                simulator   = MatrixProductStateSimulator(; chi = 64, seed = 7),
                error_model = DepolarizingErrorModel(; p_1q = 1e-3, p_2q = 1e-2),
                runtime     = HeliosRuntime(; seed = 9),
                n_qubits    = 12
            )
        )
        hd = to_dict(hc)
        @test hd["type"] == "HeliosConfig"
        @test hd["system_name"] == "Helios-1E"
        @test hd["max_cost"] == 25.0
        @test hd["emulator_config"]["n_qubits"] == 12
        @test hd["emulator_config"]["simulator"]["type"] == "MatrixProductStateSimulator"
        @test hd["emulator_config"]["simulator"]["chi"] == 64
        @test !haskey(hd["emulator_config"]["simulator"], "trunc_fidelity")
        @test hd["emulator_config"]["error_model"]["type"] == "DepolarizingErrorModel"
        @test hd["emulator_config"]["runtime"]["type"] == "HeliosRuntime"

        qc = QuantinuumConfig(; device_name = "H2-1E", max_cost = 10)
        qd = to_dict(qc)
        @test qd["type"] == "QuantinuumConfig"
        @test qd["device_name"] == "H2-1E"
        @test qd["noisy_simulation"] == true
        @test !haskey(qd, "user_group")

        sc = SeleneConfig(; simulator = StabilizerSimulator(; seed = 1))
        @test to_dict(sc)["type"] == "SeleneConfig"
        @test to_dict(sc)["runtime"]["type"] == "SimpleRuntime"

        spc = SelenePlusConfig(;
            simulator   = CoinflipSimulator(; bias = 0.25),
            error_model = QSystemErrorModel()
        )
        @test to_dict(spc)["type"] == "SelenePlusConfig"
        @test to_dict(spc)["simulator"]["bias"] == 0.25

        cb = CustomBackendConfig(Dict("type" => "Custom", "k" => 123))
        @test to_dict(cb) == Dict{String,Any}("type" => "Custom", "k" => 123)
    end

    @testset "Projects, HUGR, Jobs, Results & Devices (Mock Transport)" begin
        proj_id = uuid4()
        hugr_id = uuid4()
        job_id  = uuid4()
        res_id  = uuid4()
        sample_env = Vector{UInt8}(codeunits("HUGRiHJv)@dummy-sexp"))
        uploaded_b64 = Ref("")
        poll_idx = Ref(0)
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )

        transport = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            q = URIs.queryparams(uri)
            b = isempty(body) ? nothing : JSON.parse(String(copy(body)))

            # Projects
            if method == "GET" && uri.path == "/api/projects/v1beta2"
                page = get(q, "page[number]", "0")
                if haskey(q, "filter[name_exact]") && q["filter[name_exact]"] == "missing"
                    return json_resp(200, Dict("data" => Any[], "links" => Dict("next" => nothing)))
                elseif page == "0" && !haskey(q, "filter[name_exact]")
                    return json_resp(
                        200,
                        Dict(
                            "data"  => [make_project_data(proj_id, "proj-a")],
                            "links" => Dict("next" => "https://mock.nexus.test/api/projects/v1beta2?page[number]=1")
                        )
                    )
                elseif page == "1"
                    return json_resp(
                        200,
                        Dict(
                            "data"  => [make_project_data(uuid4(), "proj-b")],
                            "links" => Dict("next" => nothing)
                        )
                    )
                end
                return json_resp(
                    200,
                    Dict("data" => [make_project_data(proj_id, "proj-a")], "links" => Dict("next" => nothing))
                )
            elseif method == "POST" && uri.path == "/api/projects/v1beta2"
                @test b["data"]["type"] == "project"
                @test haskey(b["data"]["attributes"], "properties")
                return json_resp(201, Dict("data" => make_project_data(proj_id, b["data"]["attributes"]["name"])))
            elseif method == "PATCH" && uri.path == "/api/projects/v1beta2/$proj_id"
                return json_resp(200, Dict("data" => make_project_data(proj_id, "renamed"; archived = b["data"]["attributes"]["archived"])))
            elseif method == "DELETE" && uri.path == "/api/projects/v1beta2/$proj_id"
                return RawResponse(204, Pair{String,String}[], UInt8[])
            elseif method == "POST" && uri.path == "/api/property_definitions/v1beta2"
                @test b["data"]["type"] == "property"
                return json_resp(201, Dict("data" => Dict("id" => string(uuid4()))))

            # HUGR
            elseif method == "POST" && uri.path == "/api/hugr/v1beta2"
                @test b["data"]["type"] == "hugr"
                @test haskey(b["data"]["attributes"], "properties")
                uploaded_b64[] = b["data"]["attributes"]["contents"]
                return json_resp(
                    201,
                    Dict(
                        "data"     => make_hugr_data(hugr_id, b["data"]["attributes"]["name"], proj_id, uploaded_b64[]),
                        "included" => [make_project_data(proj_id, "proj-a")]
                    )
                )
            elseif method == "GET" && uri.path == "/api/hugr/v1beta"
                return json_resp(
                    200,
                    Dict(
                        "data"     => [make_hugr_data(hugr_id, "bell", proj_id, base64encode(sample_env))],
                        "included" => [make_project_data(proj_id, "proj-a")],
                        "links"    => Dict("next" => nothing)
                    )
                )
            elseif method == "GET" && uri.path == "/api/hugr/v1beta/$hugr_id"
                return json_resp(
                    200,
                    Dict(
                        "data"     => make_hugr_data(hugr_id, "bell", proj_id, base64encode(sample_env)),
                        "included" => [make_project_data(proj_id, "proj-a")]
                    )
                )
            elseif method == "PATCH" && uri.path == "/api/hugr/v1beta/$hugr_id"
                @test haskey(b["data"]["attributes"], "properties")
                return json_resp(
                    200,
                    Dict(
                        "data"     => make_hugr_data(hugr_id, b["data"]["attributes"]["name"], proj_id, base64encode(sample_env)),
                        "included" => [make_project_data(proj_id, "proj-a")]
                    )
                )

            # Jobs
            elseif method == "POST" && uri.path == "/api/jobs/v1beta3"
                @test b["data"]["attributes"]["job_type"] == "execute"
                @test haskey(b["data"]["attributes"], "properties")
                @test b["data"]["attributes"]["definition"]["job_definition_type"] == "execute_job_definition"
                return json_resp(
                    202,
                    Dict(
                        "data"     => make_job_data(job_id, proj_id, "SUBMITTED"),
                        "included" => [make_project_data(proj_id, "proj-a")]
                    )
                )
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id/attributes/status"
                poll_idx[] += 1
                st = poll_idx[] < 2 ? "QUEUED" : (poll_idx[] < 3 ? "RUNNING" : "COMPLETED")
                return json_resp(200, Dict("status" => st, "message" => st, "cost" => 3.5))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
                item = Dict(
                    "program_id"      => string(hugr_id),
                    "result_id"       => string(res_id),
                    "result_type"     => "QSYS",
                    "item_id"         => 1,
                    "external_handle" => "ext-1",
                    "status"          => Dict(
                        "status"          => "COMPLETED",
                        "message"         => "done",
                        "cost"            => 3.5,
                        "cost_confidence" => 0.95
                    )
                )
                return json_resp(
                    200,
                    Dict(
                        "data"     => make_job_data(job_id, proj_id, "COMPLETED"; items = [item], cost = 3.5),
                        "included" => [make_project_data(proj_id, "proj-a")]
                    )
                )
            elseif method == "POST" && uri.path == "/api/jobs/v1beta3/$job_id/rpc/cancel"
                return json_resp(202, Dict("ok" => true))
            elseif method == "POST" && uri.path == "/api/jobs/v1beta3/$job_id/rpc/retry"
                @test b["remote_retry_strategy"] == "FULL_RESTART"
                return json_resp(202, Dict("ok" => true))
            elseif method == "DELETE" && uri.path == "/api/jobs/v1beta3/$job_id"
                return RawResponse(204, Pair{String,String}[], UInt8[])

            # Chunked QsysResult
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id"
                chunk = get(q, "chunk_number", "0")
                if chunk == "0"
                    return json_resp(
                        200,
                        Dict(
                            "data" => Dict(
                                "id"   => string(res_id),
                                "type" => "partialqsysresult",
                                "attributes" => Dict(
                                    "results" => [
                                        [["c0", 0], ["c1", 0]],
                                        [["c0", 1], ["c1", 1]]
                                    ],
                                    "compiler_name"    => "selene_hugr_compiler",
                                    "compiler_version" => "0.1.0"
                                ),
                                "relationships" => Dict(
                                    "program" => Dict("data" => Dict("id" => string(hugr_id), "type" => "hugr"))
                                )
                            ),
                            "included" => Any[]
                        )
                    )
                elseif chunk == "1"
                    return json_resp(
                        200,
                        Dict(
                            "data" => Dict(
                                "id"   => string(res_id),
                                "type" => "partialqsysresult",
                                "attributes" => Dict(
                                    "results" => [
                                        [["c0", 0], ["c1", 0]],
                                        [["c0", 1], ["c1", 1]]
                                    ]
                                )
                            )
                        )
                    )
                end
                return json_resp(404, Dict("error" => "no more chunks"))
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/00000000-0000-0000-0000-000000000410"
                return json_resp(410, Dict("error" => "gone"))

            # Devices
            elseif method == "GET" && uri.path == "/api/v5/available_devices"
                return json_resp(
                    200,
                    [
                        Dict(
                            "is_local" => true,
                            "backend_info_list" => [
                                Dict(
                                    "name"        => "EmulatorEnabledQuantinuumBackend",
                                    "device_name" => "H2-1E"
                                )
                            ]
                        )
                    ]
                )
            elseif method == "GET" && uri.path == "/api/machines/v1beta/Helios-1/status"
                return json_resp(200, Dict("state" => "online"))
            end
            return json_resp(404, Dict("error" => "unhandled $method $(uri.path)"))
        end

        client = NexusClient(;
            config        = cfg,
            access_token  = "tok",
            refresh_token = "oat",
            transport     = transport,
            load_tokens   = false
        )

        # Projects pagination & CRUD
        projs = list_projects(; client = client)
        @test length(projs) == 2
        @test projs[1].annotations.name == "proj-a"
        @test projs[2].annotations.name == "proj-b"

        proj = get_or_create_project("missing"; client = client)
        @test proj.id == proj_id
        add_property("iter", "int"; project = proj, client = client)
        upd = update_project(proj; name = "renamed", archive = true, client = client)
        @test upd.archived == true
        @test delete_project(proj; client = client) === nothing

        # HUGR upload / list / download / update
        @test_throws ArgumentError upload_hugr(UInt8[1, 2, 3]; name = "bad", project = proj, client = client)
        href = upload_hugr(sample_env; name = "bell", project = proj, client = client)
        @test href.id == hugr_id
        @test base64decode(uploaded_b64[]) == sample_env
        @test download_hugr_bytes(href; client = client) == sample_env
        @test length(list_hugrs(; project = proj, client = client)) == 1
        @test update_hugr(href; name = "bell-v2", client = client).annotations.name == "bell-v2"

        # High-level execute + polling + chunked result download
        res = execute(
            href, 4, HeliosConfig(; system_name = "Helios-1E");
            name     = "run-bell",
            project  = proj,
            sleep_fn = _ -> nothing,
            client   = client
        )
        @test res isa QsysResult
        @test length(res) == 4
        @test poll_idx[] == 3
        @test bitstring_counts(res, ["c0", "c1"]) == Dict("00" => 2, "11" => 2)
        @test z_expectation(res, "c0") == 0.0
        @test mean_result(res, "c1") == 0.5

        # Cost, cancel, retry, delete
        job = start_execute_job(
            href, 4, HeliosConfig(; system_name = "Helios-1E");
            name = "j2", project = proj, client = client
        )
        @test job_cost(job; client = client) == 3.5
        @test job_cost_confidence(job; client = client) == [(3.5, 0.95)]
        @test cancel_job(job; client = client) === nothing
        @test retry_job(job; client = client) === nothing
        @test delete_job(job; client = client) === nothing

        # DataGone on HTTP 410
        @test_throws DataGone fetch_qsys_result(
            "00000000-0000-0000-0000-000000000410"; client = client
        )

        # Devices
        devs = list_devices(; client = client)
        @test length(devs) == 1
        @test devs[1].backend_name == "Quantinuum"
        @test devs[1].device_name == "H2-1E"
        @test device_status("Helios-1"; client = client) == "online"
        @test device_status(QuantinuumConfig(; device_name = "Helios-1"); client = client) == "online"
    end

    @testset "QsysResult Analysis Helpers" begin
        s1 = QsysShot(["reg[0]" => 0, "reg[1]" => 1, "bits" => [false, true], "x" => 1.5])
        s2 = QsysShot(["reg[0]" => 1, "reg[1]" => 0, "bits" => [true, true], "x" => 2.5])
        res = QsysResult([s1, s2])

        @test as_dict(s1)["x"] == 1.5
        @test collate_tags(QsysShot(["a" => 1, "a" => 2])) == Dict("a" => Any[1, 2])
        @test_throws ArgumentError to_register_bits(s1)
        @test to_register_bits(QsysShot(["reg[0]" => 0, "reg[1]" => 1, "bits" => [false, true]])) ==
            Dict("reg" => "01", "bits" => "01")
        @test bitstring_counts(res, "bits") == Dict("01" => 1, "11" => 1)
        @test z_expectation(res, "bits") == 0.0
        @test mean_result(res, "x") == 2.0
        @test counts(res, "bits") == Dict{Any,Int}([false, true] => 1, [true, true] => 1)
        @test register_counts(QsysResult([QsysShot(["r[0]" => 0, "r[1]" => 1])])) ==
            Dict("r" => Dict("01" => 1))
    end

    @testset "Loopback HTTP.serve! End-to-End" begin
        proj_id = uuid4()
        hugr_id = uuid4()
        job_id  = uuid4()
        res_id  = uuid4()
        env_bytes = Vector{UInt8}(codeunits("HUGRiHJv)@loopback"))
        poll_n = Ref(0)
        saw_refresh = Ref(false)

        handler = req -> begin
            uri = URIs.URI(req.target)
            q = URIs.queryparams(uri)
            cookie = HTTP.header(req, "Cookie", "")
            hdrs = ["Content-Type" => "application/json"]

            if req.method == "POST" && uri.path == "/auth/tokens/refresh"
                saw_refresh[] = true
                push!(hdrs, "Set-Cookie" => "myqos_id=lb-fresh; Path=/")
                return HTTP.Response(200, hdrs, JSON.json(Dict("ok" => true)))
            elseif req.method == "POST" && uri.path == "/api/projects/v1beta2"
                if !occursin("myqos_id=lb-fresh", cookie)
                    return HTTP.Response(401, hdrs, JSON.json(Dict("error" => "stale")))
                end
                body = JSON.parse(String(req.body))
                p = make_project_data(proj_id, body["data"]["attributes"]["name"])
                return HTTP.Response(201, hdrs, JSON.json(Dict("data" => p)))
            elseif req.method == "POST" && uri.path == "/api/hugr/v1beta2"
                body = JSON.parse(String(req.body))
                b64 = body["data"]["attributes"]["contents"]
                h = make_hugr_data(hugr_id, body["data"]["attributes"]["name"], proj_id, b64)
                return HTTP.Response(201, hdrs, JSON.json(Dict("data" => h, "included" => [make_project_data(proj_id, "lb")])))
            elseif req.method == "POST" && uri.path == "/api/jobs/v1beta3"
                j = make_job_data(job_id, proj_id, "SUBMITTED")
                return HTTP.Response(202, hdrs, JSON.json(Dict("data" => j, "included" => [make_project_data(proj_id, "lb")])))
            elseif req.method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id/attributes/status"
                poll_n[] += 1
                st = poll_n[] == 1 ? "RUNNING" : "COMPLETED"
                return HTTP.Response(200, hdrs, JSON.json(Dict("status" => st, "message" => st)))
            elseif req.method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
                item = Dict(
                    "program_id"  => string(hugr_id),
                    "result_id"   => string(res_id),
                    "result_type" => "QSYS",
                    "item_id"     => 1,
                    "status"      => Dict("status" => "COMPLETED", "message" => "ok")
                )
                j = make_job_data(job_id, proj_id, "COMPLETED"; items = [item])
                return HTTP.Response(200, hdrs, JSON.json(Dict("data" => j, "included" => [make_project_data(proj_id, "lb")])))
            elseif req.method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id"
                if get(q, "chunk_number", "0") == "0"
                    body = Dict(
                        "data" => Dict(
                            "id"   => string(res_id),
                            "type" => "partialqsysresult",
                            "attributes" => Dict("results" => [[["b", 0]], [["b", 1]]]),
                            "relationships" => Dict("program" => Dict("data" => Dict("id" => string(hugr_id), "type" => "hugr")))
                        ),
                        "included" => Any[]
                    )
                    return HTTP.Response(200, hdrs, JSON.json(body))
                end
                return HTTP.Response(404, hdrs, JSON.json(Dict("error" => "done")))
            end
            return HTTP.Response(404, hdrs, JSON.json(Dict("error" => "nope")))
        end

        srv = HTTP.serve!(handler, "127.0.0.1", 0; verbose = false)
        try
            port = HTTP.port(srv)
            cfg = NexusConfig(;
                protocol = "http", domain = "127.0.0.1",
                port = Int(port), verify_ssl = false, store_tokens = false
            )
            client = NexusClient(;
                config        = cfg,
                access_token  = "lb-stale",
                refresh_token = "lb-oat",
                load_tokens   = false
            )
            with_client(client) do
                proj = create_project("lb")
                with_project(proj) do
                    res = execute(
                        env_bytes, 2, HeliosConfig(; system_name = "Helios-1E");
                        name     = "lb-bell",
                        sleep_fn = _ -> nothing
                    )
                    @test saw_refresh[] == true
                    @test client.access_token == "lb-fresh"
                    @test poll_n[] == 2
                    @test bitstring_counts(res, "b") == Dict("0" => 1, "1" => 1)
                end
            end
        finally
            close(srv)
        end
    end

    @testset "Tables, df() & Submodules" begin
        dev = Device("Quantinuum", "H2-1E <beta>&\"1\"", true, Dict{String,Any}())
        proj = ProjectRef(
            uuid4(), Annotations(; name = "p-tab", description = "desc"),
            nothing, false
        )
        href = HUGRRef(uuid4(), Annotations(; name = "h-tab"), proj)
        st = JobStatus(COMPLETED, "ok", nothing, nothing, nothing, nothing, nothing, nothing, nothing, nothing, 2.5)
        job = ExecuteJobRef(uuid4(), Annotations(; name = "j-tab"), COMPLETED, "ok", st, proj, nothing)

        # to_row / to_table / df on non-empty & empty typed vectors
        @test to_row(dev).device_name == "H2-1E <beta>&\"1\""
        @test length(to_table([dev])) == 1
        @test length(to_table(st)) == 1

        t_dev = df([dev])
        @test length(t_dev) == 1
        @test !isempty(t_dev)
        @test t_dev.backend_name == ["Quantinuum"]
        @test propertynames(t_dev) == (:device_name, :backend_name, :nexus_hosted)
        @test_throws ArgumentError t_dev.nonexistent

        plain = sprint(show, MIME("text/plain"), t_dev)
        @test occursin("device_name", plain)
        @test occursin("Quantinuum", plain)

        html = sprint(show, MIME("text/html"), t_dev)
        @test occursin("<table>", html)
        @test occursin("&lt;beta&gt;&amp;&quot;1&quot;", html)

        # Empty vector preserves schema & renders cleanly
        t_empty = df(Device[])
        @test isempty(t_empty)
        @test t_empty.device_name == Any[]
        @test occursin("(0 rows)", sprint(show, MIME("text/plain"), t_empty))
        @test occursin("(0 rows)", sprint(show, MIME("text/html"), t_empty))
        @test occursin("<th>device_name</th>", sprint(show, MIME("text/html"), Device[]))

        @test propertynames(df(ProjectRef[])) ==
            (:name, :description, :id, :archived, :created, :modified)
        @test propertynames(df([href])) ==
            (:name, :description, :id, :project, :created, :modified)
        @test propertynames(df([job])) ==
            (:name, :job_type, :status, :message, :cost, :id, :project, :created)
        @test propertynames(df(st)) ==
            (:status, :message, :cost, :queue_position, :error_detail)

        # Friendly issuer symbol expansion + submodule forwarding
        seen_url = Ref("")
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )
        tr = (method, url, headers, body) -> begin
            seen_url[] = url
            if occursin("/api/v5/available_devices", url)
                return json_resp(
                    200,
                    [
                        Dict(
                            "is_local" => false,
                            "backend_info_list" => [
                                Dict("name" => "QuantinuumBackend", "device_name" => "H2-1")
                            ]
                        )
                    ]
                )
            elseif occursin("/api/auth/tokens", url) || endswith(url, "/auth/tokens")
                return json_resp(200, Dict("token_status" => Dict("ttl" => 99999)))
            elseif occursin("/api/jobs/v1beta3/", url)
                return json_resp(200, Dict("status" => "COMPLETED", "message" => "done"))
            elseif occursin("/api/projects/v1beta2", url)
                return json_resp(200, Dict("data" => [make_project_data(proj.id, "p-tab")], "links" => Dict("next" => nothing)))
            elseif occursin("/api/hugr/v1beta2", url)
                return json_resp(201, Dict("data" => make_hugr_data(href.id, "h", proj.id, base64encode(Vector{UInt8}(codeunits("HUGRiHJv)@x")))), "included" => [make_project_data(proj.id, "p-tab")]))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        cl = NexusClient(; config = cfg, access_token = "t", refresh_token = "o", transport = tr, load_tokens = false)

        devs = QNexus.devices.get_all(; issuers = [:quantinuum], client = cl)
        @test length(devs) == 1
        @test occursin("backend=QuantinuumConfig", seen_url[])
        @test_throws ArgumentError list_devices(; issuers = [:unknown], client = cl)

        @test QNexus.auth.is_logged_in(; client = cl) == true
        @test QNexus.projects.get_or_create("p-tab"; client = cl).id == proj.id
        @test QNexus.hugr.upload(Vector{UInt8}(codeunits("HUGRiHJv)@x")); name = "h", project = proj, client = cl).id == href.id
        @test QNexus.jobs.status(job; client = cl).status == COMPLETED
        QNexus.context.with_project(proj) do
            @test QNexus.context.get_active_project() === proj
        end
    end

    @testset "Auto Config Inheritance & Default Sort" begin
        proj_id = uuid4()
        hugr_id = uuid4()
        job_id  = uuid4()
        proj = ProjectRef(proj_id, Annotations(; name = "p-auto"), nothing, false)
        href = HUGRRef(hugr_id, Annotations(; name = "h-auto"), proj)
        last_body = Ref{Any}(nothing)
        seen_urls = String[]

        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )
        tr = (method, url, headers, body) -> begin
            push!(seen_urls, url)
            if method == "POST" && occursin("/api/jobs/v1beta3", url)
                last_body[] = JSON.parse(String(copy(body)))
                return json_resp(
                    202,
                    Dict(
                        "data"     => make_job_data(job_id, proj_id, "SUBMITTED"),
                        "included" => [make_project_data(proj_id, "p-auto")]
                    )
                )
            elseif method == "GET" && occursin("/api/jobs/v1beta3", url)
                return json_resp(200, Dict("data" => Any[], "links" => Dict("next" => nothing)))
            elseif method == "GET" && occursin("/api/hugr/v1beta", url)
                return json_resp(200, Dict("data" => Any[], "links" => Dict("next" => nothing)))
            elseif method == "GET" && occursin("/api/projects/v1beta2", url)
                return json_resp(200, Dict("data" => Any[], "links" => Dict("next" => nothing)))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        cl = NexusClient(; config = cfg, access_token = "t", refresh_token = "o", transport = tr, load_tokens = false)

        start_execute_job(href, 10, SeleneConfig(; n_qubits = 6); name = "s1", project = proj, client = cl)
        @test last_body[]["data"]["attributes"]["definition"]["items"][1]["n_qubits"] == 6

        start_execute_job(href, 10, SeleneConfig(; n_qubits = 6); name = "s2", project = proj, n_qubits = 8, client = cl)
        @test last_body[]["data"]["attributes"]["definition"]["items"][1]["n_qubits"] == 8

        hc_emu = HeliosConfig(; system_name = "Helios-1E", emulator_config = HeliosEmulatorConfig(; n_qubits = 12))
        start_execute_job(href, 10, hc_emu; name = "h1", project = proj, client = cl)
        @test last_body[]["data"]["attributes"]["definition"]["items"][1]["n_qubits"] == 12

        start_execute_job(href, 10, HeliosConfig(; system_name = "Helios-1"); name = "h2", project = proj, client = cl)
        @test !haskey(last_body[]["data"]["attributes"]["definition"]["items"][1], "n_qubits")
        @test !haskey(last_body[]["data"]["attributes"]["definition"]["items"][1], "max_cost")

        start_execute_job(href, 10, HeliosConfig(; system_name = "Helios-1", max_cost = 5.0); name = "h3", project = proj, client = cl)
        @test last_body[]["data"]["attributes"]["definition"]["items"][1]["max_cost"] == 5.0

        start_execute_job(href, 10, HeliosConfig(; system_name = "Helios-1", max_cost = 5.0); name = "h4", project = proj, max_cost = 12.5, client = cl)
        @test last_body[]["data"]["attributes"]["definition"]["items"][1]["max_cost"] == 12.5

        qcfg = QuantinuumConfig(; device_name = "H2-1", max_cost = 3.0, user_group = "grp")
        start_execute_job(href, 10, qcfg; name = "q1", project = proj, client = cl)
        @test last_body[]["data"]["attributes"]["definition"]["items"][1]["max_cost"] == 3.0
        @test last_body[]["data"]["attributes"]["definition"]["user_group"] == "grp"

        list_jobs(; project = proj, client = cl)
        list_hugrs(; project = proj, client = cl)
        list_projects(; client = cl)
        sort_hits = filter(u -> occursin("sort=-timestamps.created", u), seen_urls)
        @test length(sort_hits) == 3
    end

    @testset "Security, Auth Deduplication, Retries & Context" begin
        # In-memory login_with_token never writes disk files on 401 refresh
        # and logout does not delete existing disk files
        mktempdir() do fake_home
            withenv("HOME" => fake_home, "NEXUS_MANAGED_TOKENS" => nothing) do
                cfg = NexusConfig(;
                    protocol = "https", domain = "mock.nexus.test",
                    port = 443, store_tokens = true,
                    token_path = "~/.qnx/auth"
                )
                @test QNexus._token_dir(cfg, "refresh_token") ==
                    joinpath(fake_home, ".qnx", "auth")

                # Pre-existing token file permissions & atomic write
                QNexus._write_token(cfg, "refresh_token", "disk-oat")
                tok_file = joinpath(fake_home, ".qnx", "auth", "token.json")
                if !Sys.iswindows()
                    @test (filemode(tok_file) & 0o777) == 0o600
                    @test (filemode(dirname(tok_file)) & 0o777) == 0o700
                end

                refresh_hits = Ref(0)
                tr = (method, url, headers, body) -> begin
                    uri = URIs.URI(url)
                    if method == "POST" && uri.path == "/auth/tokens/refresh"
                        refresh_hits[] += 1
                        return json_resp(
                            200, Dict("ok" => true);
                            headers = [
                                "Set-Cookie" => "myqos_id=mem-id-$(refresh_hits[])",
                                "Set-Cookie" => "myqos_oat=mem-oat-$(refresh_hits[])"
                            ]
                        )
                    elseif method == "GET" && uri.path == "/auth/tokens"
                        cookie = QNexus._header_value(headers, "cookie")
                        if cookie !== nothing && occursin("myqos_id=mem-id-1", cookie)
                            return json_resp(401, Dict("error" => "expired"))
                        end
                        return json_resp(
                            200, Dict("token_status" => Dict("ttl" => 7200))
                        )
                    end
                    return json_resp(404, Dict("error" => "nope"))
                end

                cl = NexusClient(; config = cfg, transport = tr, load_tokens = false)
                login_with_token("mem-oat-0"; client = cl)
                @test cl.in_memory_tokens == true
                @test cl.access_token == "mem-id-1"
                @test cl.refresh_token == "mem-oat-1"
                # Disk file untouched
                @test QNexus._read_token(cfg, "refresh_token") == "disk-oat"

                # Trigger 401 refresh; still must not touch disk
                @test get_token_expiry(; client = cl) == 7200
                @test cl.access_token == "mem-id-2"
                @test cl.refresh_token == "mem-oat-2"
                @test QNexus._read_token(cfg, "refresh_token") == "disk-oat"
                @test !isfile(joinpath(fake_home, ".qnx", "auth", "id.json"))

                # Logout leaves disk token intact for in-memory sessions
                logout(; client = cl)
                @test QNexus._read_token(cfg, "refresh_token") == "disk-oat"
                @test cl.in_memory_tokens == false

                # Missing myqos_id cookie on login_with_token throws
                bad_tr = (m, u, h, b) -> json_resp(200, Dict("ok" => true))
                bad_cl = NexusClient(;
                    config = cfg, transport = bad_tr, load_tokens = false
                )
                @test_throws AuthenticationError login_with_token(
                    "oat-bad"; client = bad_cl
                )
            end
        end

        # Concurrent 401 refresh deduplication
        refresh_count = Ref(0)
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false, max_retries = 2,
            retry_backoff = 0.01
        )
        dedup_tr = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            if method == "POST" && uri.path == "/auth/tokens/refresh"
                sleep(0.05)
                refresh_count[] += 1
                return json_resp(
                    200, Dict("ok" => true);
                    headers = ["Set-Cookie" => "myqos_id=fresh-dedup"]
                )
            elseif method == "GET" && uri.path == "/auth/tokens"
                cookie = QNexus._header_value(headers, "cookie")
                if cookie !== nothing && occursin("myqos_id=stale-dedup", cookie)
                    sleep(0.02)
                    return json_resp(401, Dict("error" => "expired"))
                end
                return json_resp(200, Dict("token_status" => Dict("ttl" => 1000)))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        dedup_cl = NexusClient(;
            config = cfg, access_token = "stale-dedup",
            refresh_token = "oat-dedup", transport = dedup_tr,
            load_tokens = false, in_memory_tokens = true
        )
        tasks = [@async get_token_expiry(; client = dedup_cl) for _ in 1:5]
        @test all(fetch(t) == 1000 for t in tasks)
        @test refresh_count[] == 1

        # Transient retry on GET (429 Retry-After + 503 + EOFError)
        # and no retry on POST by default
        get_attempts = Ref(0)
        post_attempts = Ref(0)
        slept = Float64[]
        retry_tr = (method, url, headers, body) -> begin
            if method == "GET"
                get_attempts[] += 1
                if get_attempts[] == 1
                    return json_resp(
                        429, Dict("error" => "slow");
                        headers = ["Retry-After" => "1.5"]
                    )
                elseif get_attempts[] == 2
                    throw(EOFError())
                end
                return json_resp(200, Dict("ok" => true))
            elseif method == "POST"
                post_attempts[] += 1
                return json_resp(503, Dict("error" => "down"))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        retry_cl = NexusClient(;
            config = cfg, access_token = "tok", refresh_token = "oat",
            transport = retry_tr, load_tokens = false
        )
        resp = request_json(
            retry_cl, "GET", "/test"; retry_sleep_fn = s -> push!(slept, s)
        )
        @test resp.status == 200
        @test get_attempts[] == 3
        @test slept[1] == 1.5
        @test length(slept) == 2

        post_resp = request_json(
            retry_cl, "POST", "/test"; body = Dict("a" => 1),
            retry_sleep_fn = s -> push!(slept, s)
        )
        @test post_resp.status == 503
        @test post_attempts[] == 1

        # Config validation & env vars
        @test_throws ArgumentError NexusConfig(; connect_timeout = 0)
        @test_throws ArgumentError NexusConfig(; read_timeout = -1)
        @test_throws ArgumentError NexusConfig(; max_retries = -1)
        @test_throws ArgumentError NexusConfig(; retry_backoff = -0.1)
        withenv(
            "NEXUS_CONNECT_TIMEOUT_SECONDS" => "12.5",
            "NEXUS_READ_TIMEOUT_SECONDS"    => "45",
            "NEXUS_MAX_RETRIES"             => "4",
            "NEXUS_RETRY_BACKOFF_SECONDS"   => "0.25"
        ) do
            ec = NexusConfig()
            @test ec.connect_timeout == 12.5
            @test ec.read_timeout == 45.0
            @test ec.max_retries == 4
            @test ec.retry_backoff == 0.25
        end

        # OAuth lowercase authorization_pending & slow_down
        dev_polls = Ref(0)
        dev_slept = Float64[]
        dev_tr = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            if uri.path == "/auth/device/device_authorization"
                return json_resp(
                    200,
                    Dict(
                        "user_code" => "X", "device_code" => "Y",
                        "verification_uri_complete" => "https://example.test",
                        "expires_in" => 60, "interval" => 2
                    )
                )
            elseif uri.path == "/auth/device/token"
                dev_polls[] += 1
                if dev_polls[] == 1
                    return json_resp(400, Dict("error" => "authorization_pending"))
                elseif dev_polls[] == 2
                    return json_resp(400, Dict("error" => "slow_down"))
                end
                return json_resp(
                    200, Dict("refresh_token" => "oat-s", "access_token" => "id-s")
                )
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        dev_cl = NexusClient(;
            config = cfg, transport = dev_tr, load_tokens = false
        )
        redirect_stdout(devnull) do
            login(;
                force = true, open_browser = false,
                poll_fn = s -> push!(dev_slept, s), client = dev_cl
            )
        end
        @test dev_slept == [2.0, 2.0, 7.0]

        # Context helpers
        set_active_scope!("user")
        set_target_region!(nothing)
        @test get_active_scope() == "user"
        @test get_target_region() === nothing
        @test get_active_batch_id() === nothing
        with_scope("org_admin") do
            @test get_active_scope() == "org_admin"
            with_target_region(:sg) do
                @test get_target_region() == "sg"
            end
            @test get_target_region() === nothing
        end
        @test get_active_scope() == "user"
        p_ctx = ProjectRef(uuid4(), Annotations(; name = "ctx"), nothing, false)
        with_context(;
            project = p_ctx, properties = Dict("k" => "v"),
            scope = "team", target_region = "us"
        ) do
            @test get_active_project() === p_ctx
            @test get_active_scope() == "team"
            @test get_target_region() == "us"
            @test QNexus._merge_properties(nothing) == Dict{String,Any}("k" => "v")
        end
    end

    @testset "Datetime TZ, PATCH Preservation, Filters & Escaping" begin
        @test QNexus._parse_datetime("2026-10-23T20:00:00+08:00") ==
            DateTime(2026, 10, 23, 12, 0, 0)
        @test QNexus._parse_datetime("2026-10-23T07:00:00-05:00") ==
            DateTime(2026, 10, 23, 12, 0, 0)
        @test QNexus._parse_datetime("2026-10-23T20:00:00+0530") ==
            DateTime(2026, 10, 23, 14, 30, 0)
        @test QNexus._parse_datetime("2026-10-23T12:00:00.123456Z") ==
            DateTime(2026, 10, 23, 12, 0, 0, 123)

        # Property filter escaping
        @test QNexus._format_property_filter("tag", "a\"b\\c") ==
            "(tag,\"a\\\"b\\\\c\")"

        proj_id = uuid4()
        hugr_id = uuid4()
        proj_body = Ref{Any}(nothing)
        patch_proj_body = Ref{Any}(nothing)
        patch_hugr_body = Ref{Any}(nothing)
        seen_urls = String[]
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )
        tr = (method, url, headers, body) -> begin
            push!(seen_urls, url)
            uri = URIs.URI(url)
            b = isempty(body) ? nothing : JSON.parse(String(copy(body)))
            if method == "POST" && uri.path == "/api/projects/v1beta2"
                proj_body[] = b
                return json_resp(
                    201, Dict("data" => make_project_data(proj_id, "p"))
                )
            elseif method == "PATCH" && uri.path == "/api/projects/v1beta2/$proj_id"
                patch_proj_body[] = b
                return json_resp(
                    200, Dict("data" => make_project_data(proj_id, "p"; archived = true))
                )
            elseif method == "PATCH" && uri.path == "/api/hugr/v1beta/$hugr_id"
                patch_hugr_body[] = b
                return json_resp(
                    200,
                    Dict(
                        "data" => make_hugr_data(
                            hugr_id, "h2", proj_id,
                            base64encode(Vector{UInt8}(codeunits("HUGRiHJv)@x")))
                        ),
                        "included" => [make_project_data(proj_id, "p")]
                    )
                )
            elseif method == "GET" && uri.path == "/api/projects/v1beta2"
                return json_resp(
                    200, Dict("data" => Any[], "links" => Dict("next" => nothing))
                )
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3"
                return json_resp(
                    200, Dict("data" => Any[], "links" => Dict("next" => nothing))
                )
            elseif method == "GET" && occursin("/api/machines/v1beta/", uri.path)
                return json_resp(200, Dict("state" => "online"))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        cl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = tr, load_tokens = false
        )

        # create_project merges with_properties
        proj = with_properties(Dict("env" => "hpc")) do
            create_project("p"; properties = Dict("step" => 1), client = cl)
        end
        @test proj_body[]["data"]["attributes"]["properties"] ==
            Dict("env" => "hpc", "step" => 1)

        # update_project omits unset fields
        update_project(proj; name = "new-name", client = cl)
        @test patch_proj_body[]["data"]["attributes"] == Dict("name" => "new-name")

        # update_hugr preserves existing properties
        href = HUGRRef(
            hugr_id,
            Annotations(; name = "h1", properties = Dict("keep" => "yes")),
            proj
        )
        update_hugr(href; name = "h2", client = cl)
        @test patch_hugr_body[]["data"]["attributes"]["properties"] ==
            Dict("keep" => "yes")

        # list_projects & list_jobs accept properties filter
        list_projects(; properties = Dict("team" => "hpc"), client = cl)
        list_jobs(; properties = Dict("run" => 7), client = cl)
        @test count(u -> occursin("filter%5Bproperties%5D=", u), seen_urls) == 2

        # device_status escapes path segments
        device_status("dev/with space"; client = cl)
        @test any(u -> occursin("dev%2Fwith%20space/status", u), seen_urls)
    end

    @testset "Estimate Cost, Incomplete Execute, Batch, Async, Stream & Checkpoints" begin
        proj_id = uuid4()
        hugr_id = uuid4()
        job_id  = uuid4()
        res_id1 = uuid4()
        res_id2 = uuid4()
        proj = ProjectRef(proj_id, Annotations(; name = "p-hpc"), nothing, false)
        href1 = HUGRRef(hugr_id, Annotations(; name = "h1"), proj)
        sample_env = Vector{UInt8}(codeunits("HUGRiHJv)@auto"))
        uploaded_hugrs = Ref(0)
        submitted_bodies = Any[]
        stream_poll = Ref(0)

        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )
        tr = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            q = URIs.queryparams(uri)
            b = isempty(body) ? nothing : JSON.parse(String(copy(body)))
            if method == "POST" && uri.path == "/api/hugr/v1beta2"
                uploaded_hugrs[] += 1
                return json_resp(
                    201,
                    Dict(
                        "data" => make_hugr_data(
                            hugr_id, b["data"]["attributes"]["name"],
                            proj_id, b["data"]["attributes"]["contents"]
                        ),
                        "included" => [make_project_data(proj_id, "p-hpc")]
                    )
                )
            elseif method == "POST" && uri.path == "/api/jobs/v1beta3"
                push!(submitted_bodies, b)
                return json_resp(
                    202,
                    Dict(
                        "data" => make_job_data(job_id, proj_id, "SUBMITTED"),
                        "included" => [make_project_data(proj_id, "p-hpc")]
                    )
                )
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id/attributes/status"
                if uri.query == "" || occursin("scope=", uri.query)
                    stream_poll[] += 1
                end
                st = stream_poll[] < 2 ? "RUNNING" : "COMPLETED"
                return json_resp(200, Dict("status" => st, "message" => st))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
                item1 = Dict(
                    "program_id"  => string(hugr_id),
                    "result_id"   => string(res_id1),
                    "result_type" => "QSYS",
                    "item_id"     => 1,
                    "status"      => Dict(
                        "status" => "COMPLETED", "message" => "ok",
                        "cost" => 1.5, "cost_confidence" => 0.9
                    )
                )
                item2 = if stream_poll[] < 2
                    Dict(
                        "program_id" => string(hugr_id),
                        "item_id"    => 2,
                        "status"     => Dict("status" => "RUNNING", "message" => "busy")
                    )
                else
                    Dict(
                        "program_id"  => string(hugr_id),
                        "result_id"   => string(res_id2),
                        "result_type" => "QSYS",
                        "item_id"     => 2,
                        "status"      => Dict(
                            "status" => "COMPLETED", "message" => "ok",
                            "cost" => 2.0, "cost_confidence" => 0.95
                        )
                    )
                end
                return json_resp(
                    200,
                    Dict(
                        "data" => make_job_data(
                            job_id, proj_id, stream_poll[] < 2 ? "RUNNING" : "COMPLETED";
                            items = [item1, item2], cost = 3.5
                        ),
                        "included" => [make_project_data(proj_id, "p-hpc")]
                    )
                )
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id1"
                if get(q, "chunk_number", "0") == "0"
                    return json_resp(
                        200,
                        Dict(
                            "data" => Dict(
                                "id" => string(res_id1), "type" => "partialqsysresult",
                                "attributes" => Dict("results" => [[["c", 0]]])
                            )
                        )
                    )
                end
                return json_resp(404, Dict("error" => "done"))
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id2"
                if get(q, "chunk_number", "0") == "0"
                    return json_resp(
                        200,
                        Dict(
                            "data" => Dict(
                                "id" => string(res_id2), "type" => "partialqsysresult",
                                "attributes" => Dict("results" => [[["c", 1]]])
                            )
                        )
                    )
                end
                return json_resp(404, Dict("error" => "done"))
            end
            return json_resp(404, Dict("error" => "unhandled $method $(uri.path)"))
        end
        cl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = tr, load_tokens = false
        )

        # estimate_cost auto-uploads raw HUGR bytes
        stream_poll[] = 10
        cc = estimate_cost(
            sample_env, 100; project = proj, poll_interval = 0.0, client = cl
        )
        @test uploaded_hugrs[] == 1
        @test cc == [(1.5, 0.9), (2.0, 0.95)]

        # execute(...; allow_incomplete = true) returns IncompleteJobItemRef
        stream_poll[] = 0
        inc_res = execute(
            [href1, href1], [10, 10], HeliosConfig(; system_name = "Helios-1E");
            name = "inc", project = proj, allow_incomplete = true,
            sleep_fn = _ -> nothing, client = cl
        )
        @test length(inc_res) == 2
        @test all(r -> r isa QsysResult, inc_res)

        # Direct job_results with allow_incomplete returning IncompleteJobItemRef
        stream_poll[] = 0
        j_inc = start_execute_job(
            [href1, href1], 10, HeliosConfig(; system_name = "Helios-1E");
            name = "inc-direct", project = proj, client = cl
        )
        jrefs_inc = job_results(j_inc; allow_incomplete = true, client = cl)
        @test jrefs_inc[1] isa ExecutionResultRef
        @test jrefs_inc[2] isa IncompleteJobItemRef

        # Direct call returning IncompleteJobItemRef without waiting
        stream_poll[] = 10
        job = start_execute_job(
            [href1, href1], 10, HeliosConfig(; system_name = "Helios-1E");
            name = "st-job", project = proj, client = cl
        )
        streamed = collect(stream_results(job; sleep_fn = _ -> nothing, client = cl))
        @test length(streamed) == 2
        @test streamed[1][1] == 1 && QNexus.bitstring_counts(streamed[1][2], "c") == Dict("0" => 1)
        @test streamed[2][1] == 2 && QNexus.bitstring_counts(streamed[2][2], "c") == Dict("1" => 1)

        # with_batch injects attempt_batching, batch_id, max_batch_cost
        explicit_bid = uuid4()
        with_batch(; max_batch_cost = 50.0) do bid
            start_execute_job(
                href1, 10, HeliosConfig(; system_name = "Helios-1");
                name = "b1", project = proj, client = cl
            )
            bc1 = submitted_bodies[end]["data"]["attributes"]["definition"]["backend_config"]
            @test bc1["attempt_batching"] == true
            @test bc1["batch_id"] == string(bid)
            @test bc1["max_batch_cost"] == 50.0

            # QuantinuumConfig inherits batch too
            start_execute_job(
                href1, 10, QuantinuumConfig(; device_name = "H2-1");
                name = "b2", project = proj, client = cl
            )
            bc2 = submitted_bodies[end]["data"]["attributes"]["definition"]["backend_config"]
            @test bc2["attempt_batching"] == true
            @test bc2["batch_id"] == string(bid)

            # Explicit batch_id is not overridden
            start_execute_job(
                href1, 10,
                HeliosConfig(; system_name = "Helios-1", batch_id = explicit_bid);
                name = "b3", project = proj, client = cl
            )
            bc3 = submitted_bodies[end]["data"]["attributes"]["definition"]["backend_config"]
            @test bc3["batch_id"] == string(explicit_bid)
        end

        # execute_async preserves task-local client & project
        stream_poll[] = 10
        task = with_client(cl) do
            with_project(proj) do
                execute_async(
                    href1, 10, HeliosConfig(; system_name = "Helios-1E");
                    name = "async-run", sleep_fn = _ -> nothing
                )
            end
        end
        async_res = fetch(task)
        @test async_res isa QsysResult

        # Checkpointing & resume_job
        mktempdir() do dir
            ckpt = joinpath(dir, "job.json")
            manifest = joinpath(dir, "jobs.json")
            save_job_ref(ckpt, job; metadata = Dict("step" => 3))
            loaded = load_job_ref(ckpt)
            @test loaded.id == job.id
            @test loaded.project.id == proj.id
            @test loaded.annotations.name == job.annotations.name

            save_job_manifest(manifest, [job])
            mloaded = load_job_manifest(manifest)
            @test length(mloaded) == 1 && mloaded[1].id == job.id

            stream_poll[] = 10
            resumed_ref = resume_job(ckpt; wait = false, download = false, client = cl)
            @test resumed_ref isa ExecuteJobRef && resumed_ref.id == job.id

            resumed_res = resume_job(ckpt; sleep_fn = _ -> nothing, client = cl)
            @test length(resumed_res) == 2
            @test all(r -> r isa QsysResult, resumed_res)
        end
    end

    @testset "Circuits, Compile Jobs, WASM & GPU Decoders" begin
        proj_id = uuid4()
        circ_id = uuid4()
        comp_id = uuid4()
        cjob_id = uuid4()
        wasm_id = uuid4()
        gpu_id  = uuid4()
        proj = ProjectRef(proj_id, Annotations(; name = "p-ext"), nothing, false)
        wasm_bytes = vcat(WASM_MAGIC, UInt8[0x01, 0x00, 0x00, 0x00])
        circ_dict = Dict("qubits" => Any[], "bits" => Any[], "commands" => Any[])
        gpu_yaml = "decoders:\n  - id: 0\n    type: nv-qldpc-decoder\n"
        last_exec_def = Ref{Any}(nothing)
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )

        make_ann_obj = (typ, id, nm, contents) -> Dict(
            "type" => typ, "id" => string(id),
            "attributes" => Dict(
                "name" => nm, "properties" => Dict("orig" => true),
                "contents" => contents, "timestamps" => SAMPLE_TS
            ),
            "relationships" => Dict(
                "project" => Dict(
                    "data" => Dict("id" => string(proj_id), "type" => "project")
                )
            )
        )

        tr = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            b = isempty(body) ? nothing : JSON.parse(String(copy(body)))
            # Circuits
            if method == "POST" && uri.path == "/api/circuits/v1beta2"
                return json_resp(
                    201,
                    Dict(
                        "data" => make_ann_obj("circuit", circ_id, "c1", circ_dict),
                        "included" => [make_project_data(proj_id, "p-ext")]
                    )
                )
            elseif method == "GET" && uri.path == "/api/circuits/v1beta2"
                return json_resp(
                    200,
                    Dict(
                        "data" => [make_ann_obj("circuit", circ_id, "c1", circ_dict)],
                        "links" => Dict("next" => nothing)
                    )
                )
            elseif method == "GET" && uri.path == "/api/circuits/v1beta2/$comp_id"
                return json_resp(
                    200,
                    Dict("data" => make_ann_obj("circuit", comp_id, "c1-opt", circ_dict))
                )
            elseif method == "GET" && uri.path == "/api/circuits/v1beta2/$circ_id"
                return json_resp(
                    200,
                    Dict("data" => make_ann_obj("circuit", circ_id, "c1", circ_dict))
                )
            elseif method == "PATCH" && uri.path == "/api/circuits/v1beta2/$circ_id"
                @test b["data"]["attributes"]["properties"]["orig"] == true
                return json_resp(
                    200,
                    Dict("data" => make_ann_obj("circuit", circ_id, "c1-u", circ_dict))
                )
            # WASM
            elseif method == "POST" && uri.path == "/api/wasm_modules/v1beta"
                return json_resp(
                    201,
                    Dict(
                        "data" => make_ann_obj(
                            "wasm_module", wasm_id, "w1", base64encode(wasm_bytes)
                        )
                    )
                )
            elseif method == "GET" && uri.path == "/api/wasm_modules/v1beta/$wasm_id"
                return json_resp(
                    200,
                    Dict(
                        "data" => make_ann_obj(
                            "wasm_module", wasm_id, "w1", base64encode(wasm_bytes)
                        )
                    )
                )
            # GPU decoder configs
            elseif method == "POST" && uri.path == "/api/gpu_decoder_configs/v1beta"
                return json_resp(
                    201,
                    Dict(
                        "data" => make_ann_obj("gpu_decoder_config", gpu_id, "g1", gpu_yaml)
                    )
                )
            elseif method == "GET" && uri.path == "/api/gpu_decoder_configs/v1beta/$gpu_id"
                return json_resp(
                    200,
                    Dict(
                        "data" => make_ann_obj("gpu_decoder_config", gpu_id, "g1", gpu_yaml)
                    )
                )
            # Jobs (compile + execute with wasm/gpu refs)
            elseif method == "POST" && uri.path == "/api/jobs/v1beta3"
                jtype = b["data"]["attributes"]["job_type"]
                if jtype == "compile"
                    @test b["data"]["attributes"]["definition"]["job_definition_type"] ==
                        "compile_job_definition"
                    return json_resp(
                        202,
                        Dict("data" => make_job_data(cjob_id, proj_id, "SUBMITTED"; job_type = "compile"))
                    )
                end
                last_exec_def[] = b["data"]["attributes"]["definition"]
                return json_resp(
                    202,
                    Dict("data" => make_job_data(uuid4(), proj_id, "SUBMITTED"))
                )
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$cjob_id/attributes/status"
                return json_resp(200, Dict("status" => "COMPLETED", "message" => "ok"))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$cjob_id"
                item = Dict(
                    "program_id"          => string(circ_id),
                    "result_id"           => string(uuid4()),
                    "compiled_circuit_id" => string(comp_id),
                    "item_id"             => 1,
                    "status"              => Dict("status" => "COMPLETED", "message" => "ok")
                )
                return json_resp(
                    200,
                    Dict(
                        "data" => make_job_data(
                            cjob_id, proj_id, "COMPLETED";
                            items = [item], job_type = "compile"
                        )
                    )
                )
            end
            return json_resp(404, Dict("error" => "nope $method $(uri.path)"))
        end
        cl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = tr, load_tokens = false
        )

        # Circuits + compile_circuit
        cref = upload_circuit(circ_dict; name = "c1", project = proj, client = cl)
        @test cref.id == circ_id
        @test length(list_circuits(; project = proj, client = cl)) == 1
        @test download_circuit(cref; client = cl) == circ_dict
        @test update_circuit(cref; name = "c1-u", client = cl).annotations.name == "c1-u"

        compiled = compile_circuit(
            cref, QuantinuumConfig(; device_name = "H2-1E");
            name = "opt", project = proj, sleep_fn = _ -> nothing, client = cl
        )
        @test compiled isa CircuitRef && compiled.id == comp_id

        # WASM & GPU decoders + execute wiring
        @test_throws ArgumentError upload_wasm(UInt8[1, 2, 3]; name = "bad", project = proj, client = cl)
        wref = upload_wasm(wasm_bytes; name = "w1", project = proj, client = cl)
        @test download_wasm_bytes(wref; client = cl) == wasm_bytes
        gref = upload_gpu_decoder_config(gpu_yaml; name = "g1", project = proj, client = cl)
        @test download_gpu_decoder_config(gref; client = cl) == gpu_yaml

        start_execute_job(
            compiled, 100, HeliosConfig(; system_name = "Helios-1");
            name = "qec", project = proj,
            wasm_module = wref, gpu_decoder_config = gref, client = cl
        )
        @test last_exec_def[]["wasm_module_id"] == string(wasm_id)
        @test last_exec_def[]["gpu_decoder_config_id"] == string(gpu_id)

        # Submodule aliases
        @test QNexus.circuits.get(; id = circ_id, client = cl).id == circ_id
        @test QNexus.wasm_modules.get(; id = wasm_id, client = cl).id == wasm_id
        @test QNexus.gpu_decoder_configs.get(; id = gpu_id, client = cl).id == gpu_id
    end

    @testset "Result Stats, Post-Selection, Tables.jl, DataFramesExt & Aqua" begin
        # Missing tags, last_only, deterministic register ordering
        s1 = QsysShot(Pair{String,Any}[
            "c0" => 0, "c1" => 0, "flag" => 0, "v" => 1.0, "v" => 3.0
        ])
        s2 = QsysShot(Pair{String,Any}["c0" => 1, "flag" => 1])  # missing c1
        s3 = QsysShot(Pair{String,Any}[
            "c0" => 1, "c1" => 1, "flag" => 0, "v" => 5.0
        ])
        res = QsysResult([s1, s2, s3])

        @test bitstring_counts(res, ["c0", "c1"]) == Dict("00" => 1, "11" => 1)
        @test_throws ArgumentError bitstring_counts(
            res, ["c0", "c1"]; skip_missing = false
        )
        @test counts(res, "v") == Dict{Any,Int}(1.0 => 1, 3.0 => 1, 5.0 => 1)
        @test counts(res, "v"; last_only = true) == Dict{Any,Int}(3.0 => 1, 5.0 => 1)
        @test mean_result(res, "v") == 3.0
        @test mean_result(res, "v"; last_only = true) == 4.0

        kept = filter_shots(s -> as_dict(s)["flag"] == 0, res)
        @test length(kept) == 2

        mu_z, se_z = z_expectation_stderr(kept, "c0")
        @test mu_z == 0.0
        @test se_z ≈ 1.0

        mu_m, se_m = mean_result_stderr(res, "v"; last_only = true)
        @test mu_m == 4.0
        @test se_m ≈ 1.0

        e, se_e = pauli_expectation([0.5 => kept, -1.5 => kept], "c0")
        @test e == 0.0
        @test se_e ≈ sqrt(0.5^2 + 1.5^2)

        # Deterministic register order: later entry wins
        @test to_register_bits(QsysShot(["r" => [0, 0], "r[1]" => 1])) ==
            Dict("r" => "01")

        # Unicode & newline formatting in NexusTable
        dev_uni = Device(
            "Quantinuum", "αβγ\n" * repeat("x", 100), true, Dict{String,Any}()
        )
        plain_uni = sprint(show, MIME("text/plain"), df([dev_uni]))
        @test !occursin("\n\n", plain_uni)
        @test occursin("…", plain_uni)
        @test length(split(plain_uni, '\n')) == 3

        # QNexusTablesExt & QNexusDataFramesExt
        t_dev = df([dev_uni])
        @test Tables.istable(typeof(t_dev))
        @test Tables.columnnames(t_dev) == (:device_name, :backend_name, :nexus_hosted)
        @test Tables.getcolumn(t_dev, 2) == ["Quantinuum"]
        @test length(Tables.rows(t_dev)) == 1
        df_dev = DataFrame(t_dev)
        @test size(df_dev) == (1, 3)
        @test size(DataFrame(Device[])) == (0, 3)

        @test Tables.istable(typeof(res))
        @test :c0 in Tables.columnnames(res)
        @test Tables.getcolumn(res, :c1) == Any[0, nothing, 1]
        df_qsys = DataFrame(res)
        @test nrow(df_qsys) == 3

        # Aqua quality assurance
        Aqua.test_all(QNexus)
    end

    @testset "Follow-Up Review Regression Tests" begin
        proj_id = uuid4()
        circ_id = uuid4()
        comp_id = uuid4()
        out_cid = uuid4()
        cjob_id = uuid4()
        ejob_id = uuid4()
        hugr_id = uuid4()
        wasm_id = uuid4()
        gpu_id  = uuid4()
        res_id1 = uuid4()
        res_id2 = uuid4()
        proj = ProjectRef(proj_id, Annotations(; name = "p-reg"), nothing, false)
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false, max_retries = 2,
            retry_backoff = 0.0
        )

        # 1. stream_results: single-GET polling, waits for COMPLETED before
        # emitting items that already have result_id while RUNNING, and throws
        # JobError on failed items.
        spoll = Ref(0)
        job_gets = Ref(0)
        status_gets = Ref(0)
        res1_fetches = Ref(0)
        stream_tr = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            q = URIs.queryparams(uri)
            if method == "POST" && uri.path == "/api/jobs/v1beta3"
                return json_resp(202, Dict(
                    "data" => make_job_data(ejob_id, proj_id, "SUBMITTED")
                ))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$ejob_id/attributes/status"
                status_gets[] += 1
                st = spoll[] >= 3 ? "COMPLETED" : "RUNNING"
                return json_resp(200, Dict("status" => st, "message" => st))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$ejob_id"
                job_gets[] += 1
                spoll[] += 1
                if spoll[] == 1
                    item1 = Dict(
                        "program_id" => string(hugr_id), "result_id" => string(res_id1),
                        "result_type" => "QSYS", "item_id" => 1,
                        "status" => Dict("status" => "RUNNING", "message" => "partial")
                    )
                    item2 = Dict(
                        "program_id" => string(hugr_id), "item_id" => 2,
                        "status" => Dict("status" => "QUEUED", "message" => "waiting")
                    )
                    return json_resp(200, Dict(
                        "data" => make_job_data(ejob_id, proj_id, "RUNNING"; items = [item1, item2])
                    ))
                elseif spoll[] == 2
                    item1 = Dict(
                        "program_id" => string(hugr_id), "result_id" => string(res_id1),
                        "result_type" => "QSYS", "item_id" => 1,
                        "status" => Dict("status" => "COMPLETED", "message" => "done")
                    )
                    item2 = Dict(
                        "program_id" => string(hugr_id), "item_id" => 2,
                        "status" => Dict("status" => "RUNNING", "message" => "running")
                    )
                    return json_resp(200, Dict(
                        "data" => make_job_data(ejob_id, proj_id, "RUNNING"; items = [item1, item2])
                    ))
                else
                    item1 = Dict(
                        "program_id" => string(hugr_id), "result_id" => string(res_id1),
                        "result_type" => "QSYS", "item_id" => 1,
                        "status" => Dict("status" => "COMPLETED", "message" => "done")
                    )
                    item2 = Dict(
                        "program_id" => string(hugr_id), "result_id" => string(res_id2),
                        "result_type" => "QSYS", "item_id" => 2,
                        "status" => Dict("status" => "COMPLETED", "message" => "done")
                    )
                    return json_resp(200, Dict(
                        "data" => make_job_data(ejob_id, proj_id, "COMPLETED"; items = [item1, item2])
                    ))
                end
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id1"
                res1_fetches[] += 1
                if get(q, "chunk_number", "0") == "0"
                    return json_resp(200, Dict(
                        "data" => Dict(
                            "id" => string(res_id1), "type" => "partialqsysresult",
                            "attributes" => Dict("results" => [[["c", 0]], [["c", 1]]])
                        )
                    ))
                end
                return json_resp(404, Dict("error" => "done"))
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id2"
                if get(q, "chunk_number", "0") == "0"
                    return json_resp(200, Dict(
                        "data" => Dict(
                            "id" => string(res_id2), "type" => "partialqsysresult",
                            "attributes" => Dict("results" => [[["c", 1]]])
                        )
                    ))
                end
                return json_resp(404, Dict("error" => "done"))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        scl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = stream_tr, load_tokens = false
        )
        ejob = ExecuteJobRef(
            ejob_id, Annotations(; name = "stream-reg", created = DateTime(2026, 10, 23, 12, 0, 0),
                modified = DateTime(2026, 10, 23, 12, 5, 0)),
            RUNNING, "running",
            JobStatus(RUNNING, "running", nothing, nothing, nothing, nothing, nothing, nothing, nothing, nothing, nothing),
            proj, nothing
        )
        items_out = collect(stream_results(ejob; sleep_fn = _ -> nothing, client = scl))
        @test status_gets[] == 0
        @test job_gets[] == 3
        @test res1_fetches[] == 2  # chunk 0 + 404 once (not fetched during RUNNING)
        @test length(items_out) == 2
        @test length(items_out[1][2]) == 2
        @test length(items_out[2][2]) == 1

        # Item finishing in ERROR without result_id raises JobError
        err_tr = (method, url, headers, body) -> begin
            item = Dict(
                "program_id" => string(hugr_id), "item_id" => 1,
                "status" => Dict("status" => "ERROR", "message" => "boom", "error_detail" => "bad gate")
            )
            return json_resp(200, Dict(
                "data" => make_job_data(ejob_id, proj_id, "RUNNING"; items = [item])
            ))
        end
        err_cl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = err_tr, load_tokens = false
        )
        err_thrown = try
            collect(stream_results(ejob; sleep_fn = _ -> nothing, client = err_cl))
            nothing
        catch e
            e
        end
        @test err_thrown isa TaskFailedException
        @test err_thrown.task.exception isa JobError

        # 2. Safe filepath checks: long inline JSON/config strings and NUL bytes
        long_pad = repeat("a", 600)
        long_circ_json = JSON.json(Dict(
            "qubits" => Any[], "bits" => Any[], "commands" => Any[],
            "name" => long_pad
        ))
        @test sizeof(long_circ_json) > 500
        long_yaml = "decoders: [{id: 0, note: \"" * long_pad * "\"}]"
        @test !QNexus._is_existing_filepath(long_circ_json)
        @test !QNexus._is_existing_filepath("bad\0path.hugr")
        @test_throws ArgumentError to_hugr_bytes(long_pad)
        @test_throws ArgumentError to_wasm_bytes("bad\0path.wasm")

        # 3. Compilation wire protocol (/api/compilations/v1beta3) & compile_circuit
        seen_update_queries = Dict{String,String}()
        seen_compile_body = Ref{Any}(nothing)
        page_hits = Ref(0)
        reg_tr = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            b = isempty(body) ? nothing : JSON.parse(String(copy(body)))
            if method == "POST" && uri.path == "/api/circuits/v1beta2"
                return json_resp(201, Dict(
                    "data" => Dict(
                        "type" => "circuit", "id" => string(circ_id),
                        "attributes" => Dict(
                            "name" => b["data"]["attributes"]["name"],
                            "properties" => Dict("p" => 1),
                            "contents" => b["data"]["attributes"]["contents"],
                            "timestamps" => SAMPLE_TS
                        )
                    )
                ))
            elseif method == "POST" && uri.path == "/api/gpu_decoder_configs/v1beta"
                return json_resp(201, Dict(
                    "data" => Dict(
                        "type" => "gpu_decoder_config", "id" => string(gpu_id),
                        "attributes" => Dict(
                            "name" => "g-long", "properties" => Dict(),
                            "contents" => b["data"]["attributes"]["contents"],
                            "timestamps" => SAMPLE_TS
                        )
                    )
                ))
            elseif method == "POST" && uri.path == "/api/jobs/v1beta3"
                seen_compile_body[] = b
                return json_resp(202, Dict(
                    "data" => make_job_data(cjob_id, proj_id, "SUBMITTED"; job_type = "compile")
                ))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$cjob_id/attributes/status"
                return json_resp(200, Dict("status" => "COMPLETED", "message" => "ok"))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$cjob_id"
                item = Dict(
                    "program_id"     => string(circ_id),
                    "compilation_id" => string(comp_id),
                    "item_id"        => 1,
                    "status"         => Dict("status" => "COMPLETED", "message" => "ok")
                )
                return json_resp(200, Dict(
                    "data" => make_job_data(
                        cjob_id, proj_id, "COMPLETED";
                        items = [item], job_type = "compile"
                    )
                ))
            elseif method == "GET" && uri.path == "/api/compilations/v1beta3/$comp_id"
                return json_resp(200, Dict(
                    "data" => Dict(
                        "type" => "compilation", "id" => string(comp_id),
                        "relationships" => Dict(
                            "output_circuit" => Dict(
                                "data" => Dict("type" => "circuit", "id" => string(out_cid))
                            )
                        )
                    ),
                    "included" => [
                        Dict(
                            "type" => "circuit", "id" => string(out_cid),
                            "attributes" => Dict(
                                "name" => "compiled-out", "properties" => Dict(),
                                "timestamps" => SAMPLE_TS
                            )
                        )
                    ]
                ))
            elseif method == "PATCH"
                seen_update_queries[uri.path] = uri.query
                typ = occursin("hugr", uri.path) ? "hugr" :
                    occursin("circuits", uri.path) ? "circuit" :
                    occursin("wasm_modules", uri.path) ? "wasm_module" :
                    "gpu_decoder_config"
                id_str = split(uri.path, '/')[end]
                return json_resp(200, Dict(
                    "data" => Dict(
                        "type" => typ, "id" => id_str,
                        "attributes" => Dict(
                            "name" => "u", "properties" => Dict(),
                            "timestamps" => SAMPLE_TS
                        )
                    )
                ))
            elseif method == "GET" && uri.path == "/api/projects/v1beta2"
                page_hits[] += 1
                return json_resp(200, Dict(
                    "data" => [make_project_data(uuid4(), "p1"), make_project_data(uuid4(), "p2")],
                    "links" => Dict("next" => nothing)
                ))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3"
                page_hits[] += 1
                return json_resp(200, Dict(
                    "data" => [make_job_data(uuid4(), proj_id, "COMPLETED")],
                    "links" => Dict("next" => "")
                ))
            end
            return json_resp(404, Dict("error" => "nope $method $(uri.path)"))
        end
        rcl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = reg_tr, load_tokens = false
        )

        # Inline >500-byte JSON and single-line YAML do not throw ENAMETOOLONG
        cref_long = upload_circuit(long_circ_json; name = "long", project = proj, client = rcl)
        @test cref_long.id == circ_id
        gref_long = upload_gpu_decoder_config(long_yaml; name = "g-long", project = proj, client = rcl)
        @test gref_long.id == gpu_id

        # compile_circuit inside with_batch does NOT inject batch_id,
        # and resolves compilation_id via /api/compilations/v1beta3
        compiled_out = with_batch(; max_batch_cost = 25.0) do bid
            @test_throws ArgumentError with_batch(; max_batch_cost = 0) do
            end
            with_batch(; batch_id = bid) do
                @test get_active_max_batch_cost() == 25.0
                compile_circuit(
                    cref_long, QuantinuumConfig(; device_name = "H2-1E");
                    name = "cmp-reg", project = proj,
                    sleep_fn = _ -> nothing, client = rcl
                )
            end
        end
        @test compiled_out.id == out_cid
        @test compiled_out.annotations.name == "compiled-out"
        comp_bc = seen_compile_body[]["data"]["attributes"]["definition"]["backend_config"]
        @test comp_bc["attempt_batching"] == false
        @test !haskey(comp_bc, "batch_id")

        # 4. Heterogeneous df(...) and empty result union schema
        st_done = JobStatus(COMPLETED, "ok", nothing, nothing, nothing, nothing, nothing, nothing, nothing, nothing, 1.0)
        st_run = JobStatus(RUNNING, "busy", nothing, nothing, nothing, nothing, nothing, nothing, nothing, nothing, nothing)
        er = ExecutionResultRef(uuid4(), "e1", 1, Annotations(), proj, "QSYS", 1.0, st_done)
        ir = IncompleteJobItemRef("e2", 2, Annotations(), proj, "hugr", string(hugr_id), RUNNING, "busy", st_run)
        mixed_t = df(Union{ExecutionResultRef,IncompleteJobItemRef}[er, ir])
        @test length(mixed_t) == 2
        @test mixed_t.id == [er.id, nothing]
        @test mixed_t.program_id == [nothing, string(hugr_id)]
        @test size(DataFrame(mixed_t)) == (2, length(propertynames(mixed_t)))
        @test !isempty(propertynames(df(Union{ExecutionResultRef,IncompleteJobItemRef}[])))
        @test !isempty(propertynames(df(Union{CompilationResultRef,IncompleteJobItemRef}[])))

        # 5. Auth retry on refresh, missing myqos_id, and is_logged_in isolation
        ref_attempts = Ref(0)
        auth_tr = (method, url, headers, body) -> begin
            ref_attempts[] += 1
            if ref_attempts[] == 1
                return json_resp(503, Dict("error" => "transient"))
            elseif ref_attempts[] == 2
                return json_resp(200, Dict("ok" => true); headers = ["Set-Cookie" => "myqos_id=ok-id"])
            end
            return json_resp(200, Dict("ok" => true))  # missing myqos_id
        end
        acl = NexusClient(; config = cfg, transport = auth_tr, load_tokens = false)
        login_with_token("oat-r"; retry_sleep_fn = _ -> nothing, client = acl)
        @test ref_attempts[] == 2
        @test acl.access_token == "ok-id"
        @test_throws AuthenticationError QNexus._refresh_access_token!(
            acl, "ok-id"; retry_sleep_fn = _ -> nothing
        )
        empty_mem_cl = NexusClient(;
            config = cfg, transport = auth_tr, load_tokens = false,
            in_memory_tokens = true
        )
        @test is_logged_in(; client = empty_mem_cl) == false

        # 6. Checkpointing timestamps & CompileJobRef resume_job
        mktempdir() do dir
            cp = joinpath(dir, "ejob.json")
            save_job_ref(cp, ejob)
            ejob_loaded = load_job_ref(cp)
            @test ejob_loaded.annotations.created == DateTime(2026, 10, 23, 12, 0, 0)
            @test ejob_loaded.annotations.modified == DateTime(2026, 10, 23, 12, 5, 0)

            cjob_ref = CompileJobRef(
                cjob_id, Annotations(; name = "cjob"), COMPLETED, "ok",
                st_done, proj, nothing
            )
            ccp = joinpath(dir, "cjob.json")
            save_job_ref(ccp, cjob_ref)
            resumed_c = resume_job(ccp; sleep_fn = _ -> nothing, client = rcl)
            @test length(resumed_c) == 1 && resumed_c[1].id == out_cid
        end

        # 7. execute_async with explicit client does not initialize _DEFAULT_CLIENT[]
        old_def = QNexus._DEFAULT_CLIENT[]
        try
            QNexus._DEFAULT_CLIENT[] = nothing
            href_reg = HUGRRef(hugr_id, Annotations(; name = "h"), proj)
            spoll[] = 10
            t_exp = execute_async(
                href_reg, 1, HeliosConfig(; system_name = "Helios-1E");
                name = "ea", project = proj, sleep_fn = _ -> nothing, client = scl
            )
            @test fetch(t_exp) isa QsysResult
            @test QNexus._DEFAULT_CLIENT[] === nothing
        finally
            QNexus._DEFAULT_CLIENT[] = old_def
        end

        # 8. Exact page_size stops when links.next is nothing or ""
        page_hits[] = 0
        @test length(list_projects(; page_size = 2, client = rcl)) == 2
        @test page_hits[] == 1
        page_hits[] = 0
        @test length(list_jobs(; page_size = 1, client = rcl)) == 1
        @test page_hits[] == 1

        # 9. QNexusTablesExt: untagged shots preserved in Tables.rows,
        # missing col throws (note: DataFrames with 0 columns always report 0 rows)
        untagged = QsysResult([QsysShot(), QsysShot()])
        @test length(Tables.rows(untagged)) == 2
        @test isempty(Tables.columnnames(untagged))
        @test size(DataFrame(untagged)) == (0, 0)
        tagged = QsysResult([QsysShot(["a" => 1, "a" => 2]), QsysShot(["b" => 3])])
        @test Tables.getcolumn(tagged, :a) == Any[2, nothing]
        @test_throws ArgumentError Tables.getcolumn(tagged, :missing_col)

        # 10. scope forwarded on update_* endpoints
        href_u = HUGRRef(hugr_id, Annotations(; name = "h"), proj)
        wref_u = WasmModuleRef(wasm_id, Annotations(; name = "w"), proj)
        with_scope("org_admin") do
            update_hugr(href_u; name = "u", client = rcl)
            update_circuit(cref_long; name = "u", client = rcl)
            update_wasm_module(wref_u; name = "u", client = rcl)
            update_gpu_decoder_config(gref_long; name = "u", client = rcl)
        end
        @test length(seen_update_queries) == 4
        @test all(v -> v == "scope=org_admin", values(seen_update_queries))

        # 11. HTTP edge cases & datetime edge cases
        @test QNexus._retry_delay(
            RawResponse(429, ["Retry-After" => "0"], UInt8[]), 1, 5.0
        ) == 0.0
        @test_throws ArgumentError request_json(
            rcl, "POST", "/x"; body = Dict("a" => 1), form = Dict("b" => 2)
        )
        seen_ct = Ref{Union{String,Nothing}}(nothing)
        ct_cl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = (m, u, h, b) -> begin
                cts = [v for (k, v) in h if lowercase(k) == "content-type"]
                seen_ct[] = join(cts, ",")
                json_resp(200, Dict("ok" => true))
            end,
            load_tokens = false
        )
        request_json(
            ct_cl, "POST", "/x"; body = Dict("a" => 1),
            extra_headers = ["Content-Type" => "application/vnd.api+json"]
        )
        @test seen_ct[] == "application/vnd.api+json"
        @test QNexus._parse_datetime("2026-10-23T12:00:00z") ==
            DateTime(2026, 10, 23, 12, 0, 0)
        @test QNexus._parse_datetime("2026-10-23T20:00:00+08") ==
            DateTime(2026, 10, 23, 12, 0, 0)
        @test QNexus._parse_datetime("2026-10-23 12:00:00 +00:00") ==
            DateTime(2026, 10, 23, 12, 0, 0)
    end

    @testset "WebSocket Push Notifications, Strategies & Loopback" begin
        # 1. ws_url helper
        @test ws_url(NexusConfig(; protocol = "https", domain = "x.test", port = 443)) ==
            "wss://x.test"
        @test ws_url(NexusConfig(; protocol = "http", domain = "x.test", port = 80)) ==
            "ws://x.test"
        @test ws_url(NexusConfig(; protocol = "https", domain = "x.test", port = 8443)) ==
            "wss://x.test:8443"
        @test ws_url(NexusConfig(; protocol = "http", domain = "127.0.0.1", port = 9000)) ==
            "ws://127.0.0.1:9000"

        # 2. Strategy validation
        @test PollingStrategy().initial_interval == 1.0
        @test WebsocketStrategy().ping_interval == 30.0
        @test HybridStrategy().websocket_timeout == 600.0
        @test_throws ArgumentError PollingStrategy(; initial_interval = -1)
        @test_throws ArgumentError PollingStrategy(; backoff_factor = 0.5)
        @test_throws ArgumentError PollingStrategy(; max_interval_queued = -1)
        @test_throws ArgumentError PollingStrategy(; max_interval_running = -1)
        @test_throws ArgumentError WebsocketStrategy(; ping_interval = 0)
        @test_throws ArgumentError HybridStrategy(; websocket_timeout = 0)
        @test_throws ArgumentError HybridStrategy(; ping_interval = -1)

        proj_id = uuid4()
        hugr_id = uuid4()
        circ_id = uuid4()
        comp_id = uuid4()
        out_cid = uuid4()
        job_id  = uuid4()
        cjob_id = uuid4()
        res_id1 = uuid4()
        res_id2 = uuid4()
        proj = ProjectRef(proj_id, Annotations(; name = "p-ws"), nothing, false)
        st_sub = JobStatus(
            SUBMITTED, "sub", nothing, nothing, nothing, nothing,
            nothing, nothing, nothing, nothing, nothing
        )
        ws_job = ExecuteJobRef(
            job_id, Annotations(; name = "ws-job"), SUBMITTED, "sub",
            st_sub, proj, nothing
        )
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )

        # 3. Mock ws_transport: zero polling GETs under HybridStrategy & WebsocketStrategy
        http_polls = Ref(0)
        ws_urls = String[]
        ws_cookies = String[]
        push_tr = (handler, url, headers) -> begin
            push!(ws_urls, url)
            ck = QNexus._header_value(headers, "cookie")
            push!(ws_cookies, something(ck, ""))
            ch = Channel{Any}(8)
            put!(ch, JSON.json(Dict("status" => "QUEUED", "message" => "q", "queue_position" => 3)))
            put!(ch, Vector{UInt8}(codeunits(JSON.json(Dict("status" => "RUNNING", "message" => "r")))))
            put!(ch, JSON.json(Dict("status" => "COMPLETED", "message" => "done", "cost" => 1.5)))
            close(ch)
            return handler(MockWS(ch))
        end
        no_poll_http = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            if occursin("/attributes/status", uri.path)
                http_polls[] += 1
            end
            return json_resp(404, Dict("error" => "unexpected $method $(uri.path)"))
        end
        wcl = NexusClient(;
            config = cfg, access_token = "ws-tok", refresh_token = "ws-oat",
            transport = no_poll_http, ws_transport = push_tr, load_tokens = false
        )

        seen_statuses = JobStatusEnum[]
        final_st = wait_for(
            ws_job; on_status = st -> push!(seen_statuses, st.status), client = wcl
        )
        @test final_st.status == COMPLETED
        @test final_st.cost == 1.5
        @test seen_statuses == [QUEUED, RUNNING, COMPLETED]
        @test http_polls[] == 0
        @test ws_urls[1] ==
            "wss://mock.nexus.test/api/jobs/v1beta3/$job_id/attributes/status/ws?scope=user"
        @test occursin("myqos_id=ws-tok", ws_cookies[1])

        empty!(seen_statuses)
        final_ws = wait_for(
            ws_job; strategy = WebsocketStrategy(),
            on_status = st -> push!(seen_statuses, st.status), client = wcl
        )
        @test final_ws.status == COMPLETED
        @test seen_statuses == [QUEUED, RUNNING, COMPLETED]
        @test http_polls[] == 0

        # HTTP-only client rejects WebsocketStrategy explicitly
        http_only_cl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = no_poll_http, load_tokens = false
        )
        @test http_only_cl.ws_transport === nothing
        @test_throws ArgumentError wait_for(
            ws_job; strategy = WebsocketStrategy(), client = http_only_cl
        )

        # 4. WebsocketStrategy throws JobError on pushed ERROR; watch_job respects raise_on_error
        err_ws_tr = (handler, url, headers) -> begin
            ch = Channel{Any}(4)
            put!(ch, JSON.json(Dict("status" => "RUNNING", "message" => "r")))
            put!(ch, JSON.json(Dict("status" => "ERROR", "message" => "bad", "error_detail" => "boom")))
            close(ch)
            return handler(MockWS(ch))
        end
        err_wcl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = no_poll_http, ws_transport = err_ws_tr, load_tokens = false
        )
        @test_throws JobError wait_for(
            ws_job; strategy = WebsocketStrategy(), client = err_wcl
        )
        watched_clean = collect(watch_job(
            ws_job; strategy = WebsocketStrategy(), client = err_wcl
        ))
        @test [s.status for s in watched_clean] == [RUNNING, ERROR]
        watch_err = try
            collect(watch_job(
                ws_job; strategy = WebsocketStrategy(),
                raise_on_error = true, client = err_wcl
            ))
            nothing
        catch e
            e
        end
        @test watch_err isa TaskFailedException
        @test watch_err.task.exception isa JobError

        # 5. open_ws 401 token refresh + single retry (HTTP v2 WebSocketError format)
        ws_auth_calls = Ref(0)
        http_refreshes = Ref(0)
        ws_401_tr = (handler, url, headers) -> begin
            ws_auth_calls[] += 1
            ck = QNexus._header_value(headers, "cookie")
            if ck !== nothing && occursin("myqos_id=stale-ws", ck)
                throw(HTTP.WebSockets.WebSocketError(
                    HTTP.WebSockets.CloseFrameBody(
                        1002, "websocket handshake failed: status 401"
                    )
                ))
            end
            @test ck !== nothing && occursin("myqos_id=fresh-ws", ck)
            ch = Channel{Any}(2)
            put!(ch, JSON.json(Dict("status" => "COMPLETED", "message" => "ok")))
            close(ch)
            return handler(MockWS(ch))
        end
        refresh_http = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            if method == "POST" && uri.path == "/auth/tokens/refresh"
                http_refreshes[] += 1
                return json_resp(
                    200, Dict("ok" => true);
                    headers = ["Set-Cookie" => "myqos_id=fresh-ws"]
                )
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        cl_401 = NexusClient(;
            config = cfg, access_token = "stale-ws", refresh_token = "oat-ws",
            transport = refresh_http, ws_transport = ws_401_tr,
            load_tokens = false, in_memory_tokens = true
        )
        @test wait_for(ws_job; strategy = WebsocketStrategy(), client = cl_401).status ==
            COMPLETED
        @test http_refreshes[] == 1
        @test ws_auth_calls[] == 2
        @test cl_401.access_token == "fresh-ws"

        # 6. HybridStrategy fallbacks: (a) websocket_timeout, (b) upgrade error, (c) early close
        poll_hits = Ref(0)
        fb_http = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            if method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id/attributes/status"
                poll_hits[] += 1
                return json_resp(200, Dict("status" => "COMPLETED", "message" => "polled"))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        # (a) Idle WebSocket closes when deadline timer fires
        idle_ws_tr = (handler, url, headers) -> begin
            ch = Channel{Any}(2)
            return handler(MockWS(ch))
        end
        cl_idle = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = fb_http, ws_transport = idle_ws_tr, load_tokens = false
        )
        poll_hits[] = 0
        st_a = wait_for(
            ws_job;
            strategy = HybridStrategy(; websocket_timeout = 0.08, sleep_fn = _ -> nothing),
            client = cl_idle
        )
        @test st_a.status == COMPLETED && poll_hits[] == 1

        # (b) Proxy 502 upgrade error falls back to polling
        proxy_ws_tr = (handler, url, headers) -> throw(
            HTTP.WebSockets.WebSocketError(
                HTTP.WebSockets.CloseFrameBody(
                    1002, "websocket handshake failed: status 502"
                )
            )
        )
        cl_proxy = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = fb_http, ws_transport = proxy_ws_tr, load_tokens = false
        )
        poll_hits[] = 0
        st_b = wait_for(
            ws_job;
            strategy = HybridStrategy(; sleep_fn = _ -> nothing),
            client = cl_proxy
        )
        @test st_b.status == COMPLETED && poll_hits[] == 1

        # (c) Early WS close before terminal state falls back to polling
        early_ws_tr = (handler, url, headers) -> begin
            ch = Channel{Any}(2)
            put!(ch, JSON.json(Dict("status" => "RUNNING", "message" => "halfway")))
            close(ch)
            return handler(MockWS(ch))
        end
        cl_early = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = fb_http, ws_transport = early_ws_tr, load_tokens = false
        )
        poll_hits[] = 0
        st_c = wait_for(
            ws_job;
            strategy = HybridStrategy(; sleep_fn = _ -> nothing),
            client = cl_early
        )
        @test st_c.status == COMPLETED && poll_hits[] == 1

        # 7. stream_results wakes immediately on WS push (initial_interval = 60.0!)
        sr_polls = Ref(0)
        sr_http = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            q = URIs.queryparams(uri)
            if method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
                sr_polls[] += 1
                if sr_polls[] == 1
                    i1 = Dict("program_id" => string(hugr_id), "item_id" => 1,
                              "status" => Dict("status" => "RUNNING", "message" => "r"))
                    i2 = Dict("program_id" => string(hugr_id), "item_id" => 2,
                              "status" => Dict("status" => "QUEUED", "message" => "q"))
                    return json_resp(200, Dict(
                        "data" => make_job_data(job_id, proj_id, "RUNNING"; items = [i1, i2])
                    ))
                end
                i1 = Dict("program_id" => string(hugr_id), "result_id" => string(res_id1),
                          "result_type" => "QSYS", "item_id" => 1,
                          "status" => Dict("status" => "COMPLETED", "message" => "ok"))
                i2 = Dict("program_id" => string(hugr_id), "result_id" => string(res_id2),
                          "result_type" => "QSYS", "item_id" => 2,
                          "status" => Dict("status" => "COMPLETED", "message" => "ok"))
                return json_resp(200, Dict(
                    "data" => make_job_data(job_id, proj_id, "COMPLETED"; items = [i1, i2])
                ))
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id1"
                return get(q, "chunk_number", "0") == "0" ?
                    json_resp(200, Dict("data" => Dict("id" => string(res_id1), "type" => "partialqsysresult",
                                                       "attributes" => Dict("results" => [[["c", 0]]])))) :
                    json_resp(404, Dict("error" => "done"))
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id2"
                return get(q, "chunk_number", "0") == "0" ?
                    json_resp(200, Dict("data" => Dict("id" => string(res_id2), "type" => "partialqsysresult",
                                                       "attributes" => Dict("results" => [[["c", 1]]])))) :
                    json_resp(404, Dict("error" => "done"))
            end
            return json_resp(404, Dict("error" => "nope"))
        end
        sr_ws_tr = (handler, url, headers) -> begin
            ch = Channel{Any}(4)
            pusher = @async begin
                sleep(0.05)
                try
                    put!(ch, JSON.json(Dict("status" => "COMPLETED", "message" => "wake")))
                    close(ch)
                catch
                end
            end
            try
                return handler(MockWS(ch))
            finally
                close(ch)
                wait(pusher)
            end
        end
        cl_sr = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = sr_http, ws_transport = sr_ws_tr, load_tokens = false
        )
        t_sr = time()
        sr_items = collect(stream_results(ws_job; initial_interval = 60.0, client = cl_sr))
        @test (time() - t_sr) < 2.0
        @test length(sr_items) == 2
        @test sr_polls[] == 2

        # 8. execute, compile_circuit, resume_job & estimate_cost forward strategy & on_status
        fwd_http = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            q = URIs.queryparams(uri)
            b = isempty(body) ? nothing : JSON.parse(String(copy(body)))
            if method == "POST" && uri.path == "/api/jobs/v1beta3"
                jt = b["data"]["attributes"]["job_type"]
                jid = jt == "compile" ? cjob_id : job_id
                return json_resp(202, Dict("data" => make_job_data(jid, proj_id, "SUBMITTED"; job_type = jt)))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
                i1 = Dict("program_id" => string(hugr_id), "result_id" => string(res_id1),
                          "result_type" => "QSYS", "item_id" => 1,
                          "status" => Dict("status" => "COMPLETED", "message" => "ok",
                                           "cost" => 2.5, "cost_confidence" => 0.9))
                return json_resp(200, Dict("data" => make_job_data(job_id, proj_id, "COMPLETED"; items = [i1])))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$cjob_id"
                i1 = Dict("program_id" => string(circ_id), "compilation_id" => string(comp_id),
                          "compiled_circuit_id" => string(out_cid), "item_id" => 1,
                          "status" => Dict("status" => "COMPLETED", "message" => "ok"))
                return json_resp(200, Dict("data" => make_job_data(cjob_id, proj_id, "COMPLETED"; items = [i1], job_type = "compile")))
            elseif method == "GET" && uri.path == "/api/circuits/v1beta2/$out_cid"
                return json_resp(200, Dict("data" => Dict(
                    "type" => "circuit", "id" => string(out_cid),
                    "attributes" => Dict("name" => "opt", "properties" => Dict(), "timestamps" => SAMPLE_TS)
                )))
            elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id1"
                return get(q, "chunk_number", "0") == "0" ?
                    json_resp(200, Dict("data" => Dict("id" => string(res_id1), "type" => "partialqsysresult",
                                                       "attributes" => Dict("results" => [[["c", 0]]])))) :
                    json_resp(404, Dict("error" => "done"))
            end
            return json_resp(404, Dict("error" => "nope $method $(uri.path)"))
        end
        cl_fwd = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = fwd_http, ws_transport = push_tr, load_tokens = false
        )
        href_fwd = HUGRRef(hugr_id, Annotations(; name = "h"), proj)
        cref_fwd = CircuitRef(circ_id, Annotations(; name = "c"), proj)
        ev = JobStatusEnum[]
        @test execute(
            href_fwd, 1, HeliosConfig(; system_name = "Helios-1E");
            name = "e", project = proj, strategy = WebsocketStrategy(),
            on_status = s -> push!(ev, s.status), client = cl_fwd
        ) isa QsysResult
        @test ev == [QUEUED, RUNNING, COMPLETED]

        empty!(ev)
        @test compile_circuit(
            cref_fwd, QuantinuumConfig(; device_name = "H2-1E");
            name = "c", project = proj, strategy = WebsocketStrategy(),
            on_status = s -> push!(ev, s.status), client = cl_fwd
        ).id == out_cid
        @test ev == [QUEUED, RUNNING, COMPLETED]

        empty!(ev)
        @test estimate_cost(
            href_fwd, 10; project = proj, strategy = WebsocketStrategy(),
            on_status = s -> push!(ev, s.status), client = cl_fwd
        ) == [(2.5, 0.9)]
        @test ev == [QUEUED, RUNNING, COMPLETED]

        empty!(ev)
        @test length(resume_job(
            ws_job; strategy = WebsocketStrategy(),
            on_status = s -> push!(ev, s.status), client = cl_fwd
        )) == 1
        @test ev == [QUEUED, RUNNING, COMPLETED]

        # 9. Real loopback HTTP.WebSockets.listen! end-to-end test
        saw_cookie = Ref("")
        ws_srv = HTTP.WebSockets.listen!("127.0.0.1", 0) do ws
            if hasproperty(ws, :request)
                saw_cookie[] = HTTP.header(ws.request, "Cookie", "")
            end
            HTTP.WebSockets.send(
                ws, JSON.json(Dict("status" => "QUEUED", "message" => "queued"))
            )
            sleep(0.03)
            HTTP.WebSockets.send(
                ws, JSON.json(Dict("status" => "COMPLETED", "message" => "done"))
            )
            close(ws)
        end
        try
            ws_port = hasproperty(ws_srv, :bound_address) ?
                parse(Int, split(string(ws_srv.bound_address), ':')[end]) :
                Int(HTTP.port(ws_srv))
            lb_cfg = NexusConfig(;
                protocol = "http", domain = "127.0.0.1",
                port = ws_port, verify_ssl = false, store_tokens = false
            )
            lb_cl = NexusClient(;
                config = lb_cfg, access_token = "lb-ws-tok",
                refresh_token = "lb-ws-oat", load_tokens = false
            )
            lb_seen = JobStatusEnum[]
            lb_st = wait_for(
                ws_job;
                strategy  = WebsocketStrategy(; ping_interval = nothing),
                on_status = s -> push!(lb_seen, s.status),
                client    = lb_cl
            )
            @test lb_st.status == COMPLETED
            @test lb_seen == [QUEUED, COMPLETED]
            if !isempty(saw_cookie[])
                @test occursin("myqos_id=lb-ws-tok", saw_cookie[])
            end

            lb_watched = collect(watch_job(
                ws_job;
                strategy = WebsocketStrategy(; ping_interval = nothing),
                client   = lb_cl
            ))
            @test [s.status for s in lb_watched] == [QUEUED, COMPLETED]
        finally
            close(ws_srv)
        end

        # Idle loopback WS server + HybridStrategy timeout -> HTTP polling fallback
        idle_srv = HTTP.WebSockets.listen!("127.0.0.1", 0) do ws
            HTTP.WebSockets.send(
                ws, JSON.json(Dict("status" => "QUEUED", "message" => "idle"))
            )
            for _ in ws
            end
        end
        try
            idle_port = hasproperty(idle_srv, :bound_address) ?
                parse(Int, split(string(idle_srv.bound_address), ':')[end]) :
                Int(HTTP.port(idle_srv))
            idle_cfg = NexusConfig(;
                protocol = "http", domain = "127.0.0.1",
                port = idle_port, verify_ssl = false, store_tokens = false
            )
            idle_polls = Ref(0)
            idle_cl = NexusClient(;
                config        = idle_cfg,
                access_token  = "tok",
                refresh_token = "oat",
                transport     = (m, u, h, b) -> begin
                    idle_polls[] += 1
                    json_resp(200, Dict("status" => "COMPLETED", "message" => "fb"))
                end,
                ws_transport  = (handler, u, h) -> default_ws_transport(
                    handler, u, h; verify_ssl = false, connect_timeout = 5.0
                ),
                load_tokens   = false
            )
            idle_st = wait_for(
                ws_job;
                strategy = HybridStrategy(;
                    websocket_timeout = 0.15,
                    ping_interval     = nothing,
                    sleep_fn          = _ -> nothing
                ),
                client   = idle_cl
            )
            @test idle_st.status == COMPLETED
            @test idle_polls[] == 1
        finally
            close(idle_srv)
        end

        # Silent loopback WS server on terminal frame (never echoes close)
        term_release = Base.Event()
        term_srv = HTTP.WebSockets.listen!("127.0.0.1", 0) do ws
            HTTP.WebSockets.send(
                ws, JSON.json(Dict("status" => "COMPLETED", "message" => "ok"))
            )
            wait(term_release)
        end
        try
            term_port = hasproperty(term_srv, :bound_address) ?
                parse(Int, split(string(term_srv.bound_address), ':')[end]) :
                Int(HTTP.port(term_srv))
            term_cfg = NexusConfig(;
                protocol = "http", domain = "127.0.0.1",
                port = term_port, verify_ssl = false, store_tokens = false
            )
            term_cl = NexusClient(;
                config        = term_cfg,
                access_token  = "tok",
                refresh_token = "oat",
                load_tokens   = false
            )
            t_term = time()
            term_st = wait_for(
                ws_job;
                strategy = WebsocketStrategy(; ping_interval = nothing),
                client   = term_cl
            )
            @test term_st.status == COMPLETED
            @test (time() - t_term) < 1.5
        finally
            notify(term_release)
            close(term_srv)
        end

        # Silent loopback WS server on HybridStrategy timeout (never echoes close)
        silent_release = Base.Event()
        silent_srv = HTTP.WebSockets.listen!("127.0.0.1", 0) do ws
            HTTP.WebSockets.send(
                ws, JSON.json(Dict("status" => "QUEUED", "message" => "idle"))
            )
            wait(silent_release)
        end
        try
            silent_port = hasproperty(silent_srv, :bound_address) ?
                parse(Int, split(string(silent_srv.bound_address), ':')[end]) :
                Int(HTTP.port(silent_srv))
            silent_cfg = NexusConfig(;
                protocol = "http", domain = "127.0.0.1",
                port = silent_port, verify_ssl = false, store_tokens = false
            )
            silent_polls = Ref(0)
            silent_cl = NexusClient(;
                config        = silent_cfg,
                access_token  = "tok",
                refresh_token = "oat",
                transport     = (m, u, h, b) -> begin
                    silent_polls[] += 1
                    json_resp(
                        200, Dict("status" => "COMPLETED", "message" => "fb")
                    )
                end,
                ws_transport  = (handler, u, h) -> default_ws_transport(
                    handler, u, h; verify_ssl = false, connect_timeout = 5.0
                ),
                load_tokens   = false
            )
            t_silent = time()
            silent_st = wait_for(
                ws_job;
                strategy = HybridStrategy(;
                    websocket_timeout = 0.15,
                    ping_interval     = nothing,
                    sleep_fn          = _ -> nothing
                ),
                client   = silent_cl
            )
            @test silent_st.status == COMPLETED
            @test silent_polls[] == 1
            @test (time() - t_silent) < 1.5
        finally
            notify(silent_release)
            close(silent_srv)
        end
    end

    @testset "Concurrent Batch Execution" begin
        proj_id = uuid4()
        job_id  = uuid4()
        cjob_id = uuid4()
        proj = ProjectRef(proj_id, Annotations(; name = "p-conc"), nothing, false)
        cfg = NexusConfig(;
            protocol = "https", domain = "mock.nexus.test",
            port = 443, store_tokens = false
        )
        n_items = 8
        envs = [
            Vector{UInt8}(codeunits("HUGRiHJvitem-$i"))
            for i in 1:n_items
        ]
        hugr_ids = [uuid4() for _ in 1:n_items]
        res_ids  = [uuid4() for _ in 1:n_items]
        circ_ids = [uuid4() for _ in 1:4]
        out_cids = [uuid4() for _ in 1:4]
        comp_ids = [uuid4() for _ in 1:4]

        state_lock     = ReentrantLock()
        active_uploads = Threads.Atomic{Int}(0)
        peak_uploads   = Threads.Atomic{Int}(0)
        active_dls     = Threads.Atomic{Int}(0)
        peak_dls       = Threads.Atomic{Int}(0)
        upload_props   = Dict{String,Any}[]
        dl_scopes      = String[]
        submitted_pids = String[]
        fail_res_id    = Ref{Union{UUID,Nothing}}(nothing)

        update_peak! = (peak, val) -> begin
            while true
                cur = peak[]
                val <= cur && break
                Threads.atomic_cas!(peak, cur, val) === cur && break
            end
        end

        conc_tr = (method, url, headers, body) -> begin
            uri = URIs.URI(url)
            q = URIs.queryparams(uri)
            b = isempty(body) ? nothing : JSON.parse(String(copy(body)))
            if method == "POST" && uri.path == "/api/hugr/v1beta2"
                cur = Threads.atomic_add!(active_uploads, 1) + 1
                update_peak!(peak_uploads, cur)
                try
                    sleep(0.06)
                    nm = b["data"]["attributes"]["name"]
                    idx = parse(Int, split(nm, '_')[end])
                    props = b["data"]["attributes"]["properties"]
                    lock(state_lock) do
                        push!(upload_props, Dict{String,Any}(props))
                    end
                    return json_resp(201, Dict(
                        "data" => make_hugr_data(
                            hugr_ids[idx], nm, proj_id,
                            b["data"]["attributes"]["contents"]
                        )
                    ))
                finally
                    Threads.atomic_sub!(active_uploads, 1)
                end
            elseif method == "POST" && uri.path == "/api/circuits/v1beta2"
                sleep(0.03)
                nm = b["data"]["attributes"]["name"]
                idx = parse(Int, split(nm, '_')[end])
                return json_resp(201, Dict(
                    "data" => Dict(
                        "type" => "circuit",
                        "id"   => string(circ_ids[idx]),
                        "attributes" => Dict(
                            "name"       => nm,
                            "properties" => Dict{String,Any}(),
                            "timestamps" => SAMPLE_TS
                        )
                    )
                ))
            elseif method == "POST" && uri.path == "/api/jobs/v1beta3"
                jt = b["data"]["attributes"]["job_type"]
                if jt == "execute"
                    items = b["data"]["attributes"]["definition"]["items"]
                    lock(state_lock) do
                        empty!(submitted_pids)
                        for it in items
                            push!(submitted_pids, String(it["program_id"]))
                        end
                    end
                    return json_resp(202, Dict(
                        "data" => make_job_data(job_id, proj_id, "SUBMITTED")
                    ))
                end
                return json_resp(202, Dict(
                    "data" => make_job_data(
                        cjob_id, proj_id, "SUBMITTED"; job_type = "compile"
                    )
                ))
            elseif method == "GET" &&
                   uri.path == "/api/jobs/v1beta3/$job_id/attributes/status"
                return json_resp(200, Dict("status" => "COMPLETED", "message" => "ok"))
            elseif method == "GET" &&
                   uri.path == "/api/jobs/v1beta3/$cjob_id/attributes/status"
                return json_resp(200, Dict("status" => "COMPLETED", "message" => "ok"))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
                items = [
                    Dict(
                        "program_id"  => string(hugr_ids[i]),
                        "result_id"   => string(res_ids[i]),
                        "result_type" => "QSYS",
                        "item_id"     => i,
                        "status"      => Dict(
                            "status" => "COMPLETED", "message" => "ok"
                        )
                    )
                    for i in 1:n_items
                ]
                return json_resp(200, Dict(
                    "data" => make_job_data(
                        job_id, proj_id, "COMPLETED"; items = items
                    )
                ))
            elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$cjob_id"
                items = [
                    Dict(
                        "program_id"          => string(circ_ids[i]),
                        "compilation_id"      => string(comp_ids[i]),
                        "compiled_circuit_id" => string(out_cids[i]),
                        "item_id"             => i,
                        "status"              => Dict(
                            "status" => "COMPLETED", "message" => "ok"
                        )
                    )
                    for i in 1:4
                ]
                return json_resp(200, Dict(
                    "data" => make_job_data(
                        cjob_id, proj_id, "COMPLETED";
                        items = items, job_type = "compile"
                    )
                ))
            elseif method == "GET" &&
                   startswith(uri.path, "/api/qsys_results/v1beta2/partial/")
                rid_str = split(uri.path, '/')[end]
                rid = UUID(rid_str)
                if fail_res_id[] == rid
                    return json_resp(500, Dict("error" => "boom"))
                end
                idx = findfirst(==(rid), res_ids)
                if get(q, "chunk_number", "0") == "0"
                    cur = Threads.atomic_add!(active_dls, 1) + 1
                    update_peak!(peak_dls, cur)
                    try
                        sleep(0.06)
                        sc = get(q, "scope", "")
                        lock(state_lock) do
                            push!(dl_scopes, sc)
                        end
                        return json_resp(200, Dict(
                            "data" => Dict(
                                "id"   => rid_str,
                                "type" => "partialqsysresult",
                                "attributes" => Dict(
                                    "results" => [[["idx", idx]]]
                                )
                            )
                        ))
                    finally
                        Threads.atomic_sub!(active_dls, 1)
                    end
                end
                return json_resp(404, Dict("error" => "done"))
            elseif method == "GET" &&
                   startswith(uri.path, "/api/circuits/v1beta2/")
                cid = UUID(split(uri.path, '/')[end])
                idx = findfirst(==(cid), out_cids)
                sleep(0.03)
                return json_resp(200, Dict(
                    "data" => Dict(
                        "type" => "circuit",
                        "id"   => string(cid),
                        "attributes" => Dict(
                            "name"       => "opt_$idx",
                            "properties" => Dict{String,Any}(),
                            "timestamps" => SAMPLE_TS
                        )
                    )
                ))
            end
            return json_resp(404, Dict("error" => "nope $method $(uri.path)"))
        end

        conc_cl = NexusClient(;
            config = cfg, access_token = "t", refresh_token = "o",
            transport = conc_tr, load_tokens = false
        )

        # Concurrent batch execute preserves order, cap, and task-local context
        batch_res = with_properties(Dict("batch_tag" => "vqe")) do
            with_scope("org_admin") do
                execute(
                    envs, 10, HeliosConfig(; system_name = "Helios-1E");
                    name            = "batch",
                    project         = proj,
                    max_concurrency = 4,
                    sleep_fn        = _ -> nothing,
                    client          = conc_cl
                )
            end
        end
        @test length(batch_res) == n_items
        @test [as_dict(r[1])["idx"] for r in batch_res] == collect(1:n_items)
        @test submitted_pids == [string(id) for id in hugr_ids]
        @test 2 <= peak_uploads[] <= 4
        @test 2 <= peak_dls[] <= 4
        @test length(upload_props) == n_items
        @test all(p -> get(p, "batch_tag", nothing) == "vqe", upload_props)
        @test length(dl_scopes) == n_items
        @test all(==("org_admin"), dl_scopes)

        # Invalid max_concurrency fails synchronously
        @test_throws ArgumentError execute(
            envs, 10, HeliosConfig(; system_name = "Helios-1E");
            name = "bad", project = proj, max_concurrency = 0, client = conc_cl
        )
        st_sub = JobStatus(
            SUBMITTED, "", nothing, nothing, nothing, nothing,
            nothing, nothing, nothing, nothing, nothing
        )
        ejob = ExecuteJobRef(
            job_id, Annotations(; name = "e"),
            SUBMITTED, "", st_sub, proj, nothing
        )
        @test_throws ArgumentError stream_results(
            ejob; max_concurrency = 0, client = conc_cl
        )

        # Unwrapped exception propagation on download failure
        fail_res_id[] = res_ids[3]
        @test_throws ResourceFetchFailed execute(
            envs, 10, HeliosConfig(; system_name = "Helios-1E");
            name            = "fail",
            project         = proj,
            max_concurrency = 4,
            sleep_fn        = _ -> nothing,
            client          = conc_cl
        )
        fail_res_id[] = nothing

        # resume_job and compile_circuit preserve batch ordering
        resumed_batch = resume_job(
            ejob; max_concurrency = 4, sleep_fn = _ -> nothing, client = conc_cl
        )
        @test length(resumed_batch) == n_items
        @test [as_dict(r[1])["idx"] for r in resumed_batch] == collect(1:n_items)

        local_circs = [
            Dict("commands" => Any[], "qubits" => Any[], "bits" => Any[])
            for _ in 1:4
        ]
        compiled_batch = compile_circuit(
            local_circs, QuantinuumConfig(; device_name = "H2-1E");
            name            = "cb",
            project         = proj,
            max_concurrency = 2,
            sleep_fn        = _ -> nothing,
            client          = conc_cl
        )
        @test [c.id for c in compiled_batch] == out_cids

        cjob = CompileJobRef(
            cjob_id, Annotations(; name = "cb"),
            SUBMITTED, "", st_sub, proj, nothing
        )
        resumed_circs = resume_job(
            cjob; max_concurrency = 2, sleep_fn = _ -> nothing, client = conc_cl
        )
        @test [c.id for c in resumed_circs] == out_cids
    end

    @testset "QNexusGuppyExt (Stub Guppy)" begin
        mktempdir() do dir
            gdir = joinpath(dir, "Guppy")
            mkpath(joinpath(gdir, "src"))
            write(joinpath(gdir, "Project.toml"), """
            name = "Guppy"
            uuid = "7a3e9c41-5b2d-4f86-9e14-2c8a71d0f6b3"
            version = "0.1.0"
            """)
            write(joinpath(gdir, "src", "Guppy.jl"), """
            module Guppy
            struct HUGRPackage
                bytes::Vector{UInt8}
            end
            struct GuppyFunction
                name::Symbol
            end
            to_bytes(pkg::HUGRPackage) = pkg.bytes
            compile(gf::GuppyFunction, args...) = HUGRPackage(copy(b"HUGRiHJvstub"))
            end
            """)
            push!(LOAD_PATH, dir)
            try
                @eval using Guppy
                Base.invokelatest() do
                    gf = Guppy.GuppyFunction(:stub_bell)
                    pkg = Guppy.compile(gf)
                    @test to_hugr_bytes(pkg) == b"HUGRiHJvstub"
                    @test to_hugr_bytes(gf) == b"HUGRiHJvstub"

                    proj_id = uuid4()
                    hugr_id = uuid4()
                    job_id  = uuid4()
                    res_id  = uuid4()
                    proj = ProjectRef(proj_id, Annotations(; name = "p-g"), nothing, false)
                    cfg = NexusConfig(;
                        protocol = "https", domain = "mock.nexus.test",
                        port = 443, store_tokens = false
                    )
                    g_tr = (method, url, headers, body) -> begin
                        uri = URIs.URI(url)
                        q = URIs.queryparams(uri)
                        if method == "POST" && uri.path == "/api/hugr/v1beta2"
                            return json_resp(201, Dict(
                                "data" => make_hugr_data(
                                    hugr_id, "stub_bell", proj_id,
                                    base64encode(b"HUGRiHJvstub")
                                )
                            ))
                        elseif method == "POST" && uri.path == "/api/jobs/v1beta3"
                            return json_resp(202, Dict(
                                "data" => make_job_data(job_id, proj_id, "SUBMITTED")
                            ))
                        elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id/attributes/status"
                            return json_resp(200, Dict("status" => "COMPLETED", "message" => "ok"))
                        elseif method == "GET" && uri.path == "/api/jobs/v1beta3/$job_id"
                            item = Dict(
                                "program_id" => string(hugr_id), "result_id" => string(res_id),
                                "result_type" => "QSYS", "item_id" => 1,
                                "status" => Dict(
                                    "status" => "COMPLETED", "message" => "ok",
                                    "cost" => 4.0, "cost_confidence" => 0.85
                                )
                            )
                            return json_resp(200, Dict(
                                "data" => make_job_data(job_id, proj_id, "COMPLETED"; items = [item])
                            ))
                        elseif method == "GET" && uri.path == "/api/qsys_results/v1beta2/partial/$res_id"
                            if get(q, "chunk_number", "0") == "0"
                                return json_resp(200, Dict(
                                    "data" => Dict(
                                        "id" => string(res_id), "type" => "partialqsysresult",
                                        "attributes" => Dict("results" => [[["c", 0]]])
                                    )
                                ))
                            end
                            return json_resp(404, Dict("error" => "done"))
                        end
                        return json_resp(404, Dict("error" => "nope"))
                    end
                    gcl = NexusClient(;
                        config = cfg, access_token = "t", refresh_token = "o",
                        transport = g_tr, load_tokens = false
                    )
                    r1 = execute(
                        gf; n_shots = 1,
                        backend_config = HeliosConfig(; system_name = "Helios-1E"),
                        project = proj, sleep_fn = _ -> nothing, client = gcl
                    )
                    @test r1 isa QsysResult && length(r1) == 1
                    r2 = fetch(execute_async(
                        gf, 1.0; n_shots = 1,
                        backend_config = HeliosConfig(; system_name = "Helios-1E"),
                        project = proj, sleep_fn = _ -> nothing, client = gcl
                    ))
                    @test r2 isa QsysResult && length(r2) == 1
                    cc = estimate_cost(
                        gf, 1.0; n_shots = 10, project = proj,
                        poll_interval = 0.0, client = gcl
                    )
                    @test cc == [(4.0, 0.85)]
                end
            finally
                filter!(p -> p != dir, LOAD_PATH)
            end
        end
    end

    @testset "Error Formatting & Hints" begin
        # 1. HTTP 400 missing emulator_config
        raw_400 = """{"message":"Helios emulation must have an emulator_config set."}"""
        e400 = ResourceCreateFailed(raw_400, 400)
        @test e400.msg == raw_400
        s400 = sprint(showerror, e400)
        @test occursin("ResourceCreateFailed (HTTP 400): Helios emulation must have an emulator_config set.", s400)
        @test !occursin("{\"message\"", s400)
        @test occursin("Hint:", s400)
        @test occursin("HeliosEmulatorConfig", s400)

        # 2. HTTP 422 FastAPI/Pydantic detail array (DepolarizingErrorModel on Helios-1E)
        raw_422 = """{"detail":[{"type":"value_error","loc":["body","data","attributes","execute","definition","backend_config","HeliosConfig"],"msg":"Value error, DepolarizingErrorModel is only available for emulators in: ['Helios-1E-lite']","input":{"attempt_batching":false,"emulator_config":{"error_model":{"p_1q":0.01,"p_2q":0.05,"p_init":0.0,"p_meas":0.02,"type":"DepolarizingErrorModel"},"n_qubits":4,"runtime":{"type":"HeliosRuntime"},"simulator":{"type":"StatevectorSimulator"}},"system_name":"Helios-1E","type":"HeliosConfig"},"ctx":{"error":{}}}]}"""
        e422 = ResourceCreateFailed(raw_422, 422)
        @test e422.msg == raw_422
        s422 = sprint(showerror, e422)
        @test occursin("backend_config.HeliosConfig: DepolarizingErrorModel is only available for emulators in: ['Helios-1E-lite']", s422)
        @test !occursin("Value error, ", s422)
        @test !occursin("\"input\"", s422)
        @test occursin("Hint:", s422)
        @test occursin("QSystemErrorModel()", s422)
        @test occursin("Helios-1E-lite", s422)

        # 3. Multi-item FastAPI validation error array with integer index in loc
        raw_multi = JSON.json(Dict(
            "detail" => [
                Dict(
                    "loc" => ["body", "data", "attributes", "definition", "items", 0, "n_shots"],
                    "msg" => "Assertion failed, must be positive"
                ),
                Dict(
                    "loc" => ["body", "data", "attributes", "name"],
                    "msg" => "field required"
                )
            ]
        ))
        s_multi = sprint(showerror, ResourceCreateFailed(raw_multi, 422))
        @test occursin("  • items[0].n_shots: must be positive", s_multi)
        @test occursin("  • name: field required", s_multi)

        # 4. Additional JSON shapes and non-JSON/malformed fallbacks
        @test sprint(showerror, ResourceFetchFailed("""{"detail":"Not found"}""", 404)) ==
            "ResourceFetchFailed (HTTP 404): Not found"
        @test sprint(showerror, ResourceCreateFailed("""{"errors":[{"title":"Forbidden","detail":"No access","code":"14"}]}""", 400)) ==
            "ResourceCreateFailed (HTTP 400): Forbidden: No access (code: 14)"
        @test sprint(showerror, ResourceFetchFailed("""{"error":"invalid_grant","error_description":"Token expired"}""", 400)) ==
            "ResourceFetchFailed (HTTP 400): invalid_grant: Token expired"
        @test sprint(showerror, ResourceFetchFailed("Gateway Timeout", 504)) ==
            "ResourceFetchFailed (HTTP 504): Gateway Timeout"
        @test sprint(showerror, ResourceFetchFailed("{not json", 500)) ==
            "ResourceFetchFailed (HTTP 500): {not json"
        @test sprint(showerror, ResourceFetchFailed("{\"message\":\"boom\",\"code\":42}", 500)) ==
            "ResourceFetchFailed (HTTP 500): boom (code: 42)"
        @test sprint(showerror, ResourceFetchFailed("null", 500)) ==
            "ResourceFetchFailed (HTTP 500): null"

        # 5. HTTP 401 and 403 hints
        s401 = sprint(showerror, ResourceFetchFailed("""{"detail":"Unauthorized"}""", 401))
        @test occursin("ResourceFetchFailed (HTTP 401): Unauthorized", s401)
        @test occursin("Hint:", s401) && occursin("login()", s401)

        s403_u = sprint(showerror, ResourceUpdateFailed("""{"detail":"Forbidden"}""", 403))
        @test occursin("ResourceUpdateFailed (HTTP 403): Forbidden", s403_u)
        @test occursin("Hint:", s403_u) && occursin("user_group", s403_u)

        s403_d = sprint(showerror, ResourceDeleteFailed("""{"detail":"Forbidden"}""", 403))
        @test occursin("ResourceDeleteFailed (HTTP 403): Forbidden", s403_d)
        @test occursin("Hint:", s403_d) && occursin("user_group", s403_d)

        # 6. JobError hints & _format_job_error_msg without "nothing"
        je = JobError("Job abc finished with status ERROR: You do not have access to this machine (code: 14)")
        s_je = sprint(showerror, je)
        @test occursin("Hint:", s_je)
        @test occursin("list_devices()", s_je)
        @test occursin("user_group", s_je)

        dummy_job = (id = uuid4(),)
        empty_st = QNexus.JobStatus(
            ERROR, "", nothing, nothing, nothing, nothing,
            nothing, nothing, nothing, nothing, nothing
        )
        msg_empty = QNexus._format_job_error_msg(dummy_job, empty_st)
        @test msg_empty == "Job $(dummy_job.id) finished with status ERROR."
        @test !occursin("nothing", msg_empty)

        json_st = QNexus.JobStatus(
            ERROR, "fallback", """{"message":"Bad input","code":7}""",
            nothing, nothing, nothing, nothing, nothing, nothing, nothing, nothing
        )
        @test QNexus._format_job_error_msg(dummy_job, json_st) ==
            "Job $(dummy_job.id) finished with status ERROR: Bad input (code: 7)"

        # 7. MethodError hints for misplaced backend config arguments
        err1 = try
            execute("dummy", 1000, HeliosEmulatorConfig(); name = "bell")
            nothing
        catch e
            e
        end
        @test err1 isa MethodError
        s_err1 = sprint(showerror, err1)
        @test occursin("Hint:", s_err1)
        @test occursin("HeliosConfig", s_err1)

        err2 = try
            start_execute_job("dummy", 1000, DepolarizingErrorModel(); name = "bell")
            nothing
        catch e
            e
        end
        @test err2 isa MethodError
        s_err2 = sprint(showerror, err2)
        @test occursin("Hint:", s_err2)
        @test occursin("SeleneConfig", s_err2)

        # 8. TypeError hint for keyword argument backend_config
        te = TypeError(
            Symbol("keyword argument"), :backend_config,
            AbstractBackendConfig, HeliosEmulatorConfig()
        )
        s_te = sprint(showerror, te)
        @test occursin("Hint:", s_te)
        @test occursin("HeliosConfig", s_te)
    end

end
