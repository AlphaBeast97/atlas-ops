<p align="center">
  <img src="./atlas-lab/web/public/atlas.svg" alt="Atlas/Ops logo" width="76">
</p>

<h1 align="center">Atlas/Ops</h1>

<p align="center">
  A local Kubernetes operations dashboard and resilience lab.
  <br>
  Deploy two demo sites, watch cluster health, and measure recovery under controlled failures.
</p>

---

Atlas/Ops builds a small, reproducible Kubernetes environment on one machine. It uses Ansible and Kubernetes manifests to deploy two sample websites across two logical worker sites, plus a read-only dashboard for live cluster and workload health.

## Project introduction

**Muhammad Saad Khan** · University of Lahore · Semester 6

**Degree:** Information Engineering Technology

**Course:** System and Network Administration

> **Scope:** this is a learning and demonstration lab, not a production multi-datacenter platform. Both logical sites share one laptop and one Kubernetes control plane. Failure tests report real request loss; they do not claim zero-downtime failover.

## What it includes

- **Three-node Minikube cluster:** one control plane and two site-labelled workers, each constrained to 2 CPUs and 1,800 MiB RAM.
- **Two demo websites:** Hearthside Coffee and Ridgeline Supply, each with two nginx replicas spread across Site A and Site B.
- **Live dashboard:** React/TypeScript UI and read-only Node.js API showing node capacity and usage, pods, events, metrics, and website replica health.
- **Controlled resilience tests:** bounded HTTP load, pod deletion, Site A worker outage, recovery timing, and replica rebalancing.
- **Rebuildable setup:** Ansible Core, Kubernetes manifests, and project-local Python tooling managed by `uv`.
- **Safety guards:** local Service-route validation, capped test traffic, ownership checks, and confirmation before destructive lab actions.

## Technology stack

| Area | Technologies | Role in Atlas/Ops |
| --- | --- | --- |
| Local infrastructure | Docker, Minikube, Kubernetes **v1.35.1** | Runs the three-node cluster locally with one control plane and two worker failure domains. |
| Platform automation | Bash, Ansible Core, `kubernetes.core` **6.6.0**, YAML manifests | Adds preflight and ownership guards, then configures nodes and deploys workloads. |
| Dashboard UI | React **19**, TypeScript **7**, Vite **8**, Nginx | Builds and serves the live operations dashboard. |
| Dashboard API | Node.js **22**, TypeScript **7**, Node HTTP/HTTPS modules | Serves read-only cluster data by querying the Kubernetes API. |
| Demo websites | Nginx **1.27 Alpine**, HTML, CSS, JavaScript | Hosts the two independent sample websites and their health endpoints. |
| Metrics | Kubernetes metrics-server add-on | Supplies current CPU and memory readings to the dashboard. |
| Resilience tests | Python **3.12+**, standard-library HTTP and concurrency modules | Generates rate-capped local traffic and measures failures, latency, and recovery. |
| Python environment | `uv` | Keeps Python dependencies, the virtual environment, and cache project-local. |

The dashboard API uses Node's built-in HTTP/HTTPS modules to read Kubernetes data; it does not use a Kubernetes client package. Versions above reflect the project configuration: some JavaScript dependencies use compatible version ranges rather than exact pins.

## Architecture

```text
Laptop (Docker driver)
└── Minikube profile: atlas-lab
    ├── Control plane
    │   ├── Atlas/Ops dashboard UI (2 replicas)
    │   ├── Read-only dashboard API (2 replicas)
    │   └── metrics-server
    ├── Site A worker
    │   ├── Hearthside Coffee (1 replica)
    │   └── Ridgeline Supply (1 replica)
    └── Site B worker
        ├── Hearthside Coffee (1 replica)
        └── Ridgeline Supply (1 replica)
```

The websites are exposed through host-facing Minikube NodePort Services. The dashboard UI and API are pinned to the control-plane node, so a worker-site outage does not take down monitoring. A control-plane outage still makes live Kubernetes data unavailable.

## Quick start

Prerequisites are checked by `preflight`. The full profile needs roughly 5.3 GiB for its three nodes, at least 6 GiB of currently available host memory, and 15 GiB of free disk. `install` is optional and asks before installing missing host packages; it currently supports Arch Linux.

```bash
cd atlas-lab

./lab.sh preflight
# If prerequisites are missing and you want the installer:
./lab.sh install

./lab.sh setup
./lab.sh deploy
./lab.sh dashboard
./lab.sh status
```

`setup`, `deploy`, and `dashboard` ask before making changes. Setup creates the dedicated Minikube profile and applies the configured node resource limits. Deployment prints the website and dashboard URLs. Open the dashboard URL to view live cluster state.

