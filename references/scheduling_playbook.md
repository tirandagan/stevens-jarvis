# Scheduling playbook: getting a job to start on JARVIS in time

JARVIS is free and fairshare-scheduled, so the price of a job is queue time. This file is the
procedure for paying as little of it as possible without changing what the job measures, and for
knowing when a change is the right call. `jarvis estimate`, `shop`, `why`, `queue` and
`history` implement the mechanical parts.

## Contents

1. The wait budget and the two decision points
2. What actually sets a job's start time here
3. Reading an estimate without being fooled by it
4. The procedure, before and after submitting
5. The shop: every lever, what it did, what it costs
6. Choosing among the options
7. Worked cases from this account
8. Live calibration, 2026-12-02

## 1. The wait budget and the two decision points

The budget is the longest the user is willing to wait for the job to **start**. Default 4 hours
(`JARVIS_WAIT_BUDGET_H`); a paper deadline or a talk sets it tighter, an overnight sweep sets it
looser. Apply it twice:

- **Before submitting**: `jarvis estimate <script>`. Over budget → `jarvis shop <script>`
  and decide with the user. Submit the original anyway if it costs nothing to leave it queued (see
  §4): the estimate is an upper bound.
- **After submitting**: `jarvis why <jobid>` about 30 minutes in, then every few hours (or
  when a Monitor notices the estimate change). Over budget and not improving → shop again, and
  apply the cheapest acceptable change to the **pending job** with `scontrol update`, which keeps
  its place in line.

Never poll in a tight loop. The queue changes on the backfill scheduler's cadence (minutes), the
estimates change by hours, and a human cannot act on a ten-second cadence anyway.

## 2. What actually sets a job's start time here

**Priority order** (who is considered first) is `priority/multifactor` with weights FairShare
100,000, Partition 10,000, Age 1,000 (saturating at 7 days), QoS 1,000, JobSize 1,000. The
partition and QoS terms are identical for all four GPU partitions. So the order among pending GPU
jobs is almost entirely **recent usage**: a user who ran yesterday sits behind one who has been
quiet for two weeks, and waiting adds at most 1,000 points against a fairshare range of 100,000.
Nothing you do to one job changes its rank; what you change is **what it needs**.

**Backfill** (who starts now) lets any job start, whatever its rank, if it fits in a hole without
delaying the start reserved for the highest-priority waiting job. A hole is a node's free cores,
free memory and free GPUs, for the time until that reserved start. Small, short, flexible requests
fit holes; whole-node, long ones do not.

**The scarce unit on the GPU partitions is the GPU.** On 2026-12-02 every one of the 24 H100s
was busy while each SXM node had 16 to 20 idle cores and over 125 GB free. A job that needs a GPU
waits for a GPU to free whatever else it asks for; a job that needs none starts at once on the
same node (job 1216060 waited six seconds). A job that needs a **whole node** (64 cores, or 4
GPUs) waits for one of four nodes to empty completely, and with three or four tenants per node
that took 66 hours once.

**Nodes are shared** (`select/cons_tres`, `CR_CORE_MEMORY`, OverSubscribe NO): several jobs sit on
one node as long as their cores, memory and GPUs add up. Requesting more than you use blocks
others and lengthens your own wait.

## 3. Reading an estimate without being fooled by it

`sbatch --test-only` and the `START_TIME` of a pending job come from the same calculation: the
earliest moment at which running jobs, **each assumed to run to its full time limit**, release
what you asked for, after the jobs ranked above you have been placed. Three consequences:

1. It is an **upper bound**. Most jobs end early. Observed: predicted 9 h 46 m, actual 59 min;
   predicted 2 days, actual 6 s; predicted "tomorrow 12:35", actual 04:40; predicted 9 h, actual
   3 h; and once exact to the minute. Rank options against each other on the same minute; never
   read one estimate as a clock.
2. It can **slip**. New higher-priority submissions and jobs that run to their limit push it out;
   job 1216040's estimate went from "18:39 today" to "two days out" over 28 hours. The trend
   over a few hours is the signal, not one reading.
