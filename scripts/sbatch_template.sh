#!/bin/bash
#SBATCH --job-name=myjob
#SBATCH --partition=gpu-h100sxm,gpu-h100    # whichever frees first; the log names the GPU it got
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=16                  # 16 shares the node; 64 takes it and waits far longer
#SBATCH --mem=32G                           # per node; the default is 4000 MB per core
#SBATCH --gres=gpu:1                        # mandatory on a GPU partition
#SBATCH --time=00:30:00                     # honest + margin; caps: 24 h gpu-h100, 72 h gpu-h100sxm
#SBATCH --output=logs/%x-%j.out             # relative to the directory you run sbatch from; mkdir logs first
#SBATCH --error=logs/%x-%j.err
#SBATCH --mail-type=END,FAIL
##SBATCH --mail-user=you@stevens.edu        # uncomment and fill in

# sbatch_template.sh - a JARVIS job script with the blocks that twelve real jobs showed to be
# necessary (see references/job_script_patterns.md). Copy it, change the "run" section, and
# submit from the directory that holds your binary:
#     mkdir -p logs && sbatch jobs/myjob.sbatch
# Dry run first (submits nothing):   sbatch --test-only jobs/myjob.sbatch
# Shapes without editing the file:   sbatch --cpus-per-task=64 --time=01:00:00 jobs/myjob.sbatch
# Insist on GPU-local cores:         sbatch --export=ALL,MIN_LOCAL_CORES=16 jobs/myjob.sbatch
# Stand down if a primary job ran:   sbatch --export=ALL,PRIMARY_JOB=<id> jobs/myjob.sbatch

set -o pipefail
section() { echo; echo "=== $1 ==="; }
Q='--format=csv'
BIN=./bin/myprog                            # <-- your program
mkdir -p logs results

# ---- 1. provenance: which node, which GPU, which build ------------------------------------
section job
echo "host=$(hostname) date=$(date -Is) job=$SLURM_JOB_ID partition=$SLURM_JOB_PARTITION"
echo "nodes=$SLURM_JOB_NODELIST cpus_per_task=$SLURM_CPUS_PER_TASK mem_per_node_mb=$SLURM_MEM_PER_NODE gpus=$SLURM_GPUS_ON_NODE visible=$CUDA_VISIBLE_DEVICES"
echo "time_limit=$(squeue -h -j "$SLURM_JOB_ID" -o %l 2>/dev/null)"

section cpuset
nproc; grep Cpus_allowed_list /proc/self/status; taskset -cp $$

section cpu
lscpu | grep -E 'Model name|^CPU\(s\)|Socket|NUMA node[0-9]|CPU max MHz'

section toolchain
source /etc/profile.d/modules.sh 2>/dev/null
module load cuda12.8/toolkit
nvcc --version | tail -1; gcc --version | head -1; uname -r; module list 2>&1

section identity
cat BUILD_INFO 2>/dev/null || git rev-parse --short HEAD 2>/dev/null || echo "no commit stamp"
if [ ! -x "$BIN" ]; then echo "FATAL: $BIN is not built (login node: module load cuda12.8/toolkit && make)"; exit 2; fi
sha256sum "$BIN"

# ---- 2. stand down if a primary job already ran (fallback pattern) ------------------------
section standdown
if [ -n "${PRIMARY_JOB:-}" ]; then
    STATE=$(sacct -j "$PRIMARY_JOB" -X -n -o State 2>/dev/null | head -1 | tr -d ' ')
    case "$STATE" in
        RUNNING|COMPLETED|COMPLETING) echo "primary $PRIMARY_JOB is $STATE: standing down"; exit 0 ;;
    esac
    echo "primary $PRIMARY_JOB is ${STATE:-unknown}: proceeding"
else
    echo "no primary job (PRIMARY_JOB unset)"
fi

# ---- 3. GPU identity and topology ---------------------------------------------------------
section gpu_static
nvidia-smi --query-gpu=index,name,compute_cap,memory.total,driver_version,clocks.max.sm,clocks.max.mem,power.limit,pcie.link.gen.current $Q
nvidia-smi topo -m

section topology
BUS=$(nvidia-smi --query-gpu=pci.bus_id --format=csv,noheader | head -1 | tr 'A-F' 'a-f')
SYS=/sys/bus/pci/devices/${BUS:4}
GPU_LOCAL=$(cat "$SYS/local_cpulist" 2>/dev/null)
NODE=$(cat "$SYS/numa_node" 2>/dev/null || echo -1)
ALLOWED=$(awk '/Cpus_allowed_list/ {print $2}' /proc/self/status)
echo "gpu_local_cpulist=${GPU_LOCAL:-unknown} gpu_numa_node=$NODE cpus_allowed=$ALLOWED"

