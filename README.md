# Jarvis Skill

A [Claude Code](https://claude.com/claude-code) skill for **JARVIS**, Stevens Institute of
Technology's SLURM GPU cluster (`jarvis.stevens.edu`). It teaches Claude how to log in, how the
cluster is laid out, how to write and dry-run job scripts, and, above all, how to get a job to
**start in time**: when a job will not start within your wait budget it shops for alternatives
(other partitions, smaller or shorter requests, a no-GPU fallback, changing the pending job in
place) and tells you what each one costs.

https://github.com/user-attachments/assets/198c9c43-9e68-4ffa-a6c3-21fcbde62de6

```
 ╦╔═╗╦═╗╦  ╦╦╔═╗
 ║╠═╣╠╦╝╚╗╔╝║╚═╗   Jarvis Skill
╚╝╩ ╩╩╚═ ╚╝ ╩╚═╝   by Tiran Dagan (tdagan@stevens.edu)
```

Everything in it was learned on the real cluster: twelve jobs between September and October 2026
for a CS 810-C (High-Performance Computing) course project, and a live re-check on 2026-12-02.
It is not affiliated with Stevens IT. Facts carry the date they were verified.

## Install by telling your agent

The repository root **is** the skill. The quickest install is to paste this into Claude Code (or
any coding agent that can run `git`) from inside the project you want to use it in:

> Install the Claude Code skill from https://github.com/tirandagan/stevens-jarvis into this
> project and set it up for me. Follow the "Instructions for the installing agent" section of its
> README.

### Instructions for the installing agent

You are installing a Claude Code skill. Do these steps in order and report each result.

1. **Choose the location.** Inside a project, use `.claude/skills/jarvis` (the project can then
   carry its own `.jarvis.conf`). For every project on this machine, use `~/.claude/skills/jarvis`.
   If the user did not say, prefer the project location when you are inside a git repository.
2. **Clone.** `git clone https://github.com/tirandagan/stevens-jarvis.git <location>`. If the
   directory exists already, run `git -C <location> pull` instead. Confirm `<location>/SKILL.md`
   exists; the skill is then available under the name `jarvis` (a new Claude Code session may be
   needed before it appears in the skill list).
3. **Check prerequisites.** `bash --version` must be 4 or newer (macOS: `brew install bash`);
   `ssh`, `ssh-keygen`, `ssh-copy-id` and `rsync` must exist. Report anything missing.
4. **Ask the user for their Stevens username** (the short AD name, such as `jdoe`). Never guess it
   from the laptop's login name.
5. **Run the non-interactive part of setup:**
   `<location>/scripts/jarvis.sh setup --user <name> --no-copy`. It installs the `jarvis`
   command on the PATH (a symlink in `~/.local/bin`, or in `~/bin`, `/opt/homebrew/bin` or
   `/usr/local/bin` when one of those is already on the PATH), writes `~/.jarvis.conf` and a
   `Host jarvis` entry in `~/.ssh/config`, probes the cluster, and either reports that key
   login already works or generates `~/.ssh/id_ed25519_jarvis` and prints an `ssh-copy-id` line.
   If it reports that `jarvis.stevens.edu` cannot be resolved, the user is off campus without the
   Stevens VPN: ask them to connect and run the step again.
6. **Have the user install the key themselves** if setup printed the `ssh-copy-id` line: it needs
   their Stevens password and an OKTA approval, which only they can give. In Claude Code they type
   the command prefixed with `!` so it runs in their terminal. Wait for them.
7. **Verify:** `jarvis check` (the command setup just installed; if this shell cannot find it
   yet, `<location>/scripts/jarvis.sh check`). It must report `login: OK`, their groups
   (which GPU partitions they may use), the CUDA modules and their fairshare. Show them the output.
8. **Offer a project `.jarvis.conf`** (see "Configure a project" below) if this is a project
   install: ask for the remote directory and what to push and pull, write the file, run
   `jarvis conf` to show the effective values.
9. Tell the user the skill is ready, that every command is `jarvis <command>` from any
   directory, that `jarvis update` keeps it current, and show them three
   of the example prompts below.

## Install by hand

One clone installs it. After the first `setup` the tool is also a shell command, `jarvis`, so
every command in this README can be typed from any directory; only that first run needs the
script's path. (`jarvis link` installs the command on its own, `jarvis unlink` removes it.)

**For one project** (recommended: the project can carry its own `.jarvis.conf`):

```bash
git clone https://github.com/tirandagan/stevens-jarvis.git .claude/skills/jarvis
```

**For every project on your machine:**

```bash
git clone https://github.com/tirandagan/stevens-jarvis.git ~/.claude/skills/jarvis
```

Update later with `jarvis update` (see below). Requirements on the laptop: `ssh`, `ssh-keygen`,
`ssh-copy-id`, `rsync`, `bash` 4 or newer (macOS ships bash 3 as `/bin/bash`; the script uses
`#!/usr/bin/env bash`, so `brew install bash` if `bash --version` says 3), and `python3` is not
needed. On the cluster side you need a Stevens account with JARVIS access and, off campus, the
Stevens VPN.

## First run: setup

In a terminal (this step asks for your Stevens password and an OKTA approval once, so it needs a
real terminal; inside Claude Code prefix the command with `!`):

```bash
.claude/skills/jarvis/scripts/jarvis.sh setup      # the one time you need the path
```

It installs the `jarvis` command on your PATH, asks for your username (the short Stevens AD name), writes `~/.jarvis.conf` and a `Host jarvis`
entry in `~/.ssh/config`, generates `~/.ssh/id_ed25519_jarvis` if you have no key, installs the
public key on the cluster with `ssh-copy-id`, and verifies that `ssh jarvis` now works with no
password. Then, from any directory (open a new terminal if the shell does not find the command yet):

```bash
jarvis check
```

reports VPN/DNS, key login, your groups (which decide which GPU partitions you may use), the CUDA
modules, your fairshare and your queue.

## Staying up to date

The install is a git clone, so improvements to this repository reach every install:

```bash
jarvis update --check   # fetch and report: "up to date" or the new commits
jarvis update           # fast-forward to the latest version
```

Claude runs the check once per session when the cluster is reachable and offers the update when
the install is behind; it applies it only when you say so. A changed `SKILL.md` takes effect in
the next Claude Code session. If you edited the skill locally, `update` refuses until those changes
are committed or stashed, so nothing of yours is lost; send improvements back as a pull request.

## Configure a project

Put a `.jarvis.conf` at your repository root (commit it; it holds no personal data):

```bash
JARVIS_DIR=~/myproject                 # where the code lives on the cluster
JARVIS_PUSH=Makefile include src jobs  # what `push` sends (default: the whole tree)
JARVIS_EXCLUDES=.git bin build .venv __pycache__ .DS_Store
JARVIS_PULL=results logs               # what `pull` brings back (new files only, never overwrites)
JARVIS_MODULES=cuda12.8/toolkit        # loaded before `build`
JARVIS_BUILD=make
JARVIS_WAIT_BUDGET_H=4                 # hours you will wait for a job to start before shopping
```

Your username stays in `~/.jarvis.conf`. Environment variables override both files;
`jarvis conf` shows the effective values and where each came from.

## What Claude does with it

Once installed, Claude loads the skill whenever you talk about JARVIS, SLURM, a pending job, the
H100 partitions, `module load cuda`, or moving files to or from the cluster. It will:

- run read-only queries for you (`squeue`, `sinfo`, `sacct`, `sprio`, `sbatch --test-only`) and
  file sync, but **never submit, cancel or modify a job** unless you tell it to for that job;
- dry-run your script before you submit and, if the predicted start is beyond your budget, show
  a table of alternatives sorted by predicted start with the cost of each;
- watch a pending job on request and recommend `scontrol update` changes that keep its place in
  line;
- write job scripts from a template that logs provenance, binds to the GPU's NUMA node (SLURM here
  does not), gates on readiness, stands down behind a primary job, and flushes on SIGTERM.