3. With a **comma-separated partition list**, `--test-only` reports one estimate, the
   first-listed partition's (checked 2026-12-02: `gpu-h100sxm,gpu-h100` gave the SXM time while
   `gpu-h100` alone was 5 hours earlier). The real expected start of a list is the earliest of
   its members; `jarvis shop` tests each partition on its own.

`N/A` as a start time means the backfill pass has not reached the job yet (deep queue). Ask again
in a few minutes; if still N/A after an hour, shop.

`Priority` as the reason means others rank ahead; `Resources` means you are first in line and
only hardware is missing (the estimate is then as good as it gets). `Dependency` and
`JobHeldUser` jobs ahead of you are not competing. `ReqNodeNotAvail, UnavailableNodes:gNNN` means
a node is draining; a partition list routes around it.

## 4. The procedure, before and after submitting

**Before.** Check access (`jarvis check` shows your groups; SLURM accepts a job to a partition
you cannot use and leaves it pending forever with "uid not in group permitted"). Then:

```
jarvis estimate jobs/myjob.sbatch         # one dry run, verdict against the budget
jarvis shop jobs/myjob.sbatch             # the alternatives table, if over budget
jarvis queue                              # free GPUs per node and when running jobs end
```

**Submit** (the user, or the assistant on the user's explicit word): the original request if it
is within budget, or the chosen variant. When the original is over budget but the user can live
with "whenever it starts", submit it anyway: a queued job costs nothing and accrues age, and the
estimate may be pessimistic by a day. If the result is worthless after a certain hour, add
`--deadline=<time>` so SLURM drops it rather than start it too late.

**After.** `jarvis why <id>` at 30 minutes, then every few hours. Act when the estimate is
over budget **and** has not improved since the last reading:

1. `scontrol update JobId=<id> Partition=gpu-h100sxm,gpu-h100` (or a longer list): the cheapest
   change, done on job 1216040. Keeps the job id, submit time and files.
2. `scontrol update JobId=<id> TimeLimit=<shorter>`, `NumCPUs=<fewer>`, `MinMemoryNode=<less>`:
   only decreases; each is a hole the job now fits.
3. Queue a **fallback** beside it (§5, lever 9) rather than cancelling: the primary keeps its
   place and the fallback may backfill tonight.
4. Cancel and resubmit only when the script itself must change (the request shape is baked in by
   the `#SBATCH` lines only at submission; `scontrol update` already covers the request).

Write down, before either runs, which run's numbers count if both complete (the project did this
in a predictions file); otherwise the later, more convenient result tends to win by default.

## 5. The shop: every lever, what it did, what it costs

