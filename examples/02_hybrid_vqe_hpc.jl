# Example 2: HPC-style hybrid VQE workflow using `login_with_token` (in-memory
# auth, no `~/.qnx/auth` writes), `with_project`, and batched `execute`.
#
# Usage:
#   export NEXUS_REFRESH_TOKEN="<your myqos_oat token>"
#   julia --project=examples examples/02_hybrid_vqe_hpc.jl

using Guppy
using QNexus

@guppy function tfim_vqe_circuit(θ::Vector{Float64}, basis::String)
    qs = qubits(2)
    ry(qs[1], θ[1])
    ry(qs[2], θ[2])
    qs[2] ⊻= qs[1]
    ry(qs[1], θ[3])
    ry(qs[2], θ[4])
    if basis == "XX"
        h(qs[1])
        h(qs[2])
    end
    result("bits", measure(qs))
end

function main()
    tok = get(ENV, "NEXUS_REFRESH_TOKEN", "")
    isempty(tok) && error("Set NEXUS_REFRESH_TOKEN before running this example.")

    login_with_token(tok)
    proj = get_or_create_project("TFIM-VQE-HPC")
    backend = HeliosConfig(;
        system_name     = "Helios-1E",
        emulator_config = HeliosEmulatorConfig(;
            simulator   = StatevectorSimulator(; seed = 42),
            error_model = NoErrorModel()
        )
    )

    θ = [0.3, 0.3, 0.2, 0.2]
    with_project(proj) do
        pkg_zz = compile(tfim_vqe_circuit, θ, "ZZ")
        pkg_xx = compile(tfim_vqe_circuit, θ, "XX")
        res_zz, res_xx = execute(
            [pkg_zz, pkg_xx], [2000, 2000], backend;
            name = "tfim_step_1"
        )
        println("⟨Z₁Z₂⟩ = ", QNexus.z_expectation(res_zz, "bits"))
        println("XX counts = ", QNexus.bitstring_counts(res_xx, "bits"))
    end
end

main()