## Example prompts

**Setup and configuration**

- "I just got JARVIS access, my Stevens login is jdoe. Set me up so I can ssh in without a password."
- "Why does ssh say it can't resolve jarvis.stevens.edu?"
- "Which GPU partitions am I allowed to use? Check my groups."
- "Point the sync at ~/thesis on the cluster and only push src/ and jobs/."

**Scheduling**

- "Here's my sbatch script. How long will it wait, and what could I change to start sooner tonight?"
- "Job 1316040 has been pending since this morning. Why, and what are my options? My deadline is tomorrow 18:00."
- "Shop alternatives for jobs/sweep.sbatch with a 2-hour budget."
- "Is there a free H100 anywhere right now? When does the next one free up?"
- "Widen my pending job to both H100 partitions without losing its place."
- "Write a fallback version of this job that only uses CPU cores and stands down if the main one has started."

**Writing jobs**

- "Write me a 10-minute, one-GPU validation job for ./bin/myprog that logs which GPU model it got."
- "Why did my OpenMP program use one core even though I asked for 16?"
- "My job got cores on the wrong socket from the GPU. Fix the script so it binds correctly or fails loudly."

**Data collection**

- "Push the tree, build on the login node, and tell me the exact sbatch line."
- "The job finished; pull the results and tell me which node and GPU it ran on."
- "Show me the queue wait of every job I've run this semester."
- "How much memory did job 1216260 actually use? Size the next request accordingly."

