# Every job this account ran on JARVIS, and what each one taught

From `sacct` on 2026-12-02 (submit, start and request are the scheduler's own records) plus the
job logs. The project was a CUDA benchmark (a vector-similarity kernel, binary `vecsim`), but the
scheduling lessons are general. Wait = Start − Submit.

| Job | Date | Partition | Request | Limit | Wait | Ran on | Outcome | Lesson |
|---|---|---|---|---|---|---|---|---|
| 1173673 | 09-15 | gpu-h100 | 64 c, 2 GPU, 250 GB (interactive `srun bash`) | 1 h | cancelled after 2 min | — | user gave up | an interactive whole-node request on a busy partition does not come; use batch |
| 1187652 | 09-29 | gpu-h100sxm | 4 c, 1 GPU, 16 GB | 5 min | **59 min** | g013 | OK, 6 s | `--test-only` said 19:22:58; it started 19:23:24. Fairshare unchanged after 6 s of GPU |
| 1187770 | 09-29 | gpu-h100sxm | 4 c, 1 GPU, 16 GB, `--gres-flags=enforce-binding` | 5 min | **59 min** | g013 | OK, 6 s | `--test-only` said 10 h; it started in 1 h. `enforce-binding` did nothing: cores `1-2,32-33` for a GPU on cores 0–15. Fairshare 0.985 → 0.283 |
| 1193398 | 10-05 | gpu-h100sxm | 16 c, 1 GPU, 16 GB | 5 min | **2 h 53 m** | g014 | OK, 5 s | estimate was 9 h. Cores `16-21,26-27,52-59` for a GPU on 48–63: 8 of 16 local |
| 1193834 | 10-05 | gpu-h100sxm | 16 c, 1 GPU, 16 GB | 5 min | **5 h 19 m** | g014 | OK, 3 s | same request, same day, twice the wait: the queue, not the request, set it |
| 1197006 | 10-06 | gpu-h100sxm | 16 c, 1 GPU, 64 GB | 30 min | **16 h 17 m** | g012 | **FAILED at start** | cores `0-7,32-39`, GPU on 16–31: zero local cores; the script's binding check stopped it before anything ran. 16 hours of queue bought nothing |
| 1198738 | 10-08 | gpu-h100sxm | **64 c**, 1 GPU, 64 GB | 30 min | **66 h 00 m** | g011 | OK, 50 s | the fix for the split allocation (whole node) cost nearly three days of queue for a one-minute job. Cores 0–63, bound to 16–31 |
| 1203713 | 10-15 | gpu-h100sxm | 64 c, 1 GPU, 64 GB | 45 min | **7 h 58 m** | g011 | OK, 5 m 47 s | same shape as 1198738, one eighth of the wait: Wednesday 13:13 submit, 21:11 start |
| 1203714 | 10-15 | gpu-h100sxm | 16 c, **4 GPU**, 64 GB | 45 min | **8 h 04 m** | g011 | OK, 25 s | started the second the 64-core job above released the node: a 4-GPU request needs an empty node, and the user's own job had just emptied one |
| 1208066/7 | 10-20 | gpu-h100sxm | 2 c, 1 GPU, 8 GB | 5 min | **0 s** | g012 | FAILED (ncu refused: counters admin-only) | a 2-core, 5-minute GPU job started instantly on a Monday evening |
| 1216040 | 10-27 | gpu-h100sxm → `gpu-h100sxm,gpu-h100` | 64 c, 1 GPU, 96 GB | 4 h | **29 h 55 m** | **g003 (gpu-h100)** | OK, 1 h 06 m | estimate slipped from "18:39 today" to "two days out, after the deadline". `scontrol update Partition=gpu-h100sxm,gpu-h100` on the pending job moved the estimate to "tomorrow 12:35"; it ran at 04:40 on an NVL node (same CPU model). Logged in the predictions file before any number was read |
| 1216060 | 10-27 | gpu-h100sxm | 16 c, **no GPU**, 96 GB | 4 h | **6 s** | g014 | OK, 1 h 15 m | the fallback for 1216040: same node type, no GPU, 16 cores. Estimate said 3 days; backfill started it immediately. Carried a stand-down check (`C3_PRIMARY_JOB`) so it would exit if the primary had already run |
| 1216260 | 10-28 | `gpu-h100sxm,gpu-h100` | 64 c, 1 GPU, 96 GB | 1 h 30 | **4 h 21 m** | **g002 (gpu-h100)** | OK, 9 m 42 s | submitted with both partitions from the start; `--test-only` an hour earlier had said two days. Gated at start on a `C4_READY` file written after the predictions were committed |
| 1216261 | 10-28 | `gpu-h100sxm,gpu-h100` | 16 c, 1 GPU, 64 GB | 1 h 30 | **4 h 17 m** | g002 (gpu-h100) | **FAILED at start** | the 1-GPU companion of 1216260: cores `0-3,8-11,32-39`, GPU on 48–63, zero local cores. Third split allocation out of three 16-core GPU jobs |

## Patterns in the waits

| Request shape | Waits observed | Reading |
|---|---|---|
| No GPU, 16 cores, on a GPU node | 6 s | cores are never the scarce resource on the GPU partitions; GPUs are |
| 2 to 4 cores, 1 GPU, 5 min | 0 s, 59 min, 59 min | small and short backfills into the next gap |
| 16 cores, 1 GPU, 5 to 30 min | 2 h 53, 5 h 19, 16 h 17, 4 h 17 | one GPU must free; the wait is the queue's, not the request's |
| 64 cores (whole node), 1 GPU, 30 to 90 min | 66 h, 7 h 58, 4 h 21 (widened), 29 h 55 (widened late) | a whole node must empty; four tenants per node makes that rare. Widening to `gpu-h100` halved or better every time it was tried |
| 16 cores, 4 GPUs | 8 h 04 (own node freed) | needs an empty node, same as 64 cores |

`--test-only` was wrong in both directions, by hours: 10 h predicted / 1 h actual (twice), 9 h /
3 h, 3 days / 6 s, "tomorrow 12:35" / 04:40, and once it was right to the minute. Use it to rank
options against each other on the same minute, never as a clock.

## The placement problem, in one table

| Job | Cores requested | Cores received | GPU's NUMA node | GPU-local cores received |
|---|---|---|---|---|
| 1187652 | 4 | 1-2,32-33 | 0 (0–15) | 2 |
| 1187770 | 4 (+ enforce-binding) | 1-2,32-33 | 0 | 2 |
| 1193398 | 16 | 16-21,26-27,52-59 | 3 (48–63) | 8 |
| 1197006 | 16 | 0-7,32-39 | 1 (16–31) | **0** |
| 1216261 | 16 | 0-3,8-11,32-39 | 3 (48–63) | **0** |
| 1216060 | 16, no GPU | 12-27 | — | bound to node 1 (12 of 16 there) |
| 1198738, 1203713, 1216040, 1216260 | 64 | 0-63 | various | 16 (bound to them) |

SLURM here spreads a partial allocation across sockets and knows nothing about which socket the
GPU is on. If the measurement needs CPU threads next to the GPU, the choice is: all 64 cores (and
the whole-node wait), or a smaller request that binds to whatever local cores it gets and labels
the result. `job_script_patterns.md` has the binding block that does either.

## Things that were true about this account and may not be about yours

- Fairshare: 0.985 before any job (09-29), 0.283 after 12 GPU-seconds, 0.150 on 12-02 after about
  3 hours of GPU time in total. With a weight of 100,000 on fairshare and 1,000 on age, a user who
  has been quiet for two weeks ranks far above one who ran yesterday.
- Group membership: `jarvis-users`, `jarvis-students`, `jarvis-users-h100` (which also opens
  `gpu-h200`). A new user has only `gpu-l40s` and the CPU partitions until IT adds the group.
