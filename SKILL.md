---
name: jarvis
description: Work with JARVIS, Stevens Institute of Technology's SLURM GPU cluster at jarvis.stevens.edu. Covers first-time setup (username, SSH key installed with ssh-copy-id so no password or OKTA is needed again, the VPN requirement off campus), logging in and the module system (cuda12.8/toolkit), writing and dry-running sbatch scripts, reading squeue, sacct, sprio and sinfo, pushing code and pulling results, and above all getting a job to START in time. When a job will not start within the wait budget (4 hours by default) it shops for alternatives: other partitions or nodes (gpu-h100sxm, gpu-h100, gpu-h200, gpu-l40s, compute-short), shorter or smaller requests, a no-GPU fallback, or scontrol update on the pending job, and says what each costs the experiment. Use this skill whenever the user mentions JARVIS or Jarvis, the Stevens cluster or HPC, SLURM, sbatch, squeue, srun, sinfo, scancel, scontrol, H100, H200 or L40S partitions, a job that is pending, queued or "hasn't started", queue wait or priority, module load cuda, nvcc on the login node, or moving files to or from the cluster, even when they just say "the cluster" or "the GPU box". Not for Jarvis Labs, the commercial GPU cloud.
---

# JARVIS

Print this once, at the start of your first reply in a session that uses this skill, in a fenced
code block, exactly as written: these three lines and nothing else inside the block, no version or
date appended:

```
 ╦╔═╗╦═╗╦  ╦╦╔═╗
 ║╠═╣╠╦╝╚╗╔╝║╚═╗   Jarvis Skill
╚╝╩ ╩╩╚═ ╚╝ ╩╚═╝   by Tiran Dagan (tdagan@stevens.edu)
```

JARVIS is a free, fairshare-scheduled, shared university cluster: four H100 SXM nodes, four
H100 NVL nodes, three H200 nodes, five L40S nodes, about thirty CPU nodes, Rocky Linux 9.3,
SLURM 23.02.5, GPFS home. There is no root, no Docker, no hourly bill, and no idle GPU: on a
weekday night in December every H100 was busy with 119 jobs waiting behind them. The price of a
job is queue time, and this skill exists to spend as little of it as possible while keeping the
job honest. Everything below was learned from twelve real jobs between September and October
2026 and re-checked live on 2026-12-02; the references hold the evidence.

## What is where

| Need | Read |
|---|---|
| Partitions, limits, nodes, GPUs, modules, storage, support, scheduler weights | `references/cluster_facts.md` |
| The commands: before, during, after a job; reason codes; `scontrol update`; deadline options | `references/slurm_commands.md` |
| **The wait budget, the shop, when to change what, worked cases** | `references/scheduling_playbook.md` |
| Every job this account ran, with waits and placements | `references/job_history.md` |
| Job-script blocks: provenance, GPU-local binding, gating, fallback, telemetry, SIGTERM | `references/job_script_patterns.md`, `scripts/sbatch_template.sh` |
| Symptom → cause → fix | `references/troubleshooting.md` |
| The tool | the `jarvis` command (`scripts/jarvis.sh`, put on the PATH by setup; run it with no arguments for the command list) |

Read the playbook before advising on any pending or slow-to-start job. Read the facts file before
quoting a limit, a module name or a node spec.

## Who the user is, and how the tool knows

The host is always `jarvis.stevens.edu`; the **username is not**. It is the short Stevens AD name
and differs for every person. The tool resolves it from `JARVIS_USER` in the environment, then
`<repo>/.jarvis.conf`, then `~/.jarvis.conf`, then the `User` of an ssh-config entry for the host,
and only then the laptop's `$USER`, which is usually wrong. Run `jarvis conf` to see the
effective values and where each came from. Project settings (remote directory, what to push, what
to pull, modules, build command, the wait budget) live in the repository's `.jarvis.conf`; the
username lives in `~/.jarvis.conf`, written by setup, so that the repository can be shared.

## Setup and configuration

The user needs: a Stevens account with JARVIS access (HPC Access Request Form, with a faculty
sponsor for students), the Stevens VPN when off campus, and an SSH key on the cluster so that
later logins need no password or OKTA prompt. The skill's setup does the key part, and it also
installs the tool as the shell command `jarvis` (a symlink on the PATH), so from then on every
command is `jarvis <command>` from any directory. Before that first setup, or when `command -v
jarvis` finds nothing, call the script by path: `<skill>/scripts/jarvis.sh <command>`.

