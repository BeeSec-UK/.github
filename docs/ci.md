# BeeSec CI — the house pipeline and the cost rules

One shared pipeline, `.github/workflows/beesec-app.yml` in this repo, runs
CI and deploys for every app-shaped repo (Python Functions `api/` + Vite
SPA `web/` + SWA/Function App, per `orchestrator/standards/stack.md`). A
repo's own workflow is a ~30-line caller naming its resources — the full
input reference and a caller example live at the top of the pipeline file.

## Why it exists

In August 2026 the org ran out of free GitHub Actions minutes mid-month and
every deploy in every repo failed for three days, silently at first. The
minutes were going on structure, not on work: many under-a-minute jobs
(each billed as a full minute plus VM spin-up), no dependency caching,
duplicate runs on rapid pushes, and PR preview deploys nobody used.

## The rules (apply to every repo, templated or not)

1. **No job that finishes in under two minutes gets to be its own job.**
   Fold it into an existing one — the shared pipeline's
   `extra_gate_script` hook exists for exactly this.
2. **Every workflow carries a concurrency group** cancelling superseded PR
   runs. Never cancel an in-flight main deploy.
3. **Cache pip and npm.** `setup-python`/`setup-node` both take a `cache:`
   input — there is no reason to rebuild the toolbox each run.
4. **Deploys on push to main and manual dispatch only.** No PR preview
   deploys.
5. **Changes to `.github/workflows/**` need a maintainer's review** — CI
   changes are spend changes.

## For repos that are not app-shaped

Shell/tool repos (forager, claude-project-setup, pawdit …) keep their own
workflows but follow the same rules — rule 1 is usually the whole saving.

## Runners, and why a run took fourteen minutes

The runner pools today are `beesec-dev` on the GTX, `beesec-prod` on
drone2 for `beesec-release` only, and `beesec-preflight` on the Pi, listed
in the [README](../README.md#runners). The pipeline's default is
`["beesec-dev"]`, and the Mele and the `self-hosted` labels below are no
longer what any caller asks for. This section is kept for the measurements.

In September 2026, when the runner default moved to `self-hosted`, every app's CI queued on
the one org runner, the Mele. Measured on honeycomb on 2026-09-09: pytest
307s, vitest 375s, tsc 63s, the whole test job 14 minutes, against 35s,
90s and 10s for the same steps on a developer laptop. One runner also
means one run at a time, so four PRs and their merges in an afternoon
queue for over an hour, and the 15-minute job timeout is a minute away.

Two things reduce it, and they only work together:

1. **More runners on the same labels.** A workstation registered with the
   default labels (`self-hosted`, `linux`, `x64`) takes the next queued job
   whenever it is on, and is roughly seven times faster than the Mele on
   these suites. `scripts/workstation-runner.sh` does the whole
   registration: download, the tool-cache seed below where it is needed,
   the token through `gh`, and it prints the one `sudo` line that installs
   the service. `--instances 2` on a big box registers two runners so it
   takes two jobs at once, which is how a laptop becomes the machine most
   runs land on while the Mele takes the rest. There is no priority between
   runners: whichever is free takes the next job, and a machine that is off
   takes nothing. By hand, register it at repo level (a repo admin can mint the token
   through `POST /repos/{org}/{repo}/actions/runners/registration-token`)
   or at org level (needs `admin:org` on the `gh` token, then
   `POST /orgs/{org}/actions/runners/registration-token`), with
   `./config.sh --unattended --url <repo or org url> --token <token>
   --labels workstation` from the unpacked runner, then `sudo ./svc.sh
   install && sudo ./svc.sh start` to run it as a service. The Azure
   CLI and the app's apt packages must be present, because the deploy jobs
   land there too. Docker is no longer needed: the SWA deploy uses
   factory's swa-deploy composite action instead of a Docker
   container. The Mele stays the floor: a workstation runner helps
   only while that machine is on.
2. **`parallel_web_gate: true`** in the caller, which runs the web half of
   the gate as its own job beside pytest. With two runners a run takes the
   slower half rather than both; with one runner it gains nothing and costs
   a checkout, which is why it is opt-in.
   A web test that runs a Python script also needs `web_gate_python: true`,
   which installs Python and `requirements_path` in that job. Without it the
   job has only the Python that is on the runner.

Measured on the first workstation runner (honeycomb#204, 2026-09-09): the
web gate 1m52s and pytest 2m54s, against about 8 and 5.5 minutes on the
Mele. One more step on a distribution `actions/setup-python` does not
recognise (Linux Mint reports itself as `Linuxmint`, not Ubuntu): seed the
runner's tool cache once from the matching
[python-versions](https://github.com/actions/python-versions/releases)
asset for the Ubuntu base, with `RUNNER_TOOL_CACHE=<runner>/_work/_tool
./setup.sh`, and touch `<tool cache>/Python/<version>/x64.complete`; the
action then finds it locally and downloads nothing.

The apt step installs only what `dpkg` says is missing, so a runner that
already has the packages never runs `apt-get`, and a workstation without
passwordless sudo is not stopped by it.

## Why a small change still took forty minutes, and what cut it

Measured on honeycomb run 34372785601 (2026-09-09, a workstation runner):
the tests took 49 s and 30 s, and the run took 27 minutes. Set up Python
was 358 s in the gate and 844 s in the deploy, Set up Node 169 s. The log
says why: `Cache hit for: setup-python-…` and, fourteen minutes later,
`Aborting cache download as the download time exceeded the timeout`, then
pip printing `Using cached` from its own `~/.cache/pip` anyway. On a
self-hosted runner the GitHub cache is a tarball of a directory the machine
already has, pulled over a home uplink. The pipeline now asks for it only
where `runner.environment` is `github-hosted`. No caller changes.

Two opt-in narrowings on top of that, both decided in the `pick` job from
the API without a checkout and both falling back to "run everything" the
moment anything is unreadable:

- **`path_gates: true`.** The compare API lists the changed files. `api/`,
  `docs/templates/` and `.github/` are the API half, `web/` and `.github/`
  the web half. A change touching only one half runs only that half's
  tests and deploys only that half; a change touching neither (docs,
  README, scripts, the capability map) runs no tests and deploys nothing.
  A change under `infra/` runs the API half of the gate, pytest and
  `extra_gate_script`, so Bicep template tests run on an infra-only
  change, but it redeploys nothing. The caller's own pipeline file is
  already in the API half through `.github/`.
  The secret scan still runs on every push, in `pick` when the gate is
  skipped. An empty diff, an error body or a diff over the API's 300-file
  cap all mean everything. Needs only `contents: read`.
- **`trust_pr_gate`, retired.** It skipped re-testing a squash merge whose
  tree the PR's head had passed the gate on. Nothing the API returns after
  a PR lands ties that PR's run to the base whose workflow it ran, so the
  trust could be forged (#80). The input is kept and ignored, and every push
  to main runs the gate.

A caller that keeps its own deploy jobs (propolis, apiary) reads the same
verdict from the reusable job's outputs: `if: needs.pipeline.outputs.deploy_api
== 'true'` on its deploy job skips it for a change that never touched `api/`.

The one habit that beats both: one branch with six small commits is one
test run and one deploy; six PRs are six of each, and each merge cancels
the deploy before it under the concurrency group.

## The billing backstop (org owners)

Budget alerts at 75/90% of the Actions allowance under Organisation
Settings → Billing, and a small non-zero spending limit so one busy month
degrades to a few pounds instead of a three-day org-wide outage.