| # | Lever | How | Observed effect | Cost to the experiment |
|---|---|---|---|---|
| 1 | **Widen partitions** | `--partition=gpu-h100sxm,gpu-h100` (add `gpu-h200` if your group allows it, `gpu-l40s` if the GPU model is irrelevant) | C3: estimate 2 days → 10 h, ran in 2 h on `gpu-h100`. C4: 4 h 21 m with both listed from the start. 2026-12-02: `gpu-h100` 4.6 h vs `gpu-h100sxm` 10 h for the same request | a different GPU: NVL 94 GB, 1,785 MHz, 400 W vs SXM 80 GB, 1,980 MHz, 700 W, both `sm_90`. Same CPU on both H100 partitions (Xeon 8462Y+); H200 nodes have Xeon 6747P, L40S nodes are mixed. Every output must name the GPU |
| 2 | **Shorter `--time`** | honest runtime + 20 % | backfill needs it; 5-minute jobs waited an hour when 45-minute whole-node jobs waited days. On 2026-12-02 it did not move the estimate (GPU-bound, not gap-bound) | none if honest. At the limit the job gets SIGTERM, then SIGKILL 30 s later (`OverTimeLimit=0`); write results incrementally |
| 3 | **Flexible time** | `--time=04:00:00 --time-min=01:00:00` | lets SLURM start the job in any gap of at least the minimum, with a shortened limit | the script must read its granted limit (`squeue -h -j $SLURM_JOB_ID -o %l`) and scale the work |
| 4 | **Less memory** | `--mem` to what `seff` showed, not `DefMemPerCPU`'s 4 GB/core | never the binding constraint observed here (125 to 290 GB free), but 250 GB requests block half a node | OOM kill if wrong; `seff <old job>` says what was used |
| 5 | **Fewer GPUs** | `--gres=gpu:1` instead of 4 | a 4-GPU job needs an empty node, same as 64 cores (job 1203714 waited for its sibling to free g011) | multi-GPU arms untested; run them in a second, later job |
| 6 | **Fewer cores** | 64 → 16 → 4 | 2-core jobs started instantly; 16-core jobs waited 3 to 16 h; 64-core jobs 4 to 66 h | **placement**: every 16-core GPU allocation seen was split across sockets, three of five with no core on the GPU's socket. A CPU baseline that must sit beside the GPU loses its guarantee; a GPU-only timing survives with `placement=SPLIT` in the log. Use the binding block and `MIN_LOCAL_CORES` |
| 7 | **No GPU for CPU phases** | drop `--gres`; use `compute-short` (priority 500, idle on 2026-12-02) or the same GPU partition without a GPU (same CPU model as the GPU runs) | started in 6 s (job 1216060) and at once in the 2026-12-02 dry run | shared node, other tenants' load (job 1216060 ran beside three NAMD tasks, load 25): say so in the results |
| 8 | **Split the job** | a 5-minute validate/pilot now, the sweep later; or independent chunks each fitting a hole | small pieces backfill where the whole does not | more files to merge; results per chunk must carry the same provenance |
| 9 | **Fallback beside the primary** | submit a smaller variant with a stand-down check (`PRIMARY_JOB`), no submit limits exist | C3b gave preliminary numbers 30 h before C3 | two result sets; decide in advance which counts; `scancel` the loser |
| 10 | **Target or avoid a node** | `--nodelist=g013` for the node whose running jobs end soonest (`jarvis queue` lists end times); `--exclude=g014` for a draining one | rarely beats letting SLURM choose across a partition list | a single named node can only be slower than "any of these" |
| 11 | **Queue early, gate at start** | submit before inputs are final; the script refuses to run until a readiness file names the built commit | C4 queued at 08:14 with its inputs finished mid-morning, started 12:36 | none; the job exits in seconds if the gate fails |
| 12 | **Time of day** | submit in the evening with `--mail-type=END,FAIL` | starts observed at 04:05, 04:40, 05:17, 21:11, 21:42, 23:00 as well as midday; nights are not reliably empty but a job queued at 18:00 often runs by morning | none |
| 13 | **Ask** | support ticket: access to another partition's group, paid priority access, `Cores=` in `gres.conf` | the H100 group was granted by ticket; the rest untried | days of latency; worth it for a semester |
| 14 | **Another cluster** | DuckUte for CPU-only work | untried by this account | different CPUs; nothing GPU |

## 6. Choosing among the options

Order the within-budget options by how little they change the measurement, and say the cost
beside each:

1. a partition list (lever 1), when the GPU model may differ and will be labelled;
2. an honest shorter limit, `--time-min`, less memory (levers 2 to 4), which change nothing measured;
3. fewer GPUs or a split job (5, 8), which defer part of the work;
4. fewer cores (6), when the script binds and labels placement, and the measurement tolerates it;
5. a no-GPU fallback for the CPU parts (7, 9), labelled as shared;
6. cancel and redesign, only if none of the above fits.

Present the table, name the recommendation and its cost in one sentence, and let the user choose.
Then act on their choice: `jarvis submit SCRIPT <options>` for a new submission, or
`jarvis modify <id> KEY=VALUE...` for a pending one, and report the command and the job id. The
shopping is free and happens on its own; the submission happens on the user's word.

## 7. Worked cases from this account

