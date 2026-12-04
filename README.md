# DevOps Mini Project - CI/CD + Kubernetes + Monitoring

End-to-end pipeline for `MCA523-5` (DevOps): a small Flask microservice is
built and tested by CI, containerized, deployed to Kubernetes, and
observed with a full Prometheus + Alertmanager + Grafana monitoring
stack.

This builds directly on Lab 7 (Jenkins CI/CD) and Lab 8 (Prometheus /
Alertmanager / Grafana) - same app pattern, same kind-cluster setup, same
Jenkins container, just combined into one pipeline and one namespace
(`miniproject`) with monitoring wired up end-to-end.

## Architecture

```
 GitHub push / Jenkins build
          |
          v
 +-----------------+      +----------------------+      +--------------------+
 |  CI: lint, test  | ---> |  Build Docker image  | ---> | Load image into kind|
 +-----------------+      +----------------------+      +--------------------+
                                                                    |
                                                                    v
                                                      +--------------------------+
                                                      | kubectl apply: app +     |
                                                      | Prometheus + Alertmanager|
                                                      | + Grafana (namespace:    |
                                                      | miniproject)             |
                                                      +--------------------------+
                                                                    |
                                                                    v
                          Prometheus scrapes app pods (annotation-based
                          discovery) -> alert rules fire into Alertmanager
                          -> Grafana dashboards query Prometheus
```

## What's in this project

| Path | Purpose |
|---|---|
| `app/` | Flask app with business endpoints + `/metrics` (Prometheus format) |
| `Dockerfile` | Builds the app image |
| `k8s/` | Namespace, Deployment, Service for the app |
| `monitoring/prometheus/` | RBAC, scrape config (auto pod discovery), alert rules, Deployment, Service |
| `monitoring/alertmanager/` | Alertmanager config, Deployment, Service |
| `monitoring/grafana/` | Datasource + dashboard provisioning, the dashboard itself, Deployment, Service |
| `Jenkinsfile` | Full pipeline: test -> build -> load into kind -> deploy app -> deploy monitoring |
| `.github/workflows/ci-cd.yml` | CI (lint/test/build/validate manifests) + a deploy stage explained below |

### The app (`app/app.py`)

- `GET /` - service info
- `GET /health`, `GET /ready` - liveness/readiness probes
- `POST /orders` - simulates processing an order; fails a configurable
  percentage of the time (`ORDER_FAILURE_RATE`, default 0.15) so there's
  something real for the alert rules to catch
- `GET /load/<n>` - fires `n` simulated orders quickly, for demoing the
  dashboard/alerts live
- `GET /metrics` - Prometheus exposition format: request counts/latency
  histogram, orders-processed counter by status

## Part A - Run the CI/CD pipeline (Jenkins)

Prerequisite: Docker Desktop running with **Kubernetes enabled** (Settings ->
Kubernetes -> Enable Kubernetes, cluster type **kind**, 3 nodes). Check with
`kubectl get nodes` - you should see `desktop-control-plane`,
`desktop-worker`, `desktop-worker2`.

1. From this folder (the one containing `Jenkinsfile`), run the setup script:

   ```powershell
   powershell -ExecutionPolicy Bypass -File .\jenkins\setup-jenkins.ps1
   ```

   It starts Jenkins as `jenkins-miniproject` on `http://localhost:8091`
   (separate from the Lab 7 Jenkins on 8090), installs Docker CLI, kubectl
   and Python inside it, installs the Pipeline / Stage View / Timestamper
   plugins, and creates the admin user and the `miniproject-pipeline` job
   from this `Jenkinsfile` (via `jenkins/init.groovy.d/`). First run takes
   ~10-15 minutes (package and plugin downloads).

   Two things differ from Lab 7, and the script handles both:
   - **Reaching the cluster from inside Jenkins.** Docker Desktop's
     kubeconfig points at `https://127.0.0.1:<port>`, but inside the
     Jenkins container `127.0.0.1` is the container itself. The script
     attaches Jenkins to the `kind` Docker network and gives it a copy of
     the kubeconfig whose server is `https://desktop-control-plane:6443`.
   - **Which user runs kubectl.** Jenkins runs as `jenkins` (home
     `/var/jenkins_home`), so a kubeconfig mounted at `/root/.kube` is never
     read. The kubeconfig is placed at `/var/jenkins_home/.kube/config`.

2. Open `http://localhost:8091`, log in (`admin` / `admin`), open
   **miniproject-pipeline** and click **Build Now**.
3. Watch **Console Output** / the Stage View. The pipeline lints + tests the
   app, builds the image `miniproject-app:build-<N>`, loads it into all
   kind nodes, deploys the app with that tag, deploys Prometheus,
   Alertmanager and Grafana, and finishes with a smoke test that calls the
   app through its Service and checks Prometheus is healthy.

> **Docker socket permission:** if Docker Desktop restarts, the socket
> permissions reset and the Build Docker Image stage fails with
> "permission denied". Re-run
> `docker exec -u root jenkins-miniproject chmod 666 /var/run/docker.sock`
> and build again.

