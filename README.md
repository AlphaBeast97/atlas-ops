# Atlas/Ops

![Atlas/Ops mark](./atlas-lab/web/public/atlas.svg)

The current lab has a guarded three-node Minikube cluster, two distinct sample websites, and a read-only infrastructure dashboard/API. Each website has two nginx replicas, with one replica on each logical site. Ansible Core runs locally through uv and manages cluster setup, node labels, workloads, status, and teardown. `lab.sh` keeps the user prompts and ownership checks. Any Python tooling uses uv and a project-local `.venv`; do not use global pip installs.

The lab files are in [`atlas-lab/`](./atlas-lab/). Run the following commands from that directory:

```bash
cd atlas-lab
./lab.sh help
./lab.sh preflight
./lab.sh install
./lab.sh uninstall
./lab.sh setup
./lab.sh deploy
./lab.sh dashboard
./lab.sh up
./lab.sh status
./lab.sh test load
./lab.sh test all
./lab.sh down
./lab.sh teardown
./lab.sh python sync --locked
```

`./lab.sh down` removes the entire lab-owned Minikube profile, including its nodes, demo sites, and dashboard, after interactive confirmation. It is an alias for `./lab.sh teardown`; it does not remove project files, Python environments, host packages, or other Minikube profiles.

`preflight` makes no changes. `install` and `uninstall` require interactive approval before host package changes and currently support Arch Linux. They never upgrade the full system, start services, or remove packages not recorded as installed by this project. uv-managed Python dependencies and virtual environments stay under this project directory; the `kubernetes.core` collection is installed under `collections/`.

Use `./lab.sh python run <script.py>` to run Python tooling. uv stores the virtual environment, cache, and managed interpreters inside `atlas-lab/`; `atlas-lab/pyproject.toml` and `atlas-lab/uv.lock` are tracked. Do not use global pip. The Ansible inventory targets localhost; playbooks and collection requirements are tracked alongside the Kubernetes manifests.

For a non-mutating playbook syntax check, run:

```bash
./lab.sh python run --no-sync ansible-playbook --syntax-check playbooks/cluster.yml
```

The cluster playbook uses Minikube's CLI for cluster lifecycle and matching-version `kubectl` operations; it explicitly selects the lab profile and uses `kubernetes.core` modules for node discovery and labels. Each Docker node is limited to 2 CPUs and 1,800 MiB of memory (about 5.3 GiB total); the playbook verifies and enforces both limits because Kubernetes otherwise reports the host's total CPU and memory on each node. Long startup and readiness tasks report polling progress every 10 seconds. It requires the approval marker created by `./lab.sh setup`. If setup fails, rerun `./lab.sh setup`; the wrapper checks the marker, rechecks resources, and asks for confirmation before recovering the owned profile.

`./lab.sh deploy` asks before applying both nginx websites. Hearthside Coffee and Ridgeline Supply are separate apps with separate Services and URLs; each has two Ready replicas, one on Site A and one on Site B. Each page polls its own `/healthz` endpoint and displays its service status. The workloads use HTTP probes, explicit resource limits, non-root read-only containers, and individual PDBs. Ansible smoke-tests both host URLs and verifies that each website returns its own content. The static site sources live under `atlas-lab/sites/`; Ansible mounts them from ConfigMaps.