```
jarvis setup                      # asks for the username; writes ~/.jarvis.conf and a "Host jarvis" ssh alias;
                                     # generates ~/.ssh/id_ed25519_jarvis if needed; installs it with ssh-copy-id;
                                     # verifies that `ssh jarvis` now works without a password
jarvis setup --user jdoe --no-copy   # the non-interactive part only; prints the ssh-copy-id line for the user
jarvis check                      # VPN/DNS, key login, groups and GPU access, CUDA modules, fairshare, your queue
```

The key installation is the one step that needs the user's password and OKTA, so it must run in
the user's own terminal. Inside Claude Code, have them type `! jarvis setup` (before the command exists:
`! .claude/skills/jarvis/scripts/jarvis.sh setup`)
(the `!` prefix runs it in the session with a TTY). If you run setup yourself it stops before the
copy and prints the exact `ssh-copy-id` command for them.

The first failure anyone sees is `ssh: Could not resolve hostname jarvis.stevens.edu`. That is not
a typo: the name resolves only on campus or over the VPN. Say so plainly and ask them to connect.

Access to the H100 and H200 partitions is by Linux group (`jarvis-users-h100`, granted by support
ticket); `gpu-l40s` and the CPU partitions are open to everyone. SLURM **accepts** a job to a
partition the user cannot use and leaves it pending forever with "not in group permitted", so
`check` reports the groups before anything is submitted.

## The working loop

Edit on the laptop → `jarvis push` → `jarvis build` (compiles on the login node, where
`nvcc` exists only after `module load cuda12.8/toolkit`) → `jarvis submit` → `jarvis pull`
brings new files back without overwriting local ones. Never run anything heavy on the login node:
it is shared by about fifty people, it has no GPU and no `nvidia-smi`, and the FAQ forbids it.
Compute nodes are reached only through `sbatch` or `srun`.

**Who submits.** The job belongs to the user: queue position, machine state and cluster etiquette
are theirs to own. Write the script, dry-run it, and when they say to run it, run it:
`jarvis submit SCRIPT [options]` (a dry run, the `--output` directory, then `sbatch`; it prints the
job id). Likewise `jarvis cancel JOBID` and `jarvis modify JOBID KEY=VALUE...` for `scancel` and
`scontrol update`. Three rules: act on the user's word for that job, not on your own initiative;
say in your reply exactly what you ran and the job id; never submit two jobs whose numbers would
compete without writing down which one counts. "Submit it", "run it", "go ahead" and "cancel it"
are the user's word. Everything else the tool does is read-only (`squeue`, `sinfo`, `sacct`,
`sprio`, `sshare`, `scontrol show`, `sbatch --test-only`), plus file sync.

## Getting a job to start in time

The wait budget is how long the user will wait for a **start**; default 4 hours
(`JARVIS_WAIT_BUDGET_H`, or `--budget` on `shop`). Apply it twice.

**Before submitting:**

```
jarvis estimate jobs/myjob.sbatch              # one sbatch --test-only; wait against the budget
jarvis shop jobs/myjob.sbatch                  # if over budget: ~12 dry runs, one table, sorted by start
jarvis queue                                   # free GPUs per node, when running jobs end, who is ahead
```

Within budget: `jarvis submit` it. Over budget: show the shop table and recommend, in this order
of least damage to the measurement, with the cost named beside each:

1. a **partition list** (`--partition=gpu-h100sxm,gpu-h100`, plus `gpu-h200` if the group allows
   it): the H100 partitions share a CPU model and differ in GPU (SXM 80 GB vs NVL 94 GB, both
   `sm_90`), so results must name the GPU; this halved or better every wait it was tried on;
2. an **honest shorter `--time`**, `--time-min`, or **less memory**: nothing measured changes;
3. **fewer GPUs** or a **split job**: part of the work is deferred;
4. **fewer cores**: 16-core GPU allocations here were split across sockets every time and three
   of five had no core on the GPU's socket, so GPU-local placement is no longer guaranteed; only
   with the binding block and a `placement=` label in the log;
5. a **no-GPU fallback** for CPU phases (`compute-short`, priority 500, or the same GPU node type
   without `--gres`): starts in seconds, on a shared node, labelled as such.

Then let the user choose and `jarvis submit SCRIPT <chosen options>`. If the original is over
budget but acceptable "whenever it starts", submit it anyway: a queued job costs nothing and the
estimate is an upper bound that was off by a day in both directions. Add `--deadline=<time>` when
numbers arriving after an hour are worthless.