> **Changed the Jenkinsfile?** The job is re-synced from `/project/Jenkinsfile`
> whenever Jenkins starts: `docker restart jenkins-miniproject` (then re-run
> the chmod above).

## Part B - Verify the deployment

```powershell
kubectl get all -n miniproject
```

You should see 2 `miniproject-app` pods, plus one pod each for
`prometheus`, `alertmanager`, and `grafana`, each with a Service.

Since this is a kind cluster, NodePorts aren't reachable directly from
`localhost` - use `kubectl port-forward` (same workaround as Labs 5/6 and
the CIA 3 exam), one per terminal window you want to keep open:

```powershell
kubectl port-forward -n miniproject svc/miniproject-service 8100:80
kubectl port-forward -n miniproject svc/prometheus-service 9090:9090
kubectl port-forward -n miniproject svc/alertmanager-service 9093:9093
kubectl port-forward -n miniproject svc/grafana-service 3000:3000
```

Then open:
- `http://localhost:8100/` - the app
- `http://localhost:9090` - Prometheus (check **Status -> Targets**, your
  app pods should show as `UP` under job `kubernetes-pods`)
- `http://localhost:9093` - Alertmanager
- `http://localhost:3000` - Grafana (login `admin` / `admin`) -> the
  **"Mini Project - App Overview"** dashboard is already provisioned

## Part C - Demonstrate monitoring and alerting live

1. Generate some traffic/load (through the port-forwarded app):

   ```powershell
   curl.exe http://localhost:8100/load/200
   ```

   Run that a few times. Watch the Grafana dashboard panels move:
   request rate, order failure rate, p95 latency, orders-processed by
   status.

2. Push the failure rate up to trigger the `HighOrderFailureRate` alert:

   ```powershell
   kubectl set env deployment/miniproject-app -n miniproject ORDER_FAILURE_RATE=0.8
   curl.exe http://localhost:8100/load/200
   ```

   `kubectl set env` triggers a rolling update, so wait for the new pods
   (`kubectl rollout status deployment/miniproject-app -n miniproject`),
   restart the app port-forward, then send the load. Run the load command
   a few times over ~2 minutes. Check Prometheus -> **Alerts** - `HighOrderFailureRate`
   should go from inactive -> pending -> firing, and then show up in
   Alertmanager at `http://localhost:9093`.

3. Reset it back afterwards:

   ```powershell
   kubectl set env deployment/miniproject-app -n miniproject ORDER_FAILURE_RATE=0.15
   ```

4. To demonstrate the rolling update / self-healing parts covered in
   Lab 5, you can scale or roll a new image the same way as before:

   ```powershell
   kubectl scale deployment/miniproject-app -n miniproject --replicas=4
   kubectl get pods -n miniproject -l app=miniproject-app
   ```

## Part D - GitHub Actions half

1. Push this project to a new GitHub repo.
2. Check the **Actions** tab - the `CI/CD` workflow lints, tests, and
   builds the Docker image, then validates every Kubernetes/monitoring
   YAML file parses correctly (`build-and-test` job), and saves the image
   as a build artifact.
3. The `deploy` job is intentionally a placeholder with an explanation
   printed in its log: GitHub-hosted runners can't reach your local kind
   cluster, so the real deploy in this project happens through the
   Jenkins pipeline (Part A), which runs on the same machine as the
   cluster. The workflow log explains the two real options (self-hosted
   runner, or push-to-registry + a runner with cluster access) without
   actually needing either for this assignment.

## Concepts demonstrated

| Concept | Where |
|---|---|
| CI (lint, unit test) | Jenkinsfile stage 1 / GitHub Actions `build-and-test` |
| CD (build, load, deploy) | Jenkinsfile stages 2-4 |
| Kubernetes Deployment/Service/rolling update | `k8s/deployment.yaml`, `k8s/service.yaml` |
| RBAC | `monitoring/prometheus/rbac.yaml` |
| ConfigMaps | Prometheus config/rules, Alertmanager config, Grafana provisioning |
| Service discovery | Prometheus `kubernetes_sd_configs` (role: pod) + annotations |
| Alerting rules | `monitoring/prometheus/rules-configmap.yaml` |
| Dashboards-as-code | `monitoring/grafana/dashboard.json`, provisioned automatically |

## Troubleshooting

Same two issues you've already hit in earlier labs are the most likely
ones here too:

- **`ErrImagePull` / `ImagePullBackOff`** on a kind cluster: the node
  containers can't pull from the internet or see your local Docker
  cache. The Jenkinsfile already handles this (load-into-nodes stage),
  but if you ever apply manifests by hand, you'll need to repeat the
  `docker save` / `docker cp` / `ctr images import` dance for each node.
- **`ERR_CONNECTION_REFUSED` on a NodePort**: kind doesn't expose
  NodePorts to `localhost` unless configured at cluster creation. Always
  use `kubectl port-forward` instead (see Part B).
