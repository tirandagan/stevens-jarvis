# JARVIS cluster facts

Everything here was read from Stevens IT's documentation and then checked live on the cluster
between 2026-09-29 and 2026-10-29 (login-node probes and twelve real jobs). Where the two
disagreed, the live value is given and the page's value is noted. Anything not checked is marked
**unverified**. Re-check after cluster maintenance: the probe commands are at the end.

## Contents

1. What JARVIS is
2. Access, login, groups
3. Partitions and their limits
4. Nodes and GPUs
5. Scheduler configuration that changes how you ask for things
6. Software: modules, compilers, Python, containers, tools
7. Storage
8. Support and policy
8b. Queue pressure, two snapshots
9. Re-probe commands

## 1. What JARVIS is

JARVIS ("Just A Rather Very Intelligent System") is Stevens Institute of Technology's on-premises
HPC and AI cluster in the Hoboken library data center. Dell hardware, Rocky Linux 9.3, SLURM
23.02.5 under Bright Cluster Manager 10, Kalray Pixstor (GPFS) storage at `/mmfs1`, InfiniBand
HDR 100 Gb and NDR 400 Gb. About 70 servers, 4,000 cores, 29 TB RAM, L40S, H100 NVL, H100 SXM and
H200 GPUs. It is free for Stevens research, scheduled by fairshare. There is no hourly cost, no
root, and no sudo.

It is **not** the commercial "Jarvis Labs" GPU cloud. Nothing about per-hour billing, root VMs or
Docker applies.

A second, CPU-only cluster, **DuckUte** (`duckute.stevens.edu`, OpenHPC, Slurm, 46 old Xeon
nodes, no GPUs), is the fallback for CPU work when JARVIS is busy. Access is a separate request.

## 2. Access, login, groups

| Item | Value |
|---|---|
| Login host | `jarvis.stevens.edu`, round-robin DNS over several login nodes (`l001` = 155.246.125.23, `l002` = 155.246.125.20 observed). `l001` is 2 × 16 Xeon Silver 4314 (32 cores, 2026-12-07; an earlier reading said 96), 251 GB, often 40 to 50 users logged in |
| Username | the short Stevens AD name (for `user123@stevens.edu`, log in as `user123`). Every user is different: this skill reads it from `JARVIS_USER` or `~/.jarvis.conf`, never hard-codes it |
| Password login | Stevens password, then an OKTA multi-factor prompt, on every connection |
| Key login | an SSH public key in `~/.ssh/authorized_keys` on the cluster skips both the password and OKTA. `BatchMode=yes` then works, which is what lets an assistant run read-only probes and compiles. `jarvis setup` installs one |
| VPN | required off campus. The failure signature is DNS: `ssh: Could not resolve hostname jarvis.stevens.edu` |
| Access request | HPC Access Request Form, https://support.stevens.edu/support/catalog/items/156 ; students name a faculty sponsor |
| GPU access | the H100 and H200 partitions are "Limited": `AllowGroups=xiss,jarvis-admins,jarvis-users-h100` on all three (verified 2026-12-02), granted by IT on request (support ticket). `id -Gn` shows your groups. `gpu-l40s` is open to all. **SLURM accepts a job to a partition you cannot use and leaves it pending forever** with the reason `uid N not in group permitted to use this partition`; check before submitting |
| sshd banner | newer OpenSSH clients print "not using a post-quantum key exchange"; harmless, but it contains the word WARNING and trips naive warning counters |

What runs where: **compile and edit on the login node, run only through SLURM.** The FAQ's rule is
"Do not run jobs on the login node, they should be scheduled via slurm." The login node has no GPU
and no `nvidia-smi`.

## 3. Partitions and their limits

Live values from `scontrol show partition` (2026-09-29). The IT page's table is older; differences
are noted.

