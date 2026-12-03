# Job-script patterns that earned their place

Twelve real jobs on JARVIS converged on these blocks. `scripts/sbatch_template.sh` is a complete
script built from them; copy it and change the `run` section. Each block below says what went
wrong without it.

## Contents

1. The header: resource lines that match this cluster
2. Provenance: name the node, the binary and the commit in the log
3. GPU-local core binding (SLURM will not do it for you)
4. Run the program directly, not through `srun`
5. Gate at start: queue early, measure only when ready
6. A fallback job that stands down
7. Telemetry: clocks, tenants, load
8. Exit codes that mean something
9. SIGTERM: flush before the kill
10. Output paths

## 1. The header

```bash
#!/bin/bash
#SBATCH --job-name=myjob
#SBATCH --partition=gpu-h100sxm,gpu-h100    # a list: whichever frees first (label the GPU in the output)
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=16                  # 16 shares the node; 64 takes it (waits far longer)
#SBATCH --mem=32G                           # per node; default is 4000 MB per core, ask for what you use
#SBATCH --gres=gpu:1                        # mandatory on a GPU partition; gpu:4 only on g01x / g21x nodes
#SBATCH --time=00:30:00                     # honest + margin; 24 h cap on gpu-h100, 72 h on gpu-h100sxm
#SBATCH --output=logs/%x-%j.out             # %x job name, %j job id; relative to the submit directory
#SBATCH --error=logs/%x-%j.err
#SBATCH --mail-type=END,FAIL                # with --mail-user=<you>@stevens.edu
```

Every `#SBATCH` line must precede the first command. Options given on the `sbatch` command line
override these, which is how one script serves several shapes
(`sbatch --cpus-per-task=64 --time=01:00:00 job.sbatch`).

Why `--partition` is a list: the two H100 partitions have the same CPU (Xeon Platinum 8462Y+) and
different GPUs (SXM 80 GB vs NVL 94 GB, both `sm_90`). Jobs 1216040 and 1216260 both landed on
`gpu-h100` within hours after days of estimate on `gpu-h100sxm` alone. The log and the results
must name the GPU, which the provenance block does.

## 2. Provenance

```bash
set -o pipefail
section() { echo; echo "=== $1 ==="; }
section job
echo "host=$(hostname) date=$(date -Is) job=$SLURM_JOB_ID partition=$SLURM_JOB_PARTITION"
echo "nodes=$SLURM_JOB_NODELIST cpus_per_task=$SLURM_CPUS_PER_TASK mem_per_node_mb=$SLURM_MEM_PER_NODE gpus=$SLURM_GPUS_ON_NODE visible=$CUDA_VISIBLE_DEVICES"
section cpuset
nproc; grep Cpus_allowed_list /proc/self/status; taskset -cp $$
section cpu
lscpu | grep -E 'Model name|^CPU\(s\)|Socket|NUMA node[0-9]|MHz'
section toolchain
source /etc/profile.d/modules.sh 2>/dev/null; module load cuda12.8/toolkit
nvcc --version | tail -1; gcc --version | head -1; uname -r; module list 2>&1
section identity
cat BUILD_INFO 2>/dev/null || git rev-parse --short HEAD 2>/dev/null || echo "no commit stamp"
sha256sum ./bin/myprog
section gpu_static
nvidia-smi --query-gpu=index,name,compute_cap,memory.total,driver_version,clocks.max.sm,clocks.max.mem,power.limit,pcie.link.gen.current --format=csv
nvidia-smi topo -m
```

Why: `gpu-h100` and `gpu-h100sxm` differ; the same script lands on either; the `.out` file is the
only record of which GPU, which cores and which build produced the numbers. The remote directory
is usually an rsync copy and not a git clone, so a `BUILD_INFO` file written at push time (with a
`-dirty` mark when the tree had uncommitted changes) carries the commit.

## 3. GPU-local core binding

SLURM on JARVIS has no GPU-to-core map (`gres.conf` without `Cores=`), so `--gres-flags=enforce-binding`
is a no-op and a 16-core request lands on both sockets, sometimes with no core on the GPU's socket.

