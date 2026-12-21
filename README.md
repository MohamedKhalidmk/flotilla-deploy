<p align="center">
  <img src="assets/flotilla-deploy.png" width="190" alt="Flotilla, deployed: a captain duck and two sailor ducklings, each on a cloud">
</p>

<h1 align="center">Flotilla, deployed</h1>

<p align="center"><b>A real 27B model, a router that picks how to think, and three clouds.</b><br>
Qwen3.8-27B at 4 bits on one AWS GPU, the API with the stage 3 router on Azure, monitoring and the model registry on
Google.</p>

<p align="center">
  <img src="https://img.shields.io/badge/clouds-AWS%20%C2%B7%20Azure%20%C2%B7%20Google-2A2723?style=flat-square" alt="clouds: AWS, Azure, Google">
  <img src="https://img.shields.io/badge/load%20test-0%20of%20315%20failed-F2C230?style=flat-square" alt="load test: 0 of 315 failed">
  <img src="https://img.shields.io/badge/serving-vLLM-2A2723?style=flat-square" alt="serving: vLLM">
  <img src="https://img.shields.io/badge/license-Apache--2.0-C8362E?style=flat-square" alt="license: Apache 2.0">
</p>

<p align="center"><a href="docs/media/flotilla-demo.mp4"><img src="docs/media/video-poster.png" width="92%" alt="Demo video: the dashboard with 32 people asking at once"></a><br>
<b><a href="docs/media/flotilla-demo.mp4">Watch the demo</a></b> (under a minute): load test, a release, a rollback, real answers</p>