| Partition | Nodes | GRES per node | Max time | QoS priority | Who | Notes |
|---|---|---|---|---|---|---|
| `gpu-h100sxm` | g[011-014] (4) | `gpu:h100:4` (H100 SXM 80 GB) | **72 h** | 100 | group `jarvis-users-h100` | 64 cores, 503 GB; use for long or multi-GPU work |
| `gpu-h100` | g[001-004] (4) | `gpu:h100:2` (H100 NVL 94 GB) | 24 h | 100 | group `jarvis-users-h100` | 64 cores, 251 GB; same Xeon 8462Y+ CPUs as SXM nodes |
| `gpu-h200` | g[211-213] (3) | `gpu:h200:4` | 24 h | 100 | group `jarvis-users-h100` (**same group as the H100 partitions**, verified 2026-12-02) | 96 cores (Xeon 6747P 2.7 GHz), 1.5 TB; a different CPU model, so CPU-side timings do not transfer |
| `gpu-l40s` | g[101-102], g[201-203] (5) | `gpu:l40s:4` | 24 h | 100 | **all users** | Ada-class GPUs, GDDR6: far lower memory bandwidth than H100 |
| `compute-short` | c[010-040] (c039, c040 added; seen 2026-12-07) | none | 24 h | **500** (highest open queue) | all | CPU work that fits in a day starts fastest here |
| `compute` (default) | c[010-040] | none | 72 h | 400 | all | Xeon Platinum 8358, 64 cores, 256 GB |
| `compute-long` | c[010-040] | none | 168 h | 100 | all | |
| `compute-hf` | c[101-103] | none | 72 h | 100 | all | Xeon Gold 6444Y at 4.0 GHz, 32 cores, 512 GB |
| `compute-v2` | b[005-010] | none | 72 h | 100 | all | Xeon Gold 6444Y 3.6 GHz, **32 cores with SMT (64 threads)**, 512 GB (2026-12-07) |
| `bigmem` | b[001-004] | none | **14 days** (page says 72 h) | 100 | all | 1 TB RAM |
| `preemptable` | b[001-010], c[007-009,101-103] | none | 24 h | 50 | all | **not on the IT page.** MaxNodes=1, `PreemptMode=REQUEUE`: your job can be requeued when higher-priority work arrives. For restartable CPU work only |
| `davidson-dev`, `davidson-prod` | c[001-009] | none | unlimited | 600 | Davidson group | not yours |

The `--gres=gpu:N` line is **mandatory** on a GPU partition; a job without it gets no GPU. The
GRES type can be named (`--gres=gpu:h100:1`) but is not needed when the partition has one type.

OverSubscribe is NO on the GPU partitions and `SelectType=select/cons_tres` with
`CR_CORE_MEMORY`: nodes are shared at core and memory granularity. A job that takes all 64 cores
blocks the whole node even if it uses one of four GPUs.

## 4. Nodes and GPUs

| Node class | Count | CPUs | Sockets × cores | NUMA | RAM | GPUs | Local disk |
|---|---|---|---|---|---|---|---|
| g011–g014 (`gpu-h100sxm`) | 4 | 64, no SMT | 2 × 32 Xeon Platinum 8462Y+ (max 4.1 GHz) | **4 nodes of 16 cores** (0–15, 16–31, 32–47, 48–63) | 503 GB | 4 × H100 SXM 80 GB HBM3, NVLink between them | `/local` NVMe 1.4 TB |
| g001–g004 (`gpu-h100`) | 4 | 64, no SMT | 2 × 32 Xeon Platinum 8462Y+ | 4 nodes of 16 cores | 251 GB | 2 × H100 NVL 94 GB (PCIe form factor) | **unverified** |
| g211–g213 (`gpu-h200`) | 3 | 96 | 2 × 48 Xeon 6747P 2.7 GHz | **unverified** | 1.5 TB | 4 × H200 | NVMe 1.6 TB |
| g101–g102, g201–g203 (`gpu-l40s`) | 5 | 64 | mixed 8358 / 8462Y+ | **unverified** | 256 GB | 4 × L40S | |
| c010–c040 (`compute*`) | 31 (c039, c040 seen in `sinfo` 2026-12-07) | 64, **no SMT** (`ThreadsPerCore=1`, verified 2026-12-07) | 2 × 32 Xeon Platinum 8358 2.6 GHz | | 251 GB (`RealMemory` 257,252 MB) | none | `TmpDisk=0`; no local disk declared |
| b005–b010 (`compute-v2`) | 6 | **32 physical, 64 threads** (2 × 16, `ThreadsPerCore=2`, verified 2026-12-07) | Xeon Gold 6444Y 3.6 GHz | | 512 GB | none | a "64-CPU" request here gets hyper-threads, not cores |