For the common path, `./lab.sh up` runs preflight, creates or recovers the owned cluster, deploys the two websites, and prints status. It does **not** deploy the dashboard; run `./lab.sh dashboard` separately.

## Commands

Run commands from `atlas-lab/`.

| Command | Purpose |
| --- | --- |
| `./lab.sh preflight` | Read-only checks for tools, resources, and disk space |
| `./lab.sh setup` | Create or recover the lab-owned three-node cluster |
| `./lab.sh deploy` | Deploy both demo websites |
| `./lab.sh dashboard` | Build and deploy the dashboard and metrics-server |
| `./lab.sh up` | Preflight, set up if needed, deploy websites, and show status |
| `./lab.sh status` | Show the owned profile, nodes, labels, and pods |
| `./lab.sh test load` | Run bounded baseline traffic against both websites |
| `./lab.sh test pod-loss` | Delete a Site A website pod during load |
| `./lab.sh test site-outage` | Stop and restore the Site A worker during load |
| `./lab.sh test all` | Run baseline, pod-loss, and Site A outage sequentially |
| `./lab.sh down` | Remove the owned cluster and its workloads after confirmation |
| `./lab.sh uninstall` | Remove only eligible host packages recorded by this lab |

`down` is an alias for `teardown`. It removes only the Minikube profile created and marked by this project; it does not remove project files, Python environments, other profiles, or pre-existing host packages.

### Running resilience tests

Tests verify both local website routes before sending traffic. They refuse arbitrary public targets and do not fall back to a port-forward. By default, each website receives 50 requests/second, with a 100 requests/second per-website hard cap:

```bash
./lab.sh test load
./lab.sh test pod-loss --rate 50
./lab.sh test site-outage --rate 50
./lab.sh test all
```

`test all` asks once before running and may generate up to 84,000 requests over 14 minutes at the default rate. At `--rate 100`, the combined cap is 168,000 requests. Failure tests affect only the lab-owned profile; the Site A scenario attempts to restart its worker if interrupted.

## Measured example

One local run on **December 11, 2026**, at 50 requests/second per website produced:

| Scenario | Hearthside failed requests | Ridgeline failed requests | Result |
| --- | ---: | ---: | --- |
| Baseline load | 0 / 2,955 (0%) | 0 / 2,954 (0%) | Both Services responded successfully |
| Pod loss | 0 / 1,604 (0%) | 0 / 1,604 (0%) | Replacement pod became Ready in 4 seconds |
| Site A outage | 1,374 / 7,230 (19.00%) | 1,271 / 7,267 (17.49%) | Both workloads failed over; traffic disruption was measurable |

During the worker outage, Kubernetes marked Site A unavailable after 46 seconds. Both workloads reached 2/2 Ready replicas on Site B within 13 seconds of that detection. The first 10-second continuous success window was observed after 78.4 seconds for Hearthside and 63.8 seconds for Ridgeline. Site A returned to Ready, and one-replica-per-site placement was restored 122 seconds after injection.

These are measurements from one laptop and one run, not guaranteed timings or an availability SLA. In particular, failover completed, but the Site A test was **not** zero-downtime.

## Dashboard and permissions

The dashboard refreshes live cluster state and current CPU/memory metrics. It shows each node's configured capacity rather than the host-wide capacity Kubernetes may report for Docker-backed nodes. Trend charts are collected while the page is open; they are not historical metrics storage.

The API has read-only Kubernetes access. Its access to website Deployments and Services is limited to the `atlas-demo` namespace; it cannot read Secrets or mutate cluster resources. The UI receives no Kubernetes token. Security indicators describe declared workload configuration; they are not a security audit or penetration test.

## Development checks

From `atlas-lab/`:

```bash
./lab.sh python run --no-sync python -m unittest discover -s tests -p 'test_load_test.py'
./lab.sh python run --no-sync ansible-playbook --syntax-check playbooks/cluster.yml playbooks/demo.yml playbooks/dashboard.yml
cd web && npm run lint && npm run build
```

## Limitations

- Site A and Site B are logical worker failure domains on the same laptop, not independent sites or datacenters.
- The lab has one control plane; when it is unavailable, the dashboard cannot fetch live cluster state.
- Demo websites are stateless and have no replicated database or persistent application data.
- Kubernetes does not automatically rebalance already-running pods when Site A returns. The test explicitly replaces replicas and verifies their placement.
- NetworkPolicy enforcement is not claimed unless a policy-capable CNI is separately installed and verified.
- Backup/restore automation and presentation materials are planned work; they are not currently exposed as lab commands.

See the [project plan](./plan.md) for the course scope, safety boundaries, verification gates, and remaining work.