**A 16-core, one-GPU, five-minute validate job (2026-10-05).** Estimate 9 h. Submitted anyway at
01:11; started 04:05 (2 h 53 m). Reading: a tiny job on a Sunday night; the estimate assumed the
whole-node job ahead would use its 24 hours. Nothing to shop; the right call was to submit and
sleep.

**The whole-node calibration job (2026-10-08).** 64 cores, one GPU, 30 minutes, needed because
the 16-core version had landed with zero GPU-local cores the day before (16 hours of queue for a
two-second failure). Waited 66 hours. What the shop would have offered: `gpu-h100sxm,gpu-h100`
(same CPU; the GPU differs, and this job calibrated the GPU, so the SXM part was required) or a
16-core request with `MIN_LOCAL_CORES=16` that exits at once when split and is resubmitted (each
attempt a few hours, three attempts likely). The user chose to wait; the numbers needed the SXM
part. Right call, but it should have been a conscious one with the table in front of them.

**The index-timing job before a paper deadline (2026-10-27 to 29).** 64 cores, one GPU idle, 96
GB, 4 h, on `gpu-h100sxm`; cutoff 29 Oct 18:00. Estimate 18:39 next day, then two days out.
Actions, in order: (a) a 16-core, no-GPU fallback with a stand-down check was queued the first
evening and ran in six seconds, giving preliminary numbers; (b) at 02:31 on the 29th, with the
estimate past the cutoff, the pending job was widened to `gpu-h100sxm,gpu-h100` by
`scontrol update`, logged before any number was read; estimate moved to 12:35; (c) it started at
04:40 on an NVL node with the same CPU and finished in 66 minutes, 13 hours before the cutoff.
Both numbers existed; the rule written on the 27th said which counted.

**Two submissions of one script (2026-10-28).** The whole-node version and a 16-core version of
the same job, both on `gpu-h100sxm,gpu-h100`, so that whichever started first produced the
numbers, with the registered rule naming the whole-node run as the judge if both completed.
Both started within 4 h 20 m on the NVL partition; the 16-core one got no GPU-local cores and
exited at its binding check, as designed. Lesson: the two-submission pattern works, and the
smaller variant must be allowed to fail cleanly.

## 8. Live calibration, 2026-12-02 23:13 (Tuesday night)

The same 16-core, 1-GPU, 5-minute script, dry-run across the shop's variants (nothing submitted):

| Variant | Predicted start | Wait | Node |
|---|---|---|---|
| as-is, `gpu-h100sxm` | 09:12 next day | 10 h 0 m | g012 |
| `gpu-h100sxm,gpu-h100` (list; SLURM reports the first member) | 09:12 | 10 h | g012 |
| **`gpu-h100` alone** | **03:49** | **4 h 36 m** | g003 |
| `gpu-l40s` | 20:08 next day | 21 h | g203 |
| `gpu-h200` (this account's group allows it) | 13:46 in two days | 38 h | g212 |
| 4 cores instead of 16 | 09:12 | 10 h | g012 |
| 2 h or 8 h instead of 5 min | 09:12 | 10 h | g012 |
| 64 cores, 45 min (whole node) | 11:09 | 12 h | g012 |
| 4 GPUs, 45 min | 11:09 | 12 h | g012 |
| `--time-min=00:20:00` with `--time=02:00:00` | 09:12 | 10 h | g012 |
| **no GPU, `compute-short`, 16 cores, 30 min** | **now** | **0** | c021 |
| **no GPU, same `gpu-h100sxm` node type, 16 cores** | **now** | **0** | g014 |
| 4 GPUs on `gpu-h100` | error: `Requested node configuration is not available` (2 GPUs per node) | | |
| 30 h on `gpu-h100` | error: `QOSMaxWallDurationPerJobLimit` (24 h cap) | | |

Reading: at that hour the H100 wait was set entirely by when the next GPU frees (09:12 on g012,
a 12-hour array task's end), not by cores, memory or time, so only the partition lever and the
no-GPU lever moved anything. On another night the balance differs; run the shop, do not assume.
