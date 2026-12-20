using Documenter
using QNexus

DocMeta.setdocmeta!(QNexus, :DocTestSetup, :(using QNexus); recursive = true)

makedocs(;
    modules   = [QNexus],
    sitename  = "QNexus.jl",
    authors   = "Johannes Blaschke",
    repo      = Documenter.Remotes.GitHub("JBlaschke", "QNexus.jl"),
    checkdocs = :exports,
    format    = Documenter.HTML(;
        prettyurls          = get(ENV, "CI", "false") == "true",
        canonical           = "https://JBlaschke.github.io/QNexus.jl",
        edit_link           = "main",
        size_threshold_warn = 250 * 1024,
        size_threshold      = 500 * 1024,
        assets              = String[]
    ),
    pages = [
        "Home" => "index.md",
        "Guides" => [
            "Getting Started"      => "guides/getting_started.md",
            "HPC & Guppy.jl"       => "guides/hpc_and_guppy.md",
            "Backends & Results"   => "guides/backends_and_results.md"
        ],
        "API Reference" => "api.md"
    ]
)

deploydocs(;
    repo         = "github.com/JBlaschke/QNexus.jl.git",
    devbranch    = "main",
    push_preview = true
)
