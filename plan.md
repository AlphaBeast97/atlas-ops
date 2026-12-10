# Complete Plan: Local Kubernetes Operations Dashboard and Resilience Lab

## 1. Goal

Build a local Kubernetes lab that can be recreated from project files, hosts two distinct sample websites with replicas across two logical sites, and demonstrates workload availability during bounded load and controlled failures. A separate read-only dashboard reports platform and application health.

The websites are the applications under test. The dashboard is an operational view of the cluster and website deployments; it does not administer or mutate the cluster.

## 2. Boundaries and safety

- Site A and Site B are logical failure domains on one laptop, not independent physical sites.
- The lab has one Kubernetes control plane. If it stops, the Kubernetes API is unavailable. This limitation is documented.
- The demo is stateless. There is no replicated application data or production disaster-recovery claim.
- NetworkPolicy enforcement is not assumed. It is an optional later phase only after the selected CNI is verified to enforce policies.
- Load tests can target only the lab's verified local endpoint. The script has fixed duration, concurrency, and request-rate ceilings; it rejects arbitrary public targets.
- `preflight` is read-only. Missing prerequisites are handled by a separate, explicit `install` command that shows what it will do and asks before host-level package changes.
- Container images and project dependencies may be downloaded. Host packages installed by this project are recorded. `uninstall` only attempts to remove packages the project itself installed and leaves them in place if removal could affect other software. It never removes pre-existing tools or Docker.
- `teardown` removes only the Minikube profile created and marked by this lab. It never silently reuses, overwrites, or deletes another profile.
- Do not run project commands with `sudo` unless a specific install/uninstall action has been explained and explicitly approved.

## 3. Topology

```text
Laptop (Linux, Docker driver)
└─ Minikube profile: atlas-lab
   ├─ control-plane node (1.8 GiB, 2 CPUs; dashboard UI/API)
   ├─ worker node: Site A (1.8 GiB, 2 CPUs)
   └─ worker node: Site B (1.8 GiB, 2 CPUs)

   atlas-demo namespace:
     Hearthside Coffee: 2 replicas, one on each site (phase 4)
     Ridgeline Supply: 2 replicas, one on each site (phase 4)
   atlas-dashboard-ui: 2 replicas, pinned to the control-plane node (phase 5)
   atlas-dashboard-api: 2 replicas, pinned to the control-plane node (phase 5)
   Website Services: Hearthside :30080 and Ridgeline :30082
   Dashboard Service: NodePort :30081
   Local host endpoint: validated route to Services, bound to localhost (later phase)
```

The demo websites are spread across the two worker nodes. The dashboard UI and API are pinned to the control-plane node so a Site A or Site B worker outage does not interrupt monitoring. A control-plane outage still makes live dashboard data unavailable. The website Services and tested local host endpoints must route to healthy replicas rather than pinning tests to a single pod.

### Resource profile

Resource availability varies by machine and over time, so preflight measures CPU, memory, and free disk space on the filesystem containing the project.

- Target a total Minikube node budget of about 5.3 GiB (1,800 MiB per node), with a hard ceiling of 5.5 GiB.
- Pin the Kubernetes version to `v1.35.1`, which is supported by Minikube 1.38.1. Use Minikube's matching `kubectl` for cluster commands rather than relying on the host client's version.
- Keep the dashboard, metrics, and demo pods within explicit CPU and memory requests/limits.
- Require at least 6 GiB currently available RAM and 15 GiB free disk for the full profile; otherwise stop before creating the cluster and offer the `lite` profile.
- The `lite` profile has one control plane and one worker. It is for dashboard development only and cannot demonstrate Site A/Site B failover.
- Validate the actual memory limits and host endpoint behavior during setup; do not assume Docker-driver networking works until a smoke test passes.

## 4. Components

| Component | Choice | Scope |
|---|---|---|
| Cluster | Minikube with Docker driver | One profile, one control plane, two workers |
| Demo websites | Hearthside Coffee and Ridgeline Supply; 2 replicas each | Separate branded sites and Services; each replica pair spans both logical sites |
| Dashboard UI | Vite + React + TypeScript, built and served by nginx | Mock-data mode for development without a cluster |
| Dashboard API | Node.js + TypeScript, 2 replicas | Read-only Kubernetes and metrics API access |
| Metrics | Minikube metrics-server add-on | Current CPU/memory readings; no historical metrics promised |
| Load test | k6 in a container | Fixed local target and hard run limits; no host k6 installation |
| Automation | Ansible Core playbooks, Kubernetes manifests, and a thin Bash entrypoint | Use Ansible for idempotent cluster lifecycle, node labels, status, and Kubernetes configuration; Bash handles prompts and ownership guards |
| Hardening | Non-root containers, dropped capabilities, read-only filesystems where compatible | Dashboard reports checks against declared pod settings |

### Dashboard permissions

- The UI receives no Kubernetes credentials.
- The API gets cluster-wide read access only to nodes, pods, events, and metrics; its deployment/service reads are limited to the `atlas-demo` namespace. It cannot read Secrets or change cluster resources.
- The API needs an authenticated Kubernetes identity; demo and UI pods do not receive unused service-account tokens.
- The dashboard labels security checks as checks of declared configuration, not proof of overall cluster security.

