# Troubleshooting on JARVIS

Symptoms seen between 2026-09-29 and 2026-10-29, with the cause found and the fix that worked.
Ordered from the laptop outward: connection, login node, build, submission, inside the job.

## Connection

| Symptom | Cause | Fix |
|---|---|---|
| `ssh: Could not resolve hostname jarvis.stevens.edu: nodename nor servname provided, or not known` | off campus with the VPN down (the name only resolves on the campus network or over VPN), or the laptop is offline | connect the Stevens VPN, retry. `jarvis check` tests DNS first and says this |
| `Permission denied (publickey,...)` with `BatchMode=yes` | no key installed for this username, or the wrong username | `jarvis setup` (asks for the username, generates a key, runs `ssh-copy-id`; the one interactive step) |
| The connection hangs then asks for a password | key not installed; password login still works with OKTA | same |
| `WARNING: connection is not using a post-quantum key exchange` | new OpenSSH client, old server | harmless; exclude it when counting compiler warnings |
| `ControlPath too long` or `unix_listener: path ... too long for Unix domain socket` | macOS caps the socket path at 104 bytes | use `ControlPath ~/.ssh/cm-%C` (a hash) in `~/.ssh/config`, as `setup` writes |
| A polling loop over ssh behaves oddly in zsh | zsh does not word-split unquoted variables | write poll loops as explicit `bash` scripts, or do not poll at all (see the playbook) |
| The laptop lost the connection overnight; was the job affected? | no: the job runs on the cluster, not over the connection | pull the logs when back online |

## Login node

| Symptom | Cause | Fix |
|---|---|---|
| `nvcc: command not found` | no CUDA module loaded | `module load cuda12.8/toolkit` (modules are `cudaXX.Y/toolkit`; `cuda12.2` and `cuda/12.1` are wrong spellings) |
| `module: command not found` over non-interactive ssh | the `module` shell function is defined by a profile script that non-login shells skip | `source /etc/profile.d/modules.sh` first, or use the toolkit by absolute path: `/cm/shared/apps/cuda12.8/toolkit/12.8.1/bin/nvcc` |
| `cmake: Could not find CMAKE_ROOT` | the system cmake 3.20 is broken | `module load cmake/3.30.0` |
| `nvidia-smi: command not found` | login nodes have no GPU and no driver tools | only inside a job (`srun --jobid=<id> --overlap nvidia-smi` on a running job) |
| `uv` hangs forever, cannot be killed | `uv` 0.6.6 deadlocks on the GPFS home while unpacking Python; the zombie holds `~/.local/share/uv/python/.lock` | never use `uv` on JARVIS. Unpack a python-build-standalone tarball under `~/.local`, make a venv, `pip install --require-hashes --only-binary :all:` from a requirements file exported on the laptop |
| A long compile is slow | 40 to 50 users share the login node (load 7 to 8 is normal) | fine for compiles; never time anything there |
| `python3` is 3.9 after `module load python/3.11.10` | the module adds a `python3.11` binary, not `python3` | call `python3.11`, or use your own venv |

## Build

| Symptom | Cause | Fix |
|---|---|---|
| An intrinsics-header error with `-march=sapphirerapids` | the host compiler behind nvcc is too old for the flag | `gcc --version`; `module load gcc/12.1.0` or `gcc11`; record what was needed |
| The binary dies with `Illegal instruction` on another machine | built with `-march=sapphirerapids` (the g00x/g01x CPUs) | build for the CPU it runs on; keep the cluster build for the cluster |
| Warning count is 1 with a clean compile | the ssh banner's WARNING line was counted | filter `post-quantum` out of the count |

## Submission

| Symptom | Cause | Fix |
|---|---|---|
| `sbatch: error: Batch job submission failed: User's group not permitted to use this partition` | the partition is Limited and you are not in its group | `id -Gn`; request access by ticket; meanwhile use a partition you have (`gpu-l40s` is open) |
| `... Requested node configuration is not available` | no node in the partition has that many cores, GPUs or that much memory (e.g. `--gres=gpu:4` on `gpu-h100`, which has 2 per node) | match the node table in `cluster_facts.md` |
| `... Requested time limit is invalid` | `--time` above the cap (24 h / 72 h) | lower it |
| `--gres` missing on a GPU partition | no GPU is allocated; `nvidia-smi` in the job shows nothing | `#SBATCH --gres=gpu:1` is mandatory |
| Job pending for days, reason `Priority` | whole-node requests with long limits on a busy partition (one 64-core, 30-minute job waited 66 hours) | `jarvis shop`: widen partitions, shorten the limit, shrink cores or memory, or queue a smaller fallback. See `scheduling_playbook.md` |
| Estimated start keeps slipping | jobs ahead of you are being extended or new higher-priority jobs arrive | same; widen with `scontrol update JobId=<id> Partition=gpu-h100sxm,gpu-h100` |
| `squeue --start` shows `N/A` | SLURM has not scheduled the job in its backfill pass yet (too far down the queue) | wait one backfill cycle (minutes) and ask again; if still N/A after an hour, the queue is deep: shop |

## Inside the job

| Symptom | Cause | Fix |
|---|---|---|
| The OpenMP program runs on one core although `--cpus-per-task=16` | since SLURM 22.05 an `srun` step does not inherit `--cpus-per-task` | run the binary directly in the script, or `srun -c $SLURM_CPUS_PER_TASK ./prog` |
| Your cores are on the wrong socket for the GPU (e.g. cores `0-7,32-39`, GPU on NUMA node 1 = cores 16-31) | SLURM has no GPU-to-core map here; `--gres-flags=enforce-binding` does nothing | compute the intersection of `Cpus_allowed_list` and the GPU's `local_cpulist` in the script and bind with `numactl --physcpubind=... --membind=<node>`; stop loudly if the intersection is empty. Asking for all 64 cores guarantees the 16 local ones but waits far longer (see the playbook); 16-core requests were split across sockets every time |
| `ncu` or `nsys --gpu-metrics-devices` fails with `ERR_NVGPUCTRPERM` | `RmProfilingAdminOnly=1` | `nsys` CUDA tracing still works; counters need a support ticket |
| `compute-sanitizer` timings are 3× slower | expected (launch latency ~28 µs under the sanitizer) | never time under the sanitizer |
| The first CUDA call costs ~120 ms | context creation | keep it out of timed regions; one warmup pass |
| Pageable copies vary 5% run to run, pinned do not | pageable copies stage through a CPU memcpy and feel host load | time from pinned memory |
| Other tenants on the node | the node is shared at core granularity (OverSubscribe=NO still shares a node between jobs that together fit) | log `squeue -w $SLURMD_NODENAME` and `uptime` at start and end; say so in the results |
| A node `drng`/`drain` while your job is pending for it | maintenance | the job waits for another node or `ReqNodeNotAvail` appears; widen the partition |
| `jarvis submit SCRIPT` with **no options** fails with `sbatch: error: Unable to open file .../logs` | ssh joins the arguments into one line, so the empty options argument vanishes and the `--output` directory list is read as the options; `sbatch` then gets the log folder as its script (seen 2026-12-07, job script with `--output=…/jobs/logs/%x-%j.out`) | fixed in 1.2.1 (the fields travel behind a one-byte marker, so an empty one survives the join); on an older copy pass any harmless option, e.g. `jarvis submit SCRIPT --comment=NAME`, or `jarvis update` |
