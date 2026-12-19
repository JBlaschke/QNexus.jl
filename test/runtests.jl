using Test
using Base64: base64decode, base64encode
using Dates: DateTime
using HTTP: HTTP
using JSON: JSON
using URIs: URIs
using UUIDs: UUID, uuid4
using QNexus

const SAMPLE_TS = Dict(
    "created"  => "2026-10-23T13:26:44.416736Z",
    "modified" => "2026-10-23T13:26:45.100000Z"
)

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
        @test slept == [5.0, 5.0, 5.0]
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

end