**After submitting:**

```
jarvis why <jobid>                             # reason, estimate, priority factors, rank, verdict
```

Check at 30 minutes, then every few hours; do not poll in a loop. Act when the estimate is over
budget **and** has not improved since the last reading, in this order: widen the pending job
(`jarvis modify <id> Partition=gpu-h100sxm,gpu-h100`, which keeps its place in line), shrink it
(`jarvis modify <id> TimeLimit=... NumCPUs=... MinMemoryNode=...`: decreases only), queue a
smaller fallback beside it with a stand-down check (`jarvis submit`), and only last
`jarvis cancel <id>` and redesign. Before either of two jobs runs, write down which one's numbers
count.

Three facts that make or break this advice, all verified:

- `sbatch --test-only` assumes every running job uses its full limit. It predicted 10 hours for a
  job that started in 59 minutes, two days for one that started in six seconds, and was exact
  once. Rank options with it; never read it as a clock.
- With a comma-separated partition list, `--test-only` reports only the **first** partition's
  estimate. The tool tests each partition alone; a list's real start is the earliest member.
- Priority is 100,000 × fairshare + 10,000 × partition + 1,000 × age (saturating at 7 days).
  Rank is recent usage; waiting barely moves it; what you can change is what the job needs. The
  scarce unit is the GPU: on the night checked, cores and memory were free on every node.

## Writing a job script

Start from `scripts/sbatch_template.sh`; it carries the blocks that twelve jobs showed to be
necessary. The traps specific to this cluster:

- `#SBATCH --gres=gpu:N` is mandatory on a GPU partition. `gpu:4` only fits g01x and g21x nodes.
- Caps: 24 h on `gpu-h100`, `gpu-h200`, `gpu-l40s`; 72 h on `gpu-h100sxm`. Above the cap the
  submission fails with `QOSMaxWallDurationPerJobLimit`.
- Memory defaults to 4,000 MB per core; ask for what the job uses.
- SLURM has no GPU-to-core map here, so `--gres-flags=enforce-binding` is a no-op; bind inside
  the job to the intersection of `Cpus_allowed_list` and the GPU's `local_cpulist`, and stop
  loudly if it is empty. Only a 64-core request guarantees 16 local cores, at a far longer wait.
- Run a multi-threaded binary **directly**, not under `srun`: since SLURM 22.05 a step does not
  inherit `--cpus-per-task`.
- `module load cuda12.8/toolkit` (the IT page's `cuda12.2` and the template's `cuda/12.1` are
  wrong spellings); `source /etc/profile.d/modules.sh` first in a non-interactive shell.
- Log the host, partition, GPU name, cores, commit and tenants: the same script lands on SXM or
  NVL nodes, and the `.out` file is the only record of which.
- At the time limit the job gets SIGTERM, then SIGKILL 30 s later. Write results incrementally.
- `--output` directories are not created by SLURM; `jarvis submit` creates the ones named in the
  script's directives, but `mkdir -p` any others before submitting.

## After the job

`jarvis status` for the queue and the last day; `jarvis history` for every job with its
queue wait (how the lessons in the playbook were learned); `seff <id>` for CPU and memory
efficiency, which sets the next request's size; `jarvis pull` for the files. Read the `.out`
for the `FATAL`, `placement=` and `*_rc=` lines before any number.

## When something fails

`references/troubleshooting.md` is symptom-first. The ones that recur: DNS failure means VPN;
`Permission denied` means the key or the username (setup); `nvcc: command not found` means the
module; `module: command not found` means the profile script; `uv` hangs on the GPFS home (never
use it there; `pip` works); `ncu` is refused (profiling counters are admin-only); a job that exits
in two seconds with `FATAL ... no core on the GPU's NUMA node` did its job.

## Keeping the install current

The skill is installed as a git clone of github.com/tirandagan/stevens-jarvis, so it updates like
one. Once per session, when the cluster is reachable and before giving scheduling advice, run
`jarvis update --check` (a quiet fetch; it says "up to date" or lists the new commits). If it
is behind, tell the user in one line and offer `jarvis update`; apply it only on their word, and
mention that a changed SKILL.md takes effect in the next session. Offline, skip it silently.

## Keeping this skill true

Facts carry dates. When a probe or a job contradicts one, fix the reference and date the fix, and
add the job to `job_history.md` with its wait and placement: the history is what makes the
playbook's advice better than SLURM's own estimate.
