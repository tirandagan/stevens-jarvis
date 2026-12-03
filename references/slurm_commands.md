# SLURM on JARVIS: the commands and how to read them

SLURM 23.02.5. Run these on the login node, or wrap any one from the laptop as
`ssh <user>@jarvis.stevens.edu '<command>'`. `jarvis.sh` wraps the common ones (`status`, `queue`,
`why`, `estimate`, `shop`, `history`, `node`).

## Contents

1. Before submitting
2. Submitting
3. While it waits: reading the reason and the estimate
4. While it runs
5. After it ends
6. Changing a pending job without resubmitting
7. Options worth knowing for deadline-driven work
8. Output formats used by `jarvis.sh`

## 1. Before submitting

```bash
sinfo -p gpu-h100sxm,gpu-h100 -o "%P %a %l %D %T %N %G"   # state per partition: idle, mix, alloc, drain
sinfo -N -p gpu-h100sxm -o "%N %T %C %G %E"               # per node: state, CPUs A/I/O/T, GRES, reason if drained
squeue -p gpu-h100sxm -t R -o "%.10i %.8u %.6C %.12b %.10l %.20e %N"   # running jobs with their END times
squeue -p gpu-h100sxm -t PD -o "%.10i %.8u %.6C %.12b %.10l %.20S %r"  # pending: requested size, est. start, reason
squeue -p gpu-h100sxm -t PD -h | wc -l                    # how many are ahead
sshare -u $USER -U                                        # your fairshare factor (1.0 is best, drops with use)
sbatch --test-only job.sbatch                             # predicted start; SUBMITS NOTHING
sbatch --test-only --partition=gpu-h100 job.sbatch        # the same request on another partition
```

`%e` is the running job's expected end (start plus limit): the earliest of those is when a GPU
is likely to free. `%C` is cores, `%b` is GRES per node (`gres:gpu:1`).

Node states: `idle` free, `mix` partly allocated, `alloc` full, `drain`/`drng` taken out of
service (the reason is in `%E`), `down`. A draining node will not take new jobs; a job already
pending for it waits or moves.

## 2. Submitting

```bash
sbatch job.sbatch                         # prints "Submitted batch job <id>"
sbatch --partition=gpu-h100sxm,gpu-h100 job.sbatch   # command-line options override #SBATCH lines
sbatch --export=ALL,MY_VAR=value job.sbatch          # pass settings; the script reads $MY_VAR
sbatch --test-only job.sbatch                        # dry run
```

`#SBATCH` lines must come before the first non-comment line of the script; later ones are ignored.
A comma-separated `--partition` list lets SLURM start the job on whichever partition frees first.

Interactive session (only when a batch job will not do; it waits in the same queue):

```bash
srun --partition=gpu-h100 --nodes=1 --ntasks=1 --cpus-per-task=16 --gres=gpu:1 --time=01:00:00 --pty bash
```

## 3. While it waits

```bash
squeue -u $USER                                   # ST: PD pending, R running, CG completing
squeue -j $JOB --start                            # estimated start and node
squeue -j $JOB -o "%i %T %M %l %r %S %N %P"       # id, state, elapsed, limit, REASON, start, node, partition
sprio -j $JOB -l                                  # priority broken into age, fairshare, partition, QoS
scontrol show job $JOB                            # everything SLURM knows; works until a few minutes after the end
```

Reasons you will see and what they mean here:

| Reason | Meaning | What to do |
|---|---|---|
| `Priority` | jobs with a higher priority are ahead of yours | normal. Check `sprio`; the fairshare term is yours to influence only by using less |
| `Resources` | you are next in line; no node currently has the requested CPUs, memory and GPUs free | normal; the estimate is now meaningful. Smaller requests fit sooner |
| `ReqNodeNotAvail` | a node you named, or every node in the partition, is down or draining (the message lists them) | widen the partition or drop `--nodelist` |
| `PartitionTimeLimit` | `--time` exceeds the partition cap | lower it (24 h on `gpu-h100`, 72 h on `gpu-h100sxm`) |
| `QOSMaxCpuPerUserLimit`, `AssocGrp*` | a QoS or association cap | none are set for ordinary users here; if it appears, ask support |
| `BadConstraints`, `InvalidQOS` | the request cannot be satisfied anywhere | fix the script |
| `Dependency` | waiting on another job | expected |
| `BeginTime` | `--begin` not reached | expected |

Estimated start (`%S`, `--start`) and `sbatch --test-only` are both **upper bounds**: SLURM assumes
every running job uses its full time limit, and most do not. Observed on JARVIS: a 9 h 46 m
estimate became 59 min; a two-day estimate started at once; a 66-hour wait was real. Treat the
estimate as "no later than", re-read it a few hours later, and act on the trend (see
`scheduling_playbook.md`).