```bash
section topology
BUS=$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader | head -1 | tr 'A-F' 'a-f')
SYS=/sys/bus/pci/devices/${BUS:4}
GPU_LOCAL=$(cat "$SYS/local_cpulist" 2>/dev/null)         # e.g. 16-31
NODE=$(cat "$SYS/numa_node" 2>/dev/null || echo -1)
ALLOWED=$(awk '/Cpus_allowed_list/ {print $2}' /proc/self/status)
echo "gpu_local_cpulist=${GPU_LOCAL:-unknown} gpu_numa_node=$NODE cpus_allowed=$ALLOWED"

expand_cpulist() { local part lo hi out="" IFS=','; for part in $1; do lo=${part%-*}; hi=${part#*-}; for ((c=lo; c<=hi; c++)); do out+="$c "; done; done; echo "$out"; }

section binding
LOCAL_CPUS=""
for c in $(expand_cpulist "$ALLOWED"); do for g in $(expand_cpulist "$GPU_LOCAL"); do [ "$c" = "$g" ] && LOCAL_CPUS+="${LOCAL_CPUS:+,}$c"; done; done
N_LOCAL=$(echo "$LOCAL_CPUS" | tr ',' '\n' | grep -c .)
MIN_LOCAL=${MIN_LOCAL_CORES:-1}                             # sbatch --export=ALL,MIN_LOCAL_CORES=16 to insist
if [ "$N_LOCAL" -lt "$MIN_LOCAL" ]; then
    echo "FATAL: $N_LOCAL GPU-local cores in allocation $ALLOWED (GPU on $GPU_LOCAL); need $MIN_LOCAL"; exit 3
fi
BIND="numactl --physcpubind=$LOCAL_CPUS --membind=$NODE"
$BIND true 2>/dev/null || BIND="taskset -c $LOCAL_CPUS"    # taskset if numactl refuses; memory then follows first touch
echo "bind_command=$BIND gpu_local_cores=$N_LOCAL of $SLURM_CPUS_PER_TASK placement=$([ "$N_LOCAL" -ge "$SLURM_CPUS_PER_TASK" ] && echo local || echo SPLIT)"
export OMP_NUM_THREADS=$N_LOCAL OMP_PROC_BIND=close OMP_PLACES=cores
```

Decide `MIN_LOCAL_CORES` by what the measurement needs: a GPU-only kernel timing tolerates remote
cores (set 1 and label `placement=SPLIT`); a CPU baseline that must sit beside the GPU needs 16,
and then only a 64-core request guarantees it (see `job_history.md` for what that costs in queue
time). Jobs 1197006 and 1216261 stopped here, which was the right outcome: a wrong placement
silently measured is worse than a job that exits in two seconds.

## 4. Run the program directly

```bash
$BIND ./bin/myprog --args          # not: srun ./bin/myprog
```

Since SLURM 22.05 an `srun` step inside a batch script does not inherit `--cpus-per-task`; an
OpenMP program under `srun` gets one core. Either run the binary directly (the batch step already
owns the allocation) or write `srun -c $SLURM_CPUS_PER_TASK`. Running directly also lets
`numactl`/`taskset` apply.

## 5. Gate at start

A queued job's script is frozen at submission, but files it reads at start are live. So a job can
be queued hours or days before its inputs are final, and refuse to measure if they are not:

```bash
section readiness
READY=$(sed -n 's/^git=//p' jobs/READY 2>/dev/null)
BUILT=$(sed -n 's/^#define MYPROG_GIT_COMMIT "\(.*\)"$/\1/p' build/build_info.h 2>/dev/null)
case "$READY" in ""|*-dirty) echo "FATAL: jobs/READY is '${READY:-missing}'. Commit, push, write READY, resubmit."; exit 4 ;; esac
[ "$READY" = "$BUILT" ] || { echo "FATAL: READY=$READY but the binary is $BUILT. Rebuild."; exit 4; }
[ build/build_info.h -nt ./bin/myprog ] && { echo "FATAL: binary older than its build stamp (interrupted make?)"; exit 4; }
unset MYPROG_GIT_COMMIT                     # sbatch exports the login shell's environment; never trust it for identity
```