Run `./lab.sh deploy` first. Then `./lab.sh dashboard` asks before building/loading the local UI and API images, enabling Minikube's metrics-server add-on, and applying the dashboard resources. Each built image receives a content-derived tag so a rebuild changes the Deployment template and rolls out the new image instead of reusing a stale `:local` image. The dashboard shows each node's configured CPU/memory limit alongside live per-node usage; usage percentages are calculated against that node's 2-CPU/1,800-MiB limit rather than the host-sized capacity reported by the Kubernetes API. It also shows CPU/memory trend graphs (up to six minutes of samples collected while the page is open), pod health/restarts, the 12 most recent events, and a separate list of recent warnings. The dashboard refreshes every five seconds after each response completes, without overlapping poll requests; unchanged events remain visible until newer events arrive. The UI limits a dashboard fetch to six seconds and keeps the last successful snapshot visible with a stale-data status if refresh fails. Its Nginx proxy retries a failed API request against the second replica. Separate available/ready-replica cards link to both websites. The dashboard also checks each website's declared non-root, read-only filesystem, no-privilege-escalation, and dropped-capability settings; these are configuration checks, not a vulnerability scan or penetration test. The UI and API each run two replicas pinned to the Minikube control-plane node, so Site A/B worker outages do not interrupt the dashboard. A control-plane outage still makes live cluster data unavailable. API health probes tolerate brief slow responses before reporting not-ready or restarting a pod. The API can read nodes, pods, events, and current metrics; its access to website Deployments and Services is limited to the `atlas-demo` namespace. It cannot read Secrets or change cluster resources. The UI gets no Kubernetes token. After deployment, open the URL printed by Ansible (the dashboard NodePort is `30081`). Metrics-server may take time to produce its first samples; cluster state remains available while the graphs wait for metrics.

`./lab.sh up` runs preflight, creates or recovers the cluster only when needed, deploys both demo websites, and shows status. It does not currently build or deploy the dashboard; use `./lab.sh dashboard` separately. When the owned cluster is already running, low RAM/disk/CPU readings are warnings rather than new-cluster blockers; strict resource gates still apply before cluster creation or recovery. Setup and deployment confirmations remain in place; host package installation is still a separate command.

The Docker-driver NodePort URLs are host-facing Minikube Service endpoints (for example, `192.168.49.2:30080` for Hearthside and `192.168.49.2:30082` for Ridgeline). Test commands verify each URL and its website identity before sending traffic; if either host route is unavailable, the test stops rather than using a port-forward or in-cluster fallback.

The load generator sends requests concurrently instead of sleeping between each request. By default, `./lab.sh test load` runs for 60 seconds at 50 requests/second per website (up to 6,000 total requests); up to 64 requests per site can be in flight. Tune intensity with `--rate N`, capped at 100 requests/second per website. Each result includes observed throughput so a constrained run does not imply it achieved its target rate. `./lab.sh test pod-loss` deletes one Ready Hearthside pod on Site A during 180 seconds of load. `./lab.sh test site-outage` stops only the verified Site A worker, waits for Kubernetes to detect it and for both websites to reach 2/2 Ready replicas on Site B, holds it down for 20 seconds, then restarts it; its load window is capped at 600 seconds. Demo pods tolerate an unreachable or not-ready worker for 10 seconds, and soft topology spreading allows replacements on the surviving site. Before failure scenarios, the test restores one Ready replica per site if a previous interrupted run left the workloads concentrated on one site. After Site A is Ready, the test replaces one replica per website to restore one Ready replica per site; Kubernetes does not automatically rebalance existing pods. `./lab.sh test all` asks once and runs the baseline, pod-loss, and worker-outage scenarios sequentially (up to 14 minutes and 84,000 requests at the default rate). The maximum `--rate 100` combined run is capped at 168,000 requests. Failure scenarios require interactive confirmation. The Site A test attempts to restart its worker on interruption or command failure. Tests report HTTP failures, latency percentiles, and (where observed) the time to a continuous 10-second success window; the Site A test also reports failover placement and node recovery time. Request failures are measurements, not hidden or treated as zero impact. These tests affect only the lab-owned profile and both demo Services. They do not test control-plane failure. Both logical sites are Minikube workers on the same laptop, so these scenarios demonstrate Kubernetes behavior, not independent datacenter availability. Keep both demo sites and the dashboard open to observe the test; no load or failure test runs automatically during setup or deployment.

Run the load-runner safety and metric unit tests without touching the cluster, from `atlas-lab/`:

```bash
./lab.sh python run --no-sync python -m unittest discover -s tests -p 'test_load_test.py'
```

Run `./lab.sh preflight` before cluster creation. `setup` uses a three-node Minikube profile with one control plane and two site-labeled workers; `teardown` requires an ownership marker and interactive confirmation. Backup and restore commands remain unavailable until their implementation phases.