## 4. While it runs

```bash
sstat -j $JOB.batch --format=JobID,AveCPU,MaxRSS,MaxVMSize   # live CPU and memory of the running script
srun --jobid=$JOB --overlap nvidia-smi                        # see the job's GPU from inside its allocation
srun --jobid=$JOB --overlap --pty bash                        # a shell on the node, inside the allocation
tail -f <path from #SBATCH --output>                          # the log as it is written (paths relative to the submit dir)
squeue -j $JOB -o "%L"                                        # time left
```

## 5. After it ends

```bash
sacct -j $JOB --format=JobID,JobName%20,State,ExitCode,Submit,Start,End,Elapsed,NodeList,MaxRSS,AllocTRES%40 -P
sacct -u $USER -S $(date -d '7 days ago' +%F) -X -o JobID,JobName%18,Partition%12,State%10,Submit,Start,Elapsed,NodeList -P
seff $JOB                                                     # CPU and memory efficiency
```

`sacct` lists the batch script, `extern`, and each `srun` step on separate lines (`-X` shows the
job line only). Exit code `0:0` is success; after the colon is the signal. Queue wait is Start
minus Submit. `jarvis.sh history` prints the waits for every job of the last N days.

## 6. Changing a pending job without resubmitting

`scontrol update` keeps the job id and its submit time, so the age component of its priority is
preserved. Users may **decrease** their own pending job's requests and change where it may run;
increases need an administrator.

```bash
scontrol update JobId=$JOB Partition=gpu-h100sxm,gpu-h100   # widen (done on job 1216040: estimate moved from 2 days to 10 h, ran in 2)
scontrol update JobId=$JOB TimeLimit=01:30:00               # shorten (backfill likes it)
scontrol update JobId=$JOB NumCPUs=16                       # fewer cores (mind GPU-local binding)
scontrol update JobId=$JOB MinMemoryNode=32G                # less memory
scontrol hold $JOB ; scontrol release $JOB                  # pause / resume a pending job
scancel $JOB                                                # cancel; scancel -u $USER cancels all of yours
```

A job's script is copied at submission; editing the file afterwards changes nothing for a queued
job. Files the script **reads when it starts** (inputs, a readiness marker, a venv) are read live,
which is how a job can be queued before its inputs are final.

## 7. Options worth knowing for deadline-driven work

| Option | What it does | When |
|---|---|---|
| `--time=HH:MM:SS` honest and small | the backfill scheduler fits short jobs into gaps | always; 5-minute jobs waited about an hour when 45-minute whole-node jobs waited days |
| `--time-min=HH:MM:SS` | lets SLURM start the job earlier with a **shorter** limit, anywhere between `--time-min` and `--time`; the script reads the granted limit with `squeue -h -j $SLURM_JOB_ID -o %l` | work that can scale its own length (fewer repetitions, a subset of the sweep) |
| `--deadline=YYYY-MM-DDTHH:MM` | the job is removed if it cannot finish by then | a paper cutoff: no point starting a run whose numbers arrive too late |
| `--begin=HH:MM` | earliest start | avoid competing with your own job |
| `--dependency=afterany:ID` / `afterok:ID` / `singleton` | start after another job ends / succeeds / no other job of the same name runs | chaining a pull or an analysis step; serializing a fallback |
| `--mail-type=END,FAIL --mail-user=<you>@stevens.edu` | e-mail on end or failure | every multi-hour job; the cheapest way to learn an overnight job finished |
| `--partition=a,b` | first partition that can start it wins | whenever two node classes are acceptable, with the GPU model labelled in the output |
| `--exclusive` | whole node, nobody else | only when a shared node would corrupt the measurement; it waits far longer |
| `--nodelist=g013` / `--exclude=g011` | pin to or avoid nodes | a draining node, or a node another of your jobs ran on |

## 8. Output formats used by `jarvis.sh`

`sbatch --test-only` on 23.02 prints to stderr:

```
sbatch: Job 1216040 to start at 2026-10-29T12:35:00 using 64 processors on nodes g003 in partition gpu-h100
```

or an error such as `sbatch: error: Batch job submission failed: User's group not permitted to use
this partition` (you lack access), `... Requested node configuration is not available` (no node
can ever satisfy it: too many cores, GPUs or memory for the partition), or
`... Requested time limit is invalid (missing or exceeds some limit)`. The job id in a test-only
line is a placeholder; nothing is queued.