Job 1216260 queued at 08:14 and the readiness file was written later that morning; the job
started at 12:36 and found it. Without the gate, submitting early means risking a run on stale
inputs. A dirty-tree build (`<hash>-dirty`) is refused for the same reason.

## 6. A fallback that stands down

When the primary request may not start in time, submit a smaller one beside it (there are no
per-user submit limits) and let the second exit if the first has already run:

```bash
section standdown
if [ -n "${PRIMARY_JOB:-}" ]; then
    STATE=$(sacct -j "$PRIMARY_JOB" -X -n -o State | head -1 | tr -d ' ')
    case "$STATE" in RUNNING|COMPLETED|COMPLETING) echo "primary $PRIMARY_JOB is $STATE: standing down"; exit 0 ;; esac
    echo "primary $PRIMARY_JOB is ${STATE:-unknown}: proceeding"
fi
# submit as:  sbatch --export=ALL,PRIMARY_JOB=<id> fallback.sbatch
```

Job 1216060 (16 cores, no GPU) stood beside 1216040 (whole node, one GPU) this way, started in
six seconds, and gave preliminary numbers 30 hours before the primary. Decide and write down in
advance which run counts if both complete, and cancel the loser with `scancel`.

## 7. Telemetry

```bash
section tenants
uptime; squeue -w "$SLURMD_NODENAME" -o "%i %u %C %b %T %M"; nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv
section gpu_before
nvidia-smi --query-gpu=clocks.sm,clocks.mem,temperature.gpu,power.draw,clocks_throttle_reasons.active --format=csv
mkdir -p logs
nvidia-smi --query-gpu=timestamp,clocks.sm,clocks.mem,temperature.gpu,power.draw,utilization.gpu --format=csv -lms 1000 > logs/gpu-telemetry-$SLURM_JOB_ID.csv &
SAMPLER=$!
# ... run ...
kill $SAMPLER 2>/dev/null; wait $SAMPLER 2>/dev/null
section gpu_after
nvidia-smi --query-gpu=clocks.sm,clocks.mem,temperature.gpu,power.draw,clocks_throttle_reasons.active --format=csv
```

Nodes are shared: job 1216060 ran beside three NAMD tasks holding 24 cores and 4 GPUs (load 25).
The log must say so, or a slow run looks like a slow program. The H100 reaches 1,980 MHz within
half a second of work; one warmup pass covers the clock ramp.

## 8. Exit codes

Make each phase's exit code visible in the last line and exit non-zero on the first failure:

```bash
section exit
echo "validate_rc=$VALIDATE_RC run_rc=$RUN_RC"
[ "$VALIDATE_RC" -ne 0 ] && exit "$VALIDATE_RC"
exit "$RUN_RC"
```

`sacct` then shows `FAILED` with the code, and `grep -E '^(FATAL|.*_rc=)' logs/*.out` tells the
story without reading the file. A `timeout` wrapper returns 124 when the time box ran out, which
is not a program failure; say so in the log.

## 9. SIGTERM

`OverTimeLimit=0` and `KillWait=30`: at the time limit the job gets SIGTERM and, 30 seconds later,
SIGKILL. A long run that writes its results at the end loses everything; one that appends rows as
it goes loses nothing. If the program buffers, trap the signal:

```bash
trap 'echo "SIGTERM at $(date -Is): time limit reached"; kill -TERM $CHILD 2>/dev/null; wait $CHILD' TERM
./bin/myprog --args & CHILD=$!; wait $CHILD
```

## 10. Output paths

`--output` paths are relative to the directory `sbatch` was run from, and the directory must
exist: SLURM does not create `logs/`. Put `mkdir -p logs results` in the script for files the
script writes, and create the `--output` directory before submitting. Name result files with a
timestamp and the job id so no run overwrites another; results are records.