# ---- 4. bind to the GPU-local cores of this allocation (SLURM does not) -------------------
expand_cpulist() {
    local part lo hi out="" IFS=','
    for part in $1; do lo=${part%-*}; hi=${part#*-}; for ((c = lo; c <= hi; c++)); do out+="$c "; done; done
    echo "$out"
}
section binding
LOCAL_CPUS=""
if [ -n "$GPU_LOCAL" ] && [ "$NODE" -ge 0 ]; then
    for c in $(expand_cpulist "$ALLOWED"); do
        for g in $(expand_cpulist "$GPU_LOCAL"); do [ "$c" = "$g" ] && LOCAL_CPUS+="${LOCAL_CPUS:+,}$c"; done
    done
fi
N_LOCAL=$(echo "$LOCAL_CPUS" | tr ',' '\n' | grep -c .)
MIN_LOCAL=${MIN_LOCAL_CORES:-1}
if [ "$N_LOCAL" -lt "$MIN_LOCAL" ]; then
    echo "FATAL: $N_LOCAL GPU-local cores in allocation $ALLOWED (GPU on ${GPU_LOCAL:-?}); MIN_LOCAL_CORES=$MIN_LOCAL."
    echo "       Resubmit (a new allocation may differ), ask for all 64 cores, or lower MIN_LOCAL_CORES and accept placement=SPLIT."
    exit 3
fi
if [ "$N_LOCAL" -gt 0 ]; then
    BIND="numactl --physcpubind=$LOCAL_CPUS --membind=$NODE"
    if ! command -v numactl >/dev/null || ! $BIND true 2>/dev/null; then BIND="taskset -c $LOCAL_CPUS"; fi
    export OMP_NUM_THREADS=$N_LOCAL
else
    BIND=""; export OMP_NUM_THREADS=$SLURM_CPUS_PER_TASK
fi
PLACEMENT=$([ "$N_LOCAL" -ge "${SLURM_CPUS_PER_TASK:-1}" ] && echo local || echo SPLIT)
echo "bind_command=${BIND:-none} gpu_local_cores=$N_LOCAL of $SLURM_CPUS_PER_TASK placement=$PLACEMENT"
export OMP_PROC_BIND=close OMP_PLACES=cores

# ---- 5. tenants and telemetry -------------------------------------------------------------
section tenants
uptime
squeue -w "$SLURMD_NODENAME" -o "%i %u %C %b %T %M"
nvidia-smi --query-compute-apps=pid,process_name,used_memory $Q

section gpu_before
nvidia-smi --query-gpu=clocks.sm,clocks.mem,temperature.gpu,power.draw,clocks_throttle_reasons.active $Q
nvidia-smi --query-gpu=timestamp,clocks.sm,clocks.mem,temperature.gpu,power.draw,utilization.gpu,utilization.memory $Q -lms 1000 \
    > logs/gpu-telemetry-$SLURM_JOB_ID.csv &
SAMPLER=$!

finish() {
    kill $SAMPLER 2>/dev/null; wait $SAMPLER 2>/dev/null
    section gpu_after
    nvidia-smi --query-gpu=clocks.sm,clocks.mem,temperature.gpu,power.draw,clocks_throttle_reasons.active $Q
    section exit
    echo "validate_rc=$VALIDATE_RC run_rc=$RUN_RC placement=$PLACEMENT"
}
# At the time limit SLURM sends SIGTERM, then SIGKILL 30 s later: flush what exists.
trap 'echo "SIGTERM at $(date -Is): time limit reached"; kill -TERM $CHILD 2>/dev/null; wait $CHILD 2>/dev/null; RUN_RC=124; finish; exit 124' TERM
VALIDATE_RC=skipped; RUN_RC=skipped

# ---- 6. run: directly, not through srun (a step would not inherit --cpus-per-task) ----------
section validate
$BIND $BIN --validate
VALIDATE_RC=$?
if [ "$VALIDATE_RC" -ne 0 ]; then finish; exit "$VALIDATE_RC"; fi

section run
STAMP=$(date +%Y-%m-%d_%H%M%S)
$BIND $BIN --run --out "results/${STAMP}_${SLURM_JOB_ID}.csv" &
CHILD=$!
wait $CHILD
RUN_RC=$?

finish
exit "$RUN_RC"