H100 facts from inside jobs (driver 580.82.07, CUDA 13.0 capable; toolkit 12.8 runs against it):

| | H100 SXM (g01x) | H100 NVL (g00x) |
|---|---|---|
| `nvidia-smi` name | `NVIDIA H100 80GB HBM3` | `NVIDIA H100 NVL` |
| Memory | 81,559 MiB | 95,830 MiB |
| Compute capability | 9.0 (`-arch=sm_90`) | 9.0 (`-arch=sm_90`) |
| Max SM / memory clock | 1,980 / 2,619 MHz | 1,785 / 2,619 MHz |
| Power limit | 700 W | 400 W |
| SMs, L2 | 132, 50 MiB | 132, 50 MiB |
| Measured HBM read (256 MiB kernel) | ~2,750 GB/s (82% of 3,352 theoretical) | **unverified** |
| Pinned H2D / D2H (PCIe Gen5 x16) | 55 / 41 GB/s | **unverified** |
| Profiling counters | admin only (`RmProfilingAdminOnly=1`): `ncu` and `nsys --gpu-metrics` fail with `ERR_NVGPUCTRPERM`; `nsys` CUDA tracing works | same |

Both H100 variants are `sm_90`, but they are different parts: never put their timings in one table
without labelling the GPU. The CPUs of both node classes are the same model, so CPU-side timings
transfer between them.

**GPU to CPU affinity.** Each GPU sits on one NUMA node (its `local_cpulist`, 16 cores). SLURM
does **not** place your cores next to your GPU: `gres.conf` lists only `File=/dev/nvidiaN` with no
`Cores=`, so `--gres-flags=enforce-binding` is a no-op here. Every 16-core, one-GPU allocation
observed (five jobs) was split across sockets, and in three of them none of the cores were on the
GPU's NUMA node. See `job_script_patterns.md` for the in-job binding block that handles this.

## 5. Scheduler configuration that changes how you ask for things

| Setting | Value | Consequence |
|---|---|---|
| `DefMemPerCPU` | 4,000 MB | `--cpus-per-task=16` without `--mem` gives 64 GB. Ask explicitly; asking for less helps backfill |
| `--mem` | per node | `--mem=16G` was granted as `SLURM_MEM_PER_NODE=16384` |
| Scheduler | `sched/backfill`, `priority/multifactor`, `preempt/partition_prio`, `preempt_youngest_first` | short, small, honestly-timed jobs slot into gaps ahead of long ones |
| Priority weights | FairShare **100,000**, Partition 10,000, Age 1,000 (saturates at 7 days), QoS 1,000, JobSize 1,000 | your place in the pending list is almost entirely your recent usage; waiting longer adds at most 1,000 points. A typical pending job: FAIRSHARE 7,848, PARTITION 1,000, AGE 2 |
| `OverTimeLimit` 0, `KillWait` 30 s | the job gets SIGTERM at its limit and SIGKILL 30 s later | trap SIGTERM in the script to flush partial results |
| `MinJobAge` 300 s | `scontrol show job` answers for 5 minutes after the job ends; then `sacct` | |
| `JobRequeue` 1 | a job on a failed node is requeued by default | add `#SBATCH --no-requeue` if a rerun would duplicate results files |
| Fairshare | `PriorityDecayHalfLife` 14 days | the factor fell from 0.985 to 0.283 after two six-second GPU jobs: the first usage costs most; it decays over two weeks |
| Per-node caps on the compute QoS (`sacctmgr show qos`, 2026-12-07) | `queue_compute`, `queue_compute_short`, `queue_compute_long`: `cpu=64,mem=250G` per node; `queue_compute_v2` `cpu=64,mem=500G`; `queue_compute_hf` `cpu=32,mem=500G` | **`--mem=0` (all memory) is refused** with `QOSMaxMemoryPerNode`; ask for `--mem=250G` on a whole compute node |
| Per-user limits | none (`MaxJobs`, `MaxSubmit`, `MaxWall`, `GrpTRES` all unset; account `user`, QoS `normal`, share 1). The caps live on the partition QoS: `queue_gpu_h100` 1 day, `queue_gpu_h100sxm` 3 days, `queue_compute_short` 1 day at priority 500 | you may queue a fallback beside the primary job. A `--time` above the cap fails with `QOSMaxWallDurationPerJobLimit` |
| `sbatch --test-only` | prints a predicted start, submits nothing | an **upper bound**: it assumes every running job uses its full limit. Observed: predicted 9 h 46 m, actual 59 min; predicted 2 days, actual immediate (backfill); predicted "tomorrow 12:35", actual 04:40 |
| Steps | since SLURM 22.05 a step (`srun` inside the script) does **not** inherit `--cpus-per-task` | run a multi-threaded binary directly, or pass `srun -c $SLURM_CPUS_PER_TASK` |
| `TmpDisk` | declared 0 | `/local` exists anyway (1.4 TB NVMe on g01x); purge policy **unverified** |
| `seff` | installed | CPU and memory efficiency after a job |