## 5. Commands and dependency lifecycle

```bash
./lab.sh install     # Check missing prerequisites; show actions and request approval
./lab.sh preflight   # Read-only readiness checks
./lab.sh setup       # Create the dedicated profile and label its workers
./lab.sh deploy      # Deploy and verify two websites (four replicas total)
./lab.sh dashboard   # Build and deploy the read-only UI/API and metrics-server
./lab.sh up          # Preflight, set up if needed, deploy, and show status
./lab.sh status      # Print profile, node, label, and pod summary
./lab.sh test        # Run bounded load and failure scenarios; write reports/
./lab.sh backup      # Archive project configuration/manifests for recovery
./lab.sh restore     # Validate and restore a project backup
./lab.sh teardown    # Remove only the lab-owned Minikube profile
./lab.sh uninstall   # Remove project-local artifacts and eligible tracked packages
```

The current machine is Arch Linux and already has Docker, Minikube, kubectl, Node.js, npm, and uv. k6 is not installed on the host and will run from a container image. The installer will check the actual system rather than assume this inventory remains true.

Python dependencies, including Ansible Core and its Kubernetes client, use uv with a project-local `.venv`, cache, and managed Python install directory, plus tracked `pyproject.toml`/`uv.lock`; do not install Python packages globally with pip. Ansible collections are installed from tracked `requirements.yml` into a project-local, gitignored `collections/` directory. For missing host tools, `install` must identify the exact package(s), use the detected supported package manager, ask before installing, and record what it installed. It must not upgrade the whole system, install unrelated tools, or remove packages it did not install. `uninstall` must not use a broad autoremove. Project dependencies and generated build files stay in the project directory; Docker images remain cached unless a separate, explicit cleanup option selects lab-owned images.

Ansible runs against `localhost` using a local connection—no SSH agents or remote hosts are required. The Bash entrypoint retains preflight, confirmation, and profile-ownership checks. Ansible playbooks call Minikube's CLI where Minikube has no native Ansible module, then use `kubernetes.core` modules for Kubernetes API state. An owned but incomplete profile can be recovered after a fresh confirmation; unrelated profiles are never changed. Playbooks must be safe to repeat; after the first successful converge, a second run should report `changed=0` when the environment has not drifted.

The code will live in an `atlas-lab/` subdirectory so the supplied `Lec Material/` folder remains untouched. No remote repository or publication is assumed.

The Git repository will be initialized locally at the project folder root. Track the plan, source/configuration, tests, diagrams, presentation source and `.pptx`, curated test evidence, and demo runbook. Do not track the supplied course handouts, local cluster state, dependency caches, secrets, temporary logs, or generated backup archives. Do not configure a remote. Keep commits small and scoped; do not create a commit unless requested.

## 6. Preflight

Report PASS, WARN, or FAIL and exit non-zero on FAIL. `preflight` does not install packages, change sysctl settings, pull images, or modify Minikube profiles.

1. Confirm supported Linux distribution and Bash.
2. Confirm Docker CLI and reachable daemon; report a clear install path if missing.
3. Check Minikube, kubectl, Node.js/npm, uv, and the project-local Ansible/collection environment.
4. Check current available memory, free disk, and logical CPU count for the selected profile.
5. Check required localhost ports are available.
6. Detect an existing `atlas-lab` profile and stop without changing it. Only a profile with this lab's ownership marker may be removed by the explicit teardown flow.
7. Check registry/network reachability without pulling images; actual image pulls happen during setup.
8. Check inotify limits. If low, print the exact suggested command but do not run `sysctl` or request privilege automatically.
9. After the demo Service is deployed, verify a host-to-Service smoke test. Do not start load or failure tests unless the endpoint is reachable through a stable Service path.

## 7. Scenarios and measurements

| Scenario | Action | Measure |
|---|---|---|
| Pod loss | Delete one replica of either website during load | Per-website failed-request ratio, replacement readiness time, replica count |
| Site A worker outage | Stop only the verified Site A node container while both website URLs receive load; wait for both workloads to fail over to Site B | Per-website failed-request ratio, sustained recovery time, 2/2 Ready replicas on Site B |
| Site A recovery | Start that same lab-owned node container, then replace one Site B replica per workload | Time to Ready and restored one-replica-per-site placement |
| Resource view | Run bounded load while watching the dashboard | CPU/memory readings, pod health, restarts |
| Control-plane degradation | Document by default; optional controlled demonstration | Kubernetes API availability versus already-running service behavior |
| Backup/recovery | Restore project configuration from a generated archive and rebuild | Archive validation and successful redeployment |

The load tests target both validated website Service endpoints that users reach. They must not use a `kubectl port-forward` to one selected pod. If a stable host-to-Service route cannot be established with the Docker driver, stop and use an explicitly reported in-cluster test mode; do not claim that it tested the host-facing path.

**Failure timing:** Do not hard-code a 40-second result. Node detection, endpoint updates, and pod tolerations affect observed behavior and vary by configuration. Record the injected failure time, request errors, and time to a sustained successful-response window. Report error percentage separately so a brief or partial outage is not described as zero impact.