**Troubleshooting**

- "nvcc: command not found on the login node."
- "uv hangs forever on JARVIS and I can't kill it."
- "sbatch says QOSMaxWallDurationPerJobLimit."
- "ncu fails with ERR_NVGPUCTRPERM on the H100."

## Layout

```
SKILL.md                         what Claude reads first: the procedure and the rules
scripts/jarvis.sh                the `jarvis` command: setup, check, conf, status, queue, why, estimate,
                                 shop, node, history, push, build, pull, all, ssh, update, link, unlink
scripts/sbatch_template.sh       an annotated job script with the blocks that proved necessary
references/cluster_facts.md      partitions, limits, nodes, GPUs, scheduler weights, modules, storage, support
references/slurm_commands.md     the commands before, during and after a job; reason codes; scontrol update
references/scheduling_playbook.md  the wait budget, the shop, when to change what, worked cases
references/job_history.md        every job this account ran, with waits and placements
references/job_script_patterns.md  provenance, GPU-local binding, gating, fallback, telemetry, SIGTERM
references/troubleshooting.md    symptom → cause → fix
evals/evals.json                 test prompts for the skill-creator workflow
```

## The tool, in one screen

Every command is `jarvis <command>`, from any directory, once `setup` (or `link`) has run.

```
jarvis setup [--user U] [--no-copy]   username, ~/.jarvis.conf, ssh alias, key, ssh-copy-id, verify
jarvis check                           VPN/DNS, login, groups, CUDA modules, fairshare, your queue
jarvis queue [partitions]              free GPUs per node, when running jobs end, who is ahead
jarvis estimate SCRIPT [sbatch opts]   one dry run, wait against the budget
jarvis shop SCRIPT [--budget H]        the alternatives table (about a dozen dry runs)
jarvis why JOBID                       reason, estimate, priority factors, rank, verdict, next step
jarvis status | history [days] | node NAME
jarvis push | build | pull | all       rsync up, remote make, rsync down
jarvis ssh [command]                   a shell or one command on the login node
jarvis update [--check]                pull the latest version of the skill, or report whether one exists
jarvis link [--dir DIR] | unlink       put the jarvis command on the PATH (setup does this), or remove it
```

Nothing in it submits, cancels or edits a job. Where that is the right move, it prints the command.

## Keeping it true

Cluster facts drift. When a probe or a job contradicts a reference, fix the line and date it, and
add the job to `references/job_history.md`. Pull requests with new jobs' waits are the most useful
kind.

## License

MIT. See `LICENSE`.