## 6. Software

| Item | Verified value |
|---|---|
| Default shell modules | `slurm/slurm/23.02.5`, `gcc/13.1.0` |
| CUDA | **not on PATH** until a module is loaded. Modules are `cuda12.0/toolkit`, `cuda12.1/toolkit`, `cuda12.2/toolkit`, `cuda12.4/toolkit`, `cuda12.8/toolkit`, `cuda13.0/toolkit` (each with `blas`, `fft`, `nsight`, `profiler` sub-modules). The IT page's `module load cuda12.2` and the template's `cuda/12.1` are **wrong spellings** |
| `cuda12.8/toolkit` | nvcc 12.8.93 at `/cm/shared/apps/cuda12.8/toolkit/12.8.1/bin/nvcc`; `compute-sanitizer` works; no nsight module (Nsight Systems and Compute 2025.3 are under `cuda13.0/nsight/13.0.2`) |
| `module` in non-interactive ssh | the shell function may be missing. `source /etc/profile.d/modules.sh` (present, verified 2026-12-02) before `module load`, or call the toolkit by absolute path |
| Host compilers | gcc 13.1.0 default; `gcc11/11.3.0`, `gcc11/11.5.0`, `gcc/12.1.0`, `intel_oneapi/2024.2.1` modules |
| CMake | `/usr/bin/cmake` 3.20 is **broken** ("Could not find CMAKE_ROOT"); use `module load cmake/3.30.0` |
| Python | system 3.9.18; `python/3.11.10` module; `jupyter/15.5.0` |
| `uv` | **do not use on the GPFS home.** `uv` 0.6.6 unpacks part of a Python download and then one thread blocks in the filesystem; the process becomes an unkillable zombie holding `~/.local/share/uv/python/.lock`, and every later `uv` waits forever. Reproduced twice. `curl`, `tar`, `pip` work. What works: a python-build-standalone CPython tarball unpacked under `~/.local`, a venv from it, and wheels installed with `pip --require-hashes --only-binary :all:` |
| Containers | `apptainer/1.1.9` module; no `singularity`, no Docker. Permission to run a persistent service inside a job: ask support |
| MPI | `hpcx`, `openmpi`, `mpich` under `/cm/shared/apps` |
| Other trees | `/mmfs1/apps`: ansys, comsol, gaussian, intel_oneapi, java, cmake, gcc, git-lfs, gsl, hdf5, netcdf, and a `modulefiles` dir |
| Network from login node | outbound HTTPS works (PyPI, Hugging Face reachable) |
| `ulimit -l` | unlimited on login and compute nodes (large pinned allocations work; 4 GiB verified) |
| `numactl` | present on g01x compute nodes (used by every measurement job) |

