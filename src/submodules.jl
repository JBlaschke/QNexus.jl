# Python `qnexus`-style submodule namespaces (`import QNexus as qnx; qnx.devices.get_all()`)

"""
    QNexus.auth

Namespace mirroring Python `qnexus.auth`.
"""
module auth
    using ..QNexus: login, login_with_credentials, login_with_token,
        logout, is_logged_in, get_token_expiry
end

"""
    QNexus.devices

Namespace mirroring Python `qnexus.devices`.
"""
module devices
    import ..QNexus
    const get_all = QNexus.list_devices
    const status  = QNexus.device_status
end

"""
    QNexus.projects

Namespace mirroring Python `qnexus.projects`.
"""
module projects
    import ..QNexus
    const get_all       = QNexus.list_projects
    const get           = QNexus.get_project
    const create        = QNexus.create_project
    const get_or_create = QNexus.get_or_create_project
    const update        = QNexus.update_project
    const delete        = QNexus.delete_project
    const add_property  = QNexus.add_property
end

"""
    QNexus.hugr

Namespace mirroring Python `qnexus.hugr`.
"""
module hugr
    import ..QNexus
    const upload          = QNexus.upload_hugr
    const get_all         = QNexus.list_hugrs
    const get             = QNexus.get_hugr
    const download_bytes  = QNexus.download_hugr_bytes
    const update          = QNexus.update_hugr
    const cost_confidence = QNexus.estimate_cost
end

"""
    QNexus.jobs

Namespace mirroring Python `qnexus.jobs`.
"""
module jobs
    import ..QNexus
    const get_all           = QNexus.list_jobs
    const get               = QNexus.get_job
    const status            = QNexus.job_status
    const wait_for          = QNexus.wait_for
    const cancel            = QNexus.cancel_job
    const retry_submission  = QNexus.retry_job
    const delete            = QNexus.delete_job
    const results           = QNexus.job_results
    const cost              = QNexus.job_cost
    const cost_confidence   = QNexus.job_cost_confidence
    const execute           = QNexus.execute
    const start_execute_job = QNexus.start_execute_job
end

"""
    QNexus.results

Namespace mirroring Python `qnexus.results`.
"""
module results
    import ..QNexus
    const get      = QNexus.fetch_qsys_result
    const download = QNexus.download_result
end

"""
    QNexus.context

Namespace mirroring Python `qnexus.context`.
"""
module context
    using ..QNexus: set_active_project!, get_active_project,
        with_project, with_properties, with_client
end