This is how [Flotilla](https://github.com/MohamedKhalidmk/Flotilla) runs as a service. The research, the routes and how
the router was trained are in that repo; the clusters, releases, monitoring and tests are here.

---

## 🧭 How it fits together

<p align="center"><img src="docs/architecture.svg" width="100%" alt="A user calls the API on Azure; it calls vLLM on AWS; Google collects metrics and holds the router policy"></p>

<p align="center">Router details and benchmarks: see the Flotilla model card</p>
<!-- link to be added -->

- **AWS** runs only vLLM, on the host. It listens on localhost, behind one TLS port.
- **Azure** (AKS, two small CPU nodes) runs the API. For each question the router picks one of 7 routes, then keeps the
  answer or runs a second route.
- **Google** (k3s on one VM) runs Prometheus, Grafana and MLflow. The API downloads its router policy from MLflow at
  start and checks its hash.
- **Between clouds**, both ends of every link show a certificate, and each port is open to known addresses only.
- **Some routes run programs the model wrote.** The API containers therefore hold no secret and can reach only the
  gateway to the other clouds.

## 📊 The numbers

Measured on 2026-12-21 on one L40S (g6e.xlarge), through the public door of the API.

### Accuracy

| | Right | |
|---|---|---|
| **All** | **56 of 60 (93.3%)** | 95% interval 84.1 to 97.4 |
| Math (GSM8K-Platinum) | 20 of 20 | |
| Instructions (IFEval) | 19 of 20 | |
| Science (MMLU-Pro) | 17 of 20 | |

Public questions, from sets the router was not trained on. Sixty questions show that the live system works; they are not
a benchmark. An earlier run got 55 of 60, with 2 requests lost to a package missing from the image, since fixed.

### Speed and cost

| Users at once | Questions | Failed | p50 | p95 | p99 | First token, p50 | Tokens/s | Answers/s | US$ per 1,000 |
|---|---|---|---|---|---|---|---|---|---|
| 1 | 7 | 0 | 51 s | 97 s | 108 s | 0.20 s | 39 | 0.02 | 22.62 to 24.96 |
| 4 | 25 | 0 | 75 s | 176 s | 212 s | 0.25 s | 146 | 0.05 | 11.47 to 13.04 |
| 8 | 52 | 0 | 76 s | 236 s | 399 s | 0.23 s | 255 | 0.10 | 5.40 to 7.95 |
| 16 | 84 | 0 | 113 s | 373 s | 526 s | 0.29 s | 408 | 0.12 | 4.31 to 6.27 |
| 32 | 147 | 0 | 157 s | 470 s | 659 s | 0.33 s | 593 | 0.17 | 3.14 to 4.63 |

- **Answers are slow because the model thinks at length**, and at 32 users 63% of the questions took a second route.
- **Cost** is GPU time only, at US$1.861 an hour. The low end is the rate while everyone was asking, the high end counts
  the wait for the last slow answers.
- Tokens/s and answers/s are the rates while everyone was asking.
- p99 is rough with this few questions. Each model call could write 8,192 tokens at most here; the accuracy check used
  the full 32,768.
- The mix was 60% math, 20% instructions, 20% science.

| | |
|---|---|
| GPU | 96 to 99% busy, 41.7 of 45 GiB |
| Azure to AWS and back | 7 to 8 ms (p50), 10 ms (p95) |
| Router, per question | 0.09 s (p50), 2.1 s (p95 at 32 users) |
| Routes picked first, 32 users | deep 66%, tools 23%, self-check 7%, forced code 3% |

<p align="center"><img src="docs/media/grafana-load.png" width="92%" alt="Grafana during the 32-user step: no errors, GPU at 100%, about 600 tokens per second"></p>

### Changing it while people use it

With 16 people asking (8 for the last row), on the real system:

| | Result | Questions | Failed |
|---|---|---|---|
| **A new version**: canary, one request in ten, then copy by copy | live in 12 min | 172, all three rows together | **0** |
| **A bad version**: fails its first question | rolled itself back in 57 s, no user reached it | | **0** |
| **A copy removed** on purpose | finished its questions first | | **0** |
| **A copy killed** without warning | lost the 2 questions it was answering | 27 | 2 |

The first try of the good release lost 4 of 192 questions: it removed the canary while the canary was still answering.
Releases now wait for it to finish, which is most of those 12 minutes.

<p align="center"><img src="docs/media/grafana-release.png" width="92%" alt="Grafana during the release and the rollback"></p>

## 🔍 Known limits

- **It is slow.** Half the questions took 51 s or more with one user, and 157 s or more with 32.
- **The router overspends on easy math.** It ran a second route on all 20 GSM8K questions. It was trained on much
  harder ones.
- **The tests are small**: 60 questions for accuracy, 7 to 147 for each load step. The accuracy interval is wide.
- **"Failed" counts errors only.** At 32 users, 1 of 147 questions came back without an answer; the table counts it as
  not failed. Answers were not graded in the load test.
- **The canary saw little traffic.** Questions take minutes, so only 1 user question had finished on it before the good
  release went ahead. A version that is subtly worse could get through.
- **A killed copy loses its open questions.** The caller has to ask again.
- **One GPU, one VM for the hub.** If either is down, new questions fail or new API copies cannot start.
- **Azure to Google latency was not measured.**
- **The demo is a replay.** The charts are drawn from the metrics stored during the real tests, sped up, next to the real
  release log. The three answers are the ones the live API gave.
- **It is not running now.** The Azure cluster was deleted after the tests; the steps below bring it back.
- The releases above ran from a laptop with `ops/release.sh`. The GitHub workflow `cd` calls the same script, but has not
  been run against AKS.
- **The public test runs on a stand-in API**, because the real image is private. The real image passed the same test
  before this repo was published.
- The raw results are in [`loadtest/results`](loadtest/results).

## 🛠️ How to reproduce

You need `aws`, `az`, `gcloud`, `terraform`, `kubectl`, `helm`, `helmfile` and `openssl`, signed in to the three clouds.
Expect about US$2.30 an hour while everything runs, nearly all of it the GPU.

**1. Test it without any cloud.** The same charts, certificates and scripts on one throwaway cluster. It needs no
account and no private image, and also runs on every pull request.

> **The real API image is private, so this test uses a stand-in.** [`dev/fake_api`](dev/fake_api) has the same endpoints,
> replies and metrics, but a made-up router and a fake Qwen behind it. The test checks the deployment: certificates,
> canary, rollback, a killed copy, monitoring. It says nothing about accuracy or speed; those numbers above come from
> the real image and the real model.

```bash
tests/e2e/run.sh
```

**2. Create the clusters.** Each folder has its own variables; copy your addresses into `terraform.tfvars`.

```bash
terraform -chdir=terraform/gcp apply
terraform -chdir=terraform/azure apply
terraform -chdir=terraform/aws-link apply
```

The GPU instance comes from [`aws/`](aws/README.md). `terraform/aws-link` only gives it an address and one open port.

**3. Make the certificates** (kept in `~/.flotilla-certs`, never in the repo).

```bash
ops/certs.sh
```

**4. Google: monitoring, registry, hub.** Then register the router policy.

```bash
export KUBECONFIG=~/.kube/flotilla-gcp.yaml QWEN=<aws address>:8443
ops/secrets.sh google && helmfile -f clusters/google.yaml.gotmpl sync
kubectl -n mlflow port-forward svc/mlflow 5000:80 &
python3 ops/register_policy.py policy.joblib --note "stage 3"
```

**5. Start the GPU server.** Put `INSTANCE_ID=i-...` in `~/.flotilla.env`. It keeps asking while the zone has no GPU free, and turns on the spend limit and the
one-hour idle stop.

```bash
aws/serve/serve.sh up
```

**6. Azure: the API.** The `flotilla-api` image is private. Build your own from the
[Flotilla](https://github.com/MohamedKhalidmk/Flotilla) repo's Dockerfile, set `flotilla.image` and `flotilla.tag`, and
add a `ghcr-pull` secret in namespace `flotilla` if your registry needs a login.

```bash
export KUBECONFIG=~/.kube/flotilla-azure.yaml HUB=<google address>:8443 ALLOWED_IPS=<yours>,<google address>
ops/secrets.sh azure && helmfile -f clusters/azure.yaml.gotmpl sync
ops/smoke.sh <api address>
```

**7. Measure and release.**

```bash
python3 loadtest/prepare.py
API=<api address> PROM=http://localhost:9090 loadtest/sweep.sh "1:300 4:480 8:480 16:600 32:720"   # KUBECONFIG: Google
python3 loadtest/accuracy.py <api address>
ops/release.sh <image tag>                                                                          # KUBECONFIG: Azure
```

**8. Stop paying.**

```bash
aws/serve/serve.sh down
terraform -chdir=terraform/azure destroy
terraform -chdir=terraform/aws-link destroy
gcloud compute instances stop flotilla-k3s --zone us-west1-b
```

## 📁 What's where

| | |
|---|---|
| [`helm/flotilla`](helm/flotilla) | The API, its front door, canary, gateway and network rules |
| [`helm/hub`](helm/hub), [`helm/agent`](helm/agent) | The Google side's TLS port; the metrics sender on Azure |
| [`clusters`](clusters) | What runs on which cloud |
| [`aws/serve`](aws/serve) | The GPU instance as a guarded model server |
| [`ops`](ops) | Certificates, secrets, policy registration, releases |
| [`loadtest`](loadtest) | Load test, accuracy check, results |
| [`tests/e2e`](tests/e2e) | The full test, on a stand-in API and a fake Qwen |
| [`dev/fake_api`](dev/fake_api), [`dev/fake_qwen`](dev/fake_qwen) | The stand-ins the test uses |
| [`compose.yaml`](compose.yaml) | The API and the fake Qwen on your machine: `docker compose up --build` |