## 7. Storage

| Area | Path | Notes |
|---|---|---|
| Home and project data | `/home/<user>` → `/mmfs1/home/<user>` (Pixstor GPFS, 1.2 PB; ~700 TB free in 2026-09) | shared with compute nodes; `quota -s` reports nothing; no per-user quota visible |
| Node-local scratch | `/local` | NVMe, 1.4 TB on g01x; purge policy **unverified**; never assume it survives the job |
| Cluster software | `/cm/shared` | Bright convention |
| Archive | 1 PB, no published path | ask support |
| Transfer | `rsync -az` / `scp` / `sftp` over SSH; GUI clients (WinSCP, FileZilla, MobaXterm) | a 5.7 GB corpus pushed fine with `rsync -a --partial` |

Policy (FAQ): scratch for temporary files; no large or permanent files in home "as this will
affect the backup and recovery of the cluster"; do not install software without permission
(user-space installs under `$HOME` are the usual grey zone; ask before running a service).

## 8. Support and policy

| Who | How |
|---|---|
| All JARVIS support | support@stevens.edu, 201-216-5500, https://support.stevens.edu/ |
| New software, access to a Limited partition, `Cores=` in gres.conf, priority access | a support ticket: https://support.stevens.edu/support/tickets/new |
| Research Computing Services lead | Hammad Ali, hali3@stevens.edu |
| DuckUte | duckute-support@stevens.edu |
| Paid priority | "Researchers have the option to request priority access to the cluster for a fee" (RCS page) |

Best practices the FAQ states: request only what you need; never run jobs on the login node; use
scratch; use modules; do not install software without permission; respect the policies.

## 8b. Queue pressure, two snapshots

| | 2026-09-29 18:00 | 2026-12-02 23:13 |
|---|---|---|
| `gpu-h100` running / pending | 4 / 16 | 5 / 55 |
| `gpu-h100sxm` running / pending | 5 / 16 | 14 / 119 |
| `gpu-l40s` | 9 / 53 | 16 / 52 (g201 drained: "reseat") |
| `gpu-h200` | 2 / 12 | 6 / 156 |
| `compute-short` | | 0 / 2 (idle) |
| H100 GPUs free | 1 node `mixed` | **none**: all 24 H100 GPUs in use, yet 16 to 20 cores and 125 to 290 GB free on every SXM node |
| Pending reasons, `gpu-h100sxm` | | 92 Priority, 10 Dependency, 9 JobHeldUser, 1 Resources, 1 ReqNodeNotAvail, 6 "not in group permitted" |
| Typical competing request | | 12 cores, 1 GPU, 12 h, as arrays of 48 tasks listing all four GPU partitions |

Dependency and JobHeldUser jobs are not competing for the next free GPU. Experienced users list
`gpu-l40s,gpu-h100,gpu-h100sxm,gpu-h200` in one `--partition` and let SLURM pick.

## 9. Re-probe commands

All read-only. Run them after any maintenance window and update this file.

```bash
ssh <user>@jarvis.stevens.edu 'hostname; id -Gn; module avail 2>&1 | grep -i cuda'
ssh <user>@jarvis.stevens.edu 'sinfo -o "%P %l %D %T %G %N"; scontrol show partition gpu-h100sxm'
ssh <user>@jarvis.stevens.edu 'scontrol show node g011 | grep -E "CPUTot|RealMemory|Gres|State"'
ssh <user>@jarvis.stevens.edu 'scontrol show config | grep -E "DefMemPerCPU|SelectType|PriorityDecay|SchedulerType|PreemptType"'
ssh <user>@jarvis.stevens.edu 'sshare -u $USER -U; sacctmgr show assoc user=$USER format=Account,QOS,MaxJobs,MaxSubmit,GrpTRES'
# inside a job only:
nvidia-smi --query-gpu=name,compute_cap,memory.total,clocks.max.sm,clocks.max.mem,driver_version --format=csv
nvidia-smi topo -m; cat /sys/bus/pci/devices/<bus>/local_cpulist; df -h /local; which numactl
```