**Recovery behavior:** A worker returning to Ready does not automatically rebalance already-running pods. The Site A test explicitly replaces one replica per website after recovery and verifies one Ready replica per site; this test-only action must not be described as automatic Kubernetes rebalancing.

**Disruption budget:** A PDB protects against some voluntary disruptions; it does not prevent an abrupt node failure. The tests must not present it as protection from Site A loss.

**Optional tuning:** Compare default and tuned node-detection behavior only after the baseline works. Any Minikube control-plane setting must be verified for the installed version, isolated to the lab profile, and reported as an experiment rather than a guaranteed improvement.

**Definitions:**

- **Failed-request ratio:** failed requests divided by all requests in the scenario.
- **Sustained recovery time:** time from the injected failure to the first configured continuous window of successful responses.
- **Availability evidence:** sustained recovery time and failed-request ratio together; neither metric alone proves zero downtime.

## 8. Backup and recovery scope

There is no application database to replicate. The backup exercise covers the project configuration, Kubernetes manifests, dashboard definitions, and generated test evidence selected by the user. Restore validates the archive, restores those files to a separate destination, and rebuilds the lab from them. It must not overwrite the source project or claim an off-site backup unless one is actually configured.

## 9. Repository layout

```text
atlas-lab/
├── lab.sh
├── ansible.cfg
├── config/        # Profile, resource budget, ports, and version requirements
├── scripts/       # Preflight, install, setup, test, backup, restore, teardown
├── inventory/     # Localhost inventory
├── playbooks/     # Cluster lifecycle, status, Kubernetes configuration
├── requirements.yml # Pinned Ansible collection requirements
├── collections/   # Installed collection dependencies; gitignored
├── k8s/           # Namespace, workloads, RBAC, PDB, probes, spread rules
├── sites/         # Two distinct static demo websites and their assets
├── web/           # Vite dashboard UI
├── api/           # Read-only telemetry API
├── loadtest/      # Bounded k6 scenarios
├── chaos/         # Guarded pod/node failure scenarios
├── reports/       # Curated, sanitized test scorecards and evidence; tracked
├── backups/       # Local generated archives; gitignored
├── presentation/  # Slide source, tracked .pptx, demo script, optional recording
├── pyproject.toml # uv-managed Python tooling and dependencies
├── .python-version # Python runtime managed by uv
├── uv.lock        # Locked Python dependency graph
├── .venv/         # Local Python environment; gitignored
├── .uv/           # Local uv cache/interpreters; gitignored
└── docs/          # Topology, runbook, limitations, and course mapping
```

## 10. Phases and verification gates

1. **Plan approval:** Agree on this scope and the safety/resource limits. No implementation changes before approval.
2. **Installer and preflight:** Implement and test read-only checks plus the explicit install/uninstall lifecycle. Install Ansible Core and its collection inside the project environment. Do not create a cluster yet.
3. **Ansible cluster lifecycle:** Use local Ansible playbooks to create, verify, label, inspect, and remove the dedicated profile. Confirm the node budget, site labels, and idempotence. The user runs setup and reports the result before application workloads are added.
4. **Demo workload:** Apply manifests through `kubernetes.core` Ansible modules. Verify probes, resource limits, PDB, spread rules, and localhost Service access.
5. **Dashboard and API:** Verify mock mode, deploy the UI/API with Ansible, and validate live read-only cluster data, metrics availability, replica spread, and bounded RBAC.
6. **Load, failure, and recovery:** Run the capped test, pod-loss test, Site A worker test, recovery test, and scorecard.
7. **Backup, presentation, and documentation:** Test archive restore/rebuild; create a tracked PowerPoint and slide source; prepare a live-demo script and, if useful, a short recording. Include topology, measured outcomes, run instructions, limitations, and course mapping.
8. **Optional:** Add Calico and NetworkPolicies only if resources allow and the enforcement test passes.

Each gate includes commands, expected output, cleanup, and a point for the user to run the local test and report results before proceeding to the next phase.

## 11. What can be verified

The project can validate shell syntax, Ansible playbook syntax/idempotence, TypeScript/Vite builds, Kubernetes manifest structure, installer safeguards, RBAC scope, and mock dashboard behavior. Local cluster placement, Docker-driver endpoint access, resource use, and failure timings must be tested on this laptop. Reports must show measured results, not assumed timings.

## 12. Course mapping

- Web server setup: nginx serves the demo service and dashboard.
- Network devices and protocols: Services, stable endpoints, ports, and the request path.
- Automation: Ansible local playbooks, idempotent desired-state runs, Bash safety wrapper, and declarative Kubernetes manifests.
- Cloud infrastructure: virtual nodes, resource budgets, logical subnets/failure domains, and availability limits.
- Monitoring: dashboard, metrics-server, shell health checks, and alerts/reporting.
- Backup/recovery: configuration archive, validation, restore, and rebuild demonstration.

## 13. Approval

This plan is the implementation boundary. No application, Kubernetes, or installer code should be created until the user approves this plan.
