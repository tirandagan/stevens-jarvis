#!/usr/bin/env bash
# jarvis - operate JARVIS (Stevens Institute of Technology's SLURM cluster) from a laptop.
#
#   Installed as the `jarvis` command by `setup` (or `link`): run `jarvis <command>` from any directory.
#   Before that, call the script by path: <skill>/scripts/jarvis.sh <command>.
#
#   setup [--user U] [--key PATH] [--no-copy]   collect the username, write ~/.jarvis.conf and an ssh
#                                              alias, generate an ed25519 key, install it with
#                                              ssh-copy-id (password + OKTA once), verify key login
#   check                 DNS/VPN, key login, groups, CUDA modules, fairshare, your queue
#   status                your queue and the last day of accounting
#   queue [PARTITIONS]    pressure per partition: running/pending, reasons, free GPUs per node,
#                         when running jobs end, pending jobs that already have a start estimate
#   why JOBID             reason, estimated start, priority factors, rank in the queue, verdict
#   estimate SCRIPT [sbatch options]   one `sbatch --test-only` (submits nothing), wait vs budget
#   shop SCRIPT [--budget H]           the alternatives matrix: partitions, time, cores, memory,
#                                      GPUs, no-GPU; each dry-run, sorted by predicted start
#   submit SCRIPT [sbatch options]     dry-run, create the --output directory, sbatch; prints the job id
#   cancel JOBID...                    scancel
#   modify JOBID KEY=VALUE...          scontrol update on a pending job (Partition=, TimeLimit=, NumCPUs=,
#                                      MinMemoryNode=, Deadline=...); keeps its place in line
#   node NAME             one node: state, cores, memory, GPUs in use, who is on it, end times
#   history [DAYS]        your jobs with queue wait, elapsed, node and request (default 60 days)
#   push | build | pull | all          generic rsync up, remote make, rsync down (configurable)
#   ssh [COMMAND]         a shell, or one command, on the login node as the configured user
#   conf                  the effective configuration and where each value came from
#   update [--check]      pull the latest skill from github.com/tirandagan/stevens-jarvis (or just report)
#   link [--dir DIR]      put `jarvis` on the PATH (a symlink to this script); setup does this too
#   unlink                remove that symlink
#   banner                the banner
#
# `submit`, `cancel` and `modify` are the only commands that change the queue, and they echo the
# exact SLURM command they ran. Everything else is read-only; `setup` writes local files and one
# authorized_keys line on the cluster; `push`/`pull` move files.
#
# Configuration (environment > <repo>/.jarvis.conf > ~/.jarvis.conf > defaults):
#   JARVIS_USER        your short Stevens username (no default: `setup` asks, or ssh config's User)
#   JARVIS_HOST        jarvis.stevens.edu
#   JARVIS_DIR         remote working directory, default ~/<repo basename>
#   JARVIS_KEY         ssh private key for the cluster, default ~/.ssh/id_ed25519_jarvis
#   JARVIS_WAIT_BUDGET_H  hours you are willing to wait for a start, default 4
#   JARVIS_MODULES     modules to load before building, default "cuda12.8/toolkit"
#   JARVIS_BUILD       remote build command, default "make"
#   JARVIS_PUSH        what to rsync up, default "." (the repository root)
#   JARVIS_EXCLUDES    rsync excludes, default ".git bin build .venv __pycache__ node_modules .DS_Store"
#   JARVIS_PULL        remote dirs to rsync down (new files only), default "results logs"
#   JARVIS_QUIET=1     no banner

set -euo pipefail

VERSION=1.2.1
# the real location of this script, even when run through the `jarvis` symlink on the PATH
SELF=${BASH_SOURCE[0]}
while [ -L "$SELF" ]; do _t=$(readlink "$SELF"); case "$_t" in /*) SELF=$_t ;; *) SELF=$(dirname "$SELF")/$_t ;; esac; done
HERE=$(cd "$(dirname "$SELF")" && pwd -P)   # physical path: a symlinked install still updates and links correctly
# how to tell the user to call us back: `jarvis` once linked, the script path before that
ME=$(basename "$0"); [ "$ME" = jarvis ] || ME=$0
REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || pwd)
GPU_PARTITIONS="gpu-h100sxm gpu-h100 gpu-h200 gpu-l40s"
declare -A SRC=()

banner() {
    [ "${JARVIS_QUIET:-0}" = 1 ] && return 0
    cat <<'B'
 ╦╔═╗╦═╗╦  ╦╦╔═╗
 ║╠═╣╠╦╝╚╗╔╝║╚═╗   Jarvis Skill
╚╝╩ ╩╩╚═ ╚╝ ╩╚═╝   by Tiran Dagan (tdagan@stevens.edu)
B
}

die() { echo "jarvis: $*" >&2; exit 1; }
usage() { sed -n '2,47p' "$SELF" | sed 's/^# \{0,1\}//'; exit 2; }

# ---------------------------------------------------------------- configuration
load_conf() {
    local f=$1 k v
    [ -f "$f" ] || return 0
    while IFS='=' read -r k v; do
        case "$k" in JARVIS_[A-Z_]*) ;; *) continue ;; esac
        v=${v%%#*}; v=${v%"${v##*[![:space:]]}"}; v=${v#\"}; v=${v%\"}; v=${v#\'}; v=${v%\'}
        if [ -z "${!k:-}" ]; then export "$k=$v"; SRC[$k]=$f; fi
    done < <(grep -E '^JARVIS_[A-Z_]+=' "$f" || true)
}
for k in JARVIS_USER JARVIS_HOST JARVIS_DIR JARVIS_KEY JARVIS_WAIT_BUDGET_H JARVIS_MODULES JARVIS_BUILD JARVIS_PUSH JARVIS_EXCLUDES JARVIS_PULL; do
    [ -n "${!k:-}" ] && SRC[$k]=environment
done
load_conf "$REPO_ROOT/.jarvis.conf"
load_conf "$HOME/.jarvis.conf"
JARVIS_HOST=${JARVIS_HOST:-jarvis.stevens.edu}
JARVIS_DIR=${JARVIS_DIR:-"~/$(basename "$REPO_ROOT")"}
JARVIS_KEY=${JARVIS_KEY:-$HOME/.ssh/id_ed25519_jarvis}
JARVIS_WAIT_BUDGET_H=${JARVIS_WAIT_BUDGET_H:-4}
JARVIS_MODULES=${JARVIS_MODULES:-cuda12.8/toolkit}
JARVIS_BUILD=${JARVIS_BUILD:-make}
JARVIS_PUSH=${JARVIS_PUSH:-.}
JARVIS_EXCLUDES=${JARVIS_EXCLUDES:-".git bin build .venv __pycache__ .mypy_cache .ruff_cache node_modules .DS_Store"}
JARVIS_PULL=${JARVIS_PULL:-"results logs"}
if [ -z "${JARVIS_USER:-}" ]; then
    # ssh config may already carry a User for the host (setup writes one)
    u=$(ssh -G "$JARVIS_HOST" 2>/dev/null | awk '/^user /{print $2}')
    if [ -n "$u" ] && [ "$u" != "$USER" ]; then JARVIS_USER=$u; SRC[JARVIS_USER]="ssh config"
    else JARVIS_USER=$USER; SRC[JARVIS_USER]="local \$USER (unconfigured: run setup)"; fi
fi
TARGET="$JARVIS_USER@$JARVIS_HOST"
KEY_OPT=""; [ -f "$JARVIS_KEY" ] && KEY_OPT="-i $JARVIS_KEY"
SSH_OPTS="-o ConnectTimeout=20 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR $KEY_OPT"

# ssh wrapper: non-interactive, banner lines ("** WARNING: ... post-quantum ...") filtered
rssh() { ssh $SSH_OPTS "$TARGET" "$@" 2> >(grep -v -E '^\*\*' >&2); }
# feed a bash script on stdin, with arguments
rbash() { rssh bash -s -- "$@"; }
# ssh joins its arguments into one command line, so an empty argument vanishes and every later one
# shifts left. Fields that may be empty travel base64-encoded behind a one-byte marker: b64 "" is
# never the empty string; the cluster side decodes and strips the marker (v=${v#x}).
b64() { printf 'x%s' "$1" | base64 | tr -d '\n'; }

fmt_dur() {   # seconds -> "3d 04h", "4h 36m", "12m", "now"
    local s=$1
    if [ "$s" -le 60 ]; then echo now; elif [ "$s" -lt 3600 ]; then printf '%dm' $((s/60))
    elif [ "$s" -lt 172800 ]; then printf '%dh %02dm' $((s/3600)) $(((s%3600)/60))
    else printf '%dd %02dh' $((s/86400)) $(((s%86400)/3600)); fi
}
to_minutes() {  # SLURM time: D-HH:MM:SS | D-HH:MM | D-HH | HH:MM:SS | MM:SS | MM
    local t=$1 d=0 h=0 m=0 s=0 rest
    if [[ $t == *-* ]]; then d=${t%%-*}; rest=${t#*-}; IFS=: read -r h m s <<< "$rest"
    else
        case "$(tr -dc ':' <<< "$t" | wc -c | tr -d ' ')" in
            2) IFS=: read -r h m s <<< "$t" ;; 1) IFS=: read -r m s <<< "$t" ;; 0) m=$t ;;
        esac
    fi
    echo $(( ${d:-0}*1440 + ${h:-0}*60 + ${m:-0} + ( ${s:-0} > 0 ? 1 : 0 ) ))
}
from_minutes() { local m=$1; printf '%02d:%02d:00' $((m/60)) $((m%60)); }

# ---------------------------------------------------------------- connection diagnosis
diagnose_ssh() {   # prints a one-line diagnosis; returns 0 when key login works
    local err rc=0
    err=$(ssh $SSH_OPTS "$TARGET" true 2>&1) || rc=$?
    err=$(grep -v -E '^\*\*' <<< "$err" || true)
    if [ $rc -eq 0 ]; then echo "login: OK as $TARGET (key, no password)"; return 0; fi
    case "$err" in
        *"Could not resolve hostname"*) echo "login: DNS cannot resolve $JARVIS_HOST. Off campus this means the Stevens VPN is not connected (or the laptop is offline). Connect the VPN and retry." ;;
        *"Permission denied"*)          echo "login: $TARGET refused the key (Permission denied). Wrong username, or no key installed for it: run  jarvis.sh setup" ;;
        *"timed out"*|*"Operation timed out"*) echo "login: connection to $JARVIS_HOST timed out: VPN or network." ;;
        *"Host key verification failed"*) echo "login: host key problem; run  ssh $TARGET  once by hand to accept it." ;;
        *) echo "login: FAILED: ${err:-unknown error}" ;;
    esac
    return 1
}

# ---------------------------------------------------------------- setup
write_alias() {   # $1 user, $2 key: a "Host jarvis" entry; ControlPath uses %C (macOS caps socket paths at 104 bytes)
    local user=$1 key=$2 idline=""
    mkdir -p "$HOME/.ssh"; chmod 700 "$HOME/.ssh"; touch "$HOME/.ssh/config"; chmod 600 "$HOME/.ssh/config"
    if grep -q -E '^Host[[:space:]]+jarvis([[:space:]]|$)' "$HOME/.ssh/config"; then
        echo "setup: ~/.ssh/config already has a 'Host jarvis' entry; left unchanged (check its User is $user)"; return 0
    fi
    [ -f "$key" ] && idline="    IdentityFile $key"$'\n'
    printf '\nHost jarvis %s\n    HostName %s\n    User %s\n%s    ControlMaster auto\n    ControlPath ~/.ssh/cm-%%C\n    ControlPersist 4h\n    ServerAliveInterval 60\n' \
        "$JARVIS_HOST" "$JARVIS_HOST" "$user" "$idline" >> "$HOME/.ssh/config"
    echo "setup: added 'Host jarvis' to ~/.ssh/config (ssh jarvis)"
}

do_setup() {
    banner
    local user="" key="" copy=1 arg
    while [ $# -gt 0 ]; do
        arg=$1; shift
        case "$arg" in
            --user) user=$1; shift ;;  --user=*) user=${arg#*=} ;;
            --key)  key=$1; shift ;;   --key=*)  key=${arg#*=} ;;
            --no-copy) copy=0 ;;
            *) die "setup: unknown option $arg" ;;
        esac
    done
    key=${key:-$JARVIS_KEY}
    if [ -z "$user" ]; then
        if [ -n "${SRC[JARVIS_USER]:-}" ] && [[ ${SRC[JARVIS_USER]} != local* ]]; then user=$JARVIS_USER
        elif [ -t 0 ]; then read -r -p "Your JARVIS username (the short Stevens AD name, e.g. jdoe for jdoe@stevens.edu): " user
        else die "setup needs a username: run it in a terminal (e.g.  ! $ME setup  inside Claude Code) or pass --user NAME"; fi
    fi
    [[ $user =~ ^[A-Za-z0-9._-]+$ ]] || die "'$user' does not look like a Stevens username"
    echo "setup: user=$user host=$JARVIS_HOST key=$key"

    # 1. ~/.jarvis.conf
    local conf=$HOME/.jarvis.conf tmp
    tmp=$(mktemp)
    { [ -f "$conf" ] && grep -v -E '^JARVIS_(USER|HOST|KEY)=' "$conf" || true
      printf 'JARVIS_USER=%s\nJARVIS_HOST=%s\nJARVIS_KEY=%s\n' "$user" "$JARVIS_HOST" "$key"; } > "$tmp"
    mv "$tmp" "$conf"; chmod 600 "$conf"
    echo "setup: wrote $conf"

    # 1b. the `jarvis` command on the PATH
    do_link || echo "setup: could not install the jarvis command; the script still works by path ($SELF)"

    # 2. reachability and whether a key already works (before touching ~/.ssh/config)
    JARVIS_USER=$user; TARGET="$user@$JARVIS_HOST"
    local probe rc=0
    probe=$(ssh -o ConnectTimeout=15 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR "$TARGET" true 2>&1) || rc=$?
    probe=$(grep -v -E '^\*\*' <<< "$probe" || true)
    if [ $rc -eq 0 ]; then
        echo "setup: key login already works as $TARGET. Nothing to install."
        write_alias "$user" "$key"
        KEY_OPT=""; [ -f "$key" ] && KEY_OPT="-i $key"; SSH_OPTS="-o ConnectTimeout=20 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR $KEY_OPT"
        do_check_remote; return 0
    fi
    case "$probe" in
        *"Could not resolve hostname"*|*"timed out"*)
            echo "setup: $JARVIS_HOST is not reachable: $probe"
            echo "       Off campus, connect the Stevens VPN first, then run  $ME setup  again."; exit 1 ;;
    esac

    # 4. key
    if [ ! -f "$key" ]; then
        echo "setup: generating an ed25519 key at $key (no passphrase, so that non-interactive logins work)"
        mkdir -p "$(dirname "$key")"; chmod 700 "$(dirname "$key")"
        ssh-keygen -q -t ed25519 -N "" -f "$key" -C "$user@jarvis (jarvis skill)"
    else
        echo "setup: using the existing key $key"
    fi
    write_alias "$user" "$key"

    # 5. install it: this is the one interactive step (Stevens password, then the OKTA prompt)
    if [ $copy -eq 0 ] || [ ! -t 0 ]; then
        echo
        echo "setup: the key must now be installed on the cluster, which needs your password and OKTA once."
        echo "       Run this yourself in a terminal (inside Claude Code: prefix it with '!'):"
        echo
        echo "       ssh-copy-id -i $key.pub -o PreferredAuthentications=password,keyboard-interactive $TARGET"
        echo
        echo "       then verify with:  $ME check"
        return 0
    fi
    echo "setup: installing the key with ssh-copy-id. Enter your Stevens password, then approve the OKTA prompt."
    if ! ssh-copy-id -i "$key.pub" -o PreferredAuthentications=password,keyboard-interactive "$TARGET"; then
        echo "setup: ssh-copy-id failed. Fallback (same prompts):"
        echo "       cat $key.pub | ssh $TARGET 'mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'"
        exit 1
    fi

    # 6. verify
    KEY_OPT="-i $key"; SSH_OPTS="-o ConnectTimeout=20 -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR $KEY_OPT"
    if diagnose_ssh; then echo "setup: done. From now on: ssh jarvis   (no password, no OKTA)"; do_check_remote
    else echo "setup: key login still fails; check that ~/.ssh on the cluster is mode 700 and authorized_keys 600"; exit 1; fi
}

# ---------------------------------------------------------------- check
do_check_remote() {
    rbash "$JARVIS_MODULES" <<'EOF'
mods=$1
echo "login node: $(hostname)   cluster time: $(date -Is)"
echo "user: $USER   groups: $(id -Gn | tr ' ' '\n' | grep -E '^(jarvis|hpc|xiss)' | tr '\n' ' ')"
case " $(id -Gn) " in *" jarvis-users-h100 "*) echo "GPU access: gpu-h100, gpu-h100sxm, gpu-h200 (group jarvis-users-h100) and gpu-l40s" ;;
    *) echo "GPU access: gpu-l40s only (not in jarvis-users-h100; request the H100 group by support ticket)" ;; esac
source /etc/profile.d/modules.sh 2>/dev/null || true
echo "CUDA modules: $(module -t avail 2>&1 | grep -E '^cuda[0-9.]+/toolkit' | tr '\n' ' ')"
for m in $mods; do module load "$m" 2>/dev/null && echo "module load $m: OK ($(command -v nvcc 2>/dev/null || echo 'nvcc not on PATH'))" || echo "module load $m: FAILED"; done
echo "fairshare: $(sshare -u "$USER" -U -n -o FairShare 2>/dev/null | tr -d ' ') (1.0 best; drops with use, 14-day half-life)"
echo "your queue: $(squeue -u "$USER" -h | wc -l | tr -d ' ') job(s)"
echo "home: $(df -h "$HOME" | awk 'NR==2{print $4" free of "$2" on "$1}')"
EOF
}
do_check() {
    banner
    echo "config: user=$JARVIS_USER (${SRC[JARVIS_USER]:-default}) host=$JARVIS_HOST dir=$JARVIS_DIR key=$JARVIS_KEY budget=${JARVIS_WAIT_BUDGET_H}h"
    diagnose_ssh || exit 1
    do_check_remote
}

do_conf() {
    banner
    for k in JARVIS_USER JARVIS_HOST JARVIS_DIR JARVIS_KEY JARVIS_WAIT_BUDGET_H JARVIS_MODULES JARVIS_BUILD JARVIS_PUSH JARVIS_EXCLUDES JARVIS_PULL; do
        printf '%-22s = %-45s  (%s)\n' "$k" "${!k}" "${SRC[$k]:-default}"
    done
    echo "repo root: $REPO_ROOT"
}

# ---------------------------------------------------------------- status / history / node
do_status() {
    banner
    rbash <<'EOF'
echo "--- your jobs now ($(date '+%F %T'))"
squeue -u "$USER" -o '%.10i %.16j %.22P %.8T %.10M %.10l %.20S %R'
echo; echo "--- last 24 h"
sacct -u "$USER" -S "$(date -d '1 day ago' +%F)" -X -o JobID,JobName%18,Partition%22,State%12,Submit,Start,Elapsed,NodeList%8 2>/dev/null
EOF
}

do_history() {
    banner
    local days=${1:-60}
    echo "--- jobs of $JARVIS_USER in the last $days days: wait = start - submit"
    rbash "$days" <<'EOF'
days=$1
printf '%-10s %-18s %-22s %-10s %-16s %-9s %-9s %-7s %-5s %-5s %s\n' JOBID NAME PARTITION STATE SUBMIT WAIT ELAPSED NODE CPUS GPUS LIMIT
sacct -u "$USER" -S "$(date -d "$days days ago" +%F)" -X -P -n -o JobID,JobName,Partition,State,Submit,Start,Elapsed,NodeList,ReqCPUS,ReqTRES,Timelimit |
while IFS='|' read -r id name part state submit start elapsed node cpus tres limit; do
    gpus=$(sed -n 's/.*gres\/gpu=\([0-9]*\).*/\1/p' <<< "$tres"); gpus=${gpus:-0}
    if [[ $start == 20* ]]; then w=$(( $(date -d "$start" +%s) - $(date -d "$submit" +%s) ))
        if [ $w -lt 3600 ]; then wait=$(printf '%dm' $((w/60))); elif [ $w -lt 172800 ]; then wait=$(printf '%dh%02dm' $((w/3600)) $(((w%3600)/60))); else wait=$(printf '%dd%02dh' $((w/86400)) $(((w%86400)/3600))); fi
    else wait="-"; fi
    printf '%-10s %-18.18s %-22.22s %-10.10s %-16.16s %-9s %-9s %-7s %-5s %-5s %s\n' "$id" "$name" "$part" "${state%% *}" "$submit" "$wait" "$elapsed" "$node" "$cpus" "$gpus" "$limit"
done
EOF
}

do_node() {
    banner
    local n=${1:?node name, e.g. g012}
    rbash "$n" <<'EOF'
n=$1
scontrol show node "$n" | grep -oE 'State=[^ ]+|CPUAlloc=[0-9]+|CPUTot=[0-9]+|RealMemory=[0-9]+|AllocMem=[0-9]+|FreeMem=[0-9]+|Gres=[^ ]+|Partitions=[^ ]+|Reason=.*' | tr '\n' ' '; echo
echo "--- running on $n (END = start + limit, an upper bound)"
squeue -w "$n" -t R -o '%.10i %.9u %.5C %.14b %.8m %.10M %.10l %.20e %j'
echo "--- gpus in use: $(squeue -w "$n" -t R -h -o %b | awk '{split($1,a,":"); s+=a[length(a)]} END{print s+0}') of $(scontrol show node "$n" | grep -oE 'Gres=gpu:[a-z0-9]+:[0-9]+' | awk -F: '{print $NF}')"
EOF
}

# ---------------------------------------------------------------- queue
do_queue() {
    banner
    local parts=${1:-$GPU_PARTITIONS}
    parts=${parts//,/ }
    rbash "$parts" <<'EOF'
parts=$1
echo "cluster time $(date -Is)   (START/END columns are the scheduler's upper bounds)"
for p in $parts; do
    r=$(squeue -p "$p" -t R -h | wc -l | tr -d ' '); pd=$(squeue -p "$p" -t PD -h | wc -l | tr -d ' ')
    reasons=$(squeue -p "$p" -t PD -h -o %r | sed 's/^uid .*not in group.*/NoAccess/; s/,.*//' | sort | uniq -c | sort -rn | awk '{printf "%s %s; ", $1, $2}')
    echo; echo "=== $p   running=$r pending=$pd   limit $(scontrol show partition "$p" | grep -oE 'MaxTime=[^ ]+' | cut -d= -f2)   pending reasons: ${reasons:-none}"
    echo "    node     state      cores(alloc/idle/total)  gpus(used/total)  free_mem_GB  reason"
    sinfo -N -h -p "$p" -o '%N %T %C %G %e %E' | sort -u | while read -r node state cpus gres freemem reason; do
        tot=$(awk -F: '{print $NF}' <<< "$gres"); used=$(squeue -w "$node" -t R -h -o %b | awk '{split($1,a,":"); s+=a[length(a)]} END{print s+0}')
        IFS=/ read -r a i o t <<< "$cpus"
        [ "$freemem" = "N/A" ] && fm="-" || fm=$((freemem/1024))
        printf '    %-8s %-10s %3s/%3s/%3s                 %s/%s               %-6s      %s\n' "$node" "$state" "$a" "$i" "$t" "$used" "$tot" "$fm" "$reason"
    done
    echo "    soonest ends of running jobs (when a GPU may free):"
    squeue -p "$p" -t R -h -o '%e %N %b %C %l %u' | sort | head -4 | awk '{printf "      %s  %s  %s  %s cores  limit %s  (%s)\n", $1, $2, $3, $4, $5, $6}'
    est=$(squeue -p "$p" -t PD -h -o '%S %i %C %b %l' | grep -v '^N/A' | sort | head -3)
    [ -n "$est" ] && { echo "    pending jobs already given a start estimate:"; awk '{printf "      %s  job %s  %s cores  %s  limit %s\n", $1, $2, $3, $4, $5}' <<< "$est"; }
done
echo
echo "compute-short (CPU only, priority 500): running=$(squeue -p compute-short -t R -h | wc -l | tr -d ' ') pending=$(squeue -p compute-short -t PD -h | wc -l | tr -d ' ')"
EOF
}

# ---------------------------------------------------------------- why
do_why() {
    banner
    local id=${1:?job id}
    local budget_s=$(( ${JARVIS_WAIT_BUDGET_H%.*} * 3600 ))
    rbash "$id" "$budget_s" <<'EOF'
id=$1; budget=$2
line=$(squeue -j "$id" -h -o '%T|%r|%S|%P|%l|%C|%b|%m|%Q|%V|%N|%u' 2>/dev/null) || true
if [ -z "$line" ]; then
    echo "job $id is not in the queue. Accounting:"; sacct -j "$id" -X -o JobID,JobName%18,Partition%22,State%12,Submit,Start,End,Elapsed,NodeList%8,ExitCode; exit 0
fi
IFS='|' read -r state reason start parts limit cpus gres mem prio submit node user <<< "$line"
echo "job $id ($user): state=$state reason=$reason partition=$parts"
echo "request: cpus=$cpus gres=${gres:-none} mem=$mem limit=$limit submitted=$submit"
now=$(date +%s)
if [ "$state" = RUNNING ]; then echo "running on $node"; exit 0; fi
echo "--- priority factors (weights: fairshare 100000, partition 10000, age 1000, qos 1000, size 1000)"
sprio -j "$id" -l 2>/dev/null | head -2
for p in ${parts//,/ }; do
    ahead=$(squeue -p "$p" -t PD -h -o '%Q %r' | awk -v q="$prio" '$1>q && $2!~/Dependency|JobHeldUser|not in group/ {n++} END{print n+0}')
    total=$(squeue -p "$p" -t PD -h | wc -l | tr -d ' ')
    echo "rank on $p: $ahead competing pending job(s) rank ahead of yours (of $total pending; Dependency/held/no-access jobs excluded)"
done
if [[ $start == 20* ]]; then
    es=$(date -d "$start" +%s); w=$((es-now)); [ $w -lt 0 ] && w=0
    printf 'estimated start: %s   wait: ' "$start"
    if [ $w -lt 3600 ]; then printf '%dm' $((w/60)); elif [ $w -lt 172800 ]; then printf '%dh %02dm' $((w/3600)) $(((w%3600)/60)); else printf '%dd %02dh' $((w/86400)) $(((w%86400)/3600)); fi
    echo "   (upper bound: assumes every running job uses its full limit)"
    if [ $w -le "$budget" ]; then echo "verdict: within the wait budget of $((budget/3600)) h. Leave it."
    else echo "verdict: OVER the wait budget of $((budget/3600)) h. Re-check in a few hours; if it has not improved, shop:"
         echo "   jarvis.sh shop <the script>        (dry runs of the alternatives)"
         echo "   then, on the user's word, widen the pending job without losing its place:"
         echo "   scontrol update JobId=$id Partition=gpu-h100sxm,gpu-h100"
         echo "   or shorten/shrink it:  scontrol update JobId=$id TimeLimit=<less>  NumCPUs=<fewer>  MinMemoryNode=<less>"; fi
else
    echo "estimated start: N/A (the backfill pass has not reached this job yet). Ask again in a few minutes; if still N/A after an hour, shop."
fi
case "$reason" in *ReqNodeNotAvail*) echo "note: a requested node is unavailable (draining?); a partition list routes around it" ;;
    *"not in group"*) echo "note: you lack access to this partition; the job will never start. scancel $id and use a partition you have" ;; esac
EOF
}

# ---------------------------------------------------------------- estimate / shop
parse_directive() {   # $1 file (local), $2 option name -> value or ""
    grep -E "^#SBATCH[[:space:]]+(--$2(=|[[:space:]]+))" "$1" 2>/dev/null | tail -1 | sed -E "s/^#SBATCH[[:space:]]+--$2(=|[[:space:]]+)//; s/[[:space:]]+#.*//; s/[[:space:]]+$//"
}
remote_script_path() {  # scripts are run from JARVIS_DIR on the cluster; accept a local path too
    local s=$1
    case "$s" in /*) echo "$s" ;; *) echo "$JARVIS_DIR/$s" ;; esac
}
testonly_remote() {    # $1 remote script, $2 variants (lines: label|opts|flag|tier) -> NOW/ROW/ERR lines
    # the variant list travels base64-encoded: ssh joins its arguments into one command line, so a
    # multi-line argument would be split at the newlines; '|' separates fields because `read` with a
    # whitespace IFS collapses consecutive tabs and would shift an empty opts field
    local b64; b64=$(printf '%s' "$2" | base64 | tr -d '\n')
    rbash "$1" "$b64" <<'EOF'
script=${1/#\~/$HOME}; variants=$(printf '%s' "$2" | base64 -d)
[ -f "$script" ] || { echo "ERR|-|-|script not found on the cluster: $script (push it first)"; exit 0; }
echo "NOW|$(date +%s)|$(date -Is)"
tmp=$(mktemp); sed -E '/^#SBATCH[[:space:]]+(--gres|--partition|-p[[:space:]])/d' "$script" > "$tmp"
while IFS='|' read -r label opts flag tier; do
    [ -z "$label" ] && continue
    f=$script; [ "$flag" = nogpu ] && f=$tmp
    [ "$opts" = "-" ] && opts=""
    out=$(sbatch --test-only $opts "$f" 2>&1 | tr '\n' ' ' | sed 's/  */ /g')
    ts=$(sed -n 's/.*to start at \([0-9T:-]*\).*/\1/p' <<< "$out")
    if [ -n "$ts" ]; then
        printf 'ROW|%s|%s|%s|%s|%s|%s|%s\n' "$tier" "$label" "${opts:--}" "$(date -d "$ts" +%s)" "$ts" "$(sed -n 's/.*on nodes \([^ ]*\).*/\1/p' <<< "$out")" "$(sed -n 's/.*in partition \([^ ]*\).*/\1/p' <<< "$out")"
    else
        printf 'ERR|%s|%s|%s\n' "$label" "${opts:--}" "$(sed 's/^sbatch: //; s/allocation failure: //' <<< "$out")"
    fi
done <<< "$variants"
rm -f "$tmp"
EOF
}

do_estimate() {
    banner
    local script=${1:?job script path (relative to $JARVIS_DIR on the cluster)}; shift
    local opts="$*" rs out
    rs=$(remote_script_path "$script")
    echo "estimate: sbatch --test-only $opts $rs   (nothing is submitted)"
    out=$(testonly_remote "$rs" "$(printf 'as given|%s|-|0' "${opts:--}")")
    render_rows "$out" "$script"
}

build_variants() {   # $1 local script path (may not exist) -> variant lines on stdout
    local f=$1 part time cpus gres mem minutes half quarter p
    if [ -f "$f" ]; then
        part=$(parse_directive "$f" partition); time=$(parse_directive "$f" time); cpus=$(parse_directive "$f" cpus-per-task)
        gres=$(parse_directive "$f" gres); mem=$(parse_directive "$f" mem)
    fi
    echo "script requests: partition=${part:-default} time=${time:-default} cpus=${cpus:-1} gres=${gres:-none} mem=${mem:-default}" >&2
    printf 'as-is|-|-|0\n'
    # tier 1: partitions, each alone (a list reports only its first member in --test-only)
    for p in $GPU_PARTITIONS; do
        [ -n "$gres" ] || continue
        [ "$p" = "gpu-h100" ] && [[ $gres == *:4* || $gres == *gpu:3* ]] && continue   # 2 GPUs per node there
        printf 'partition %s|--partition=%s|-|1\n' "$p" "$p"
    done
    # tier 2: time
    if [ -n "$time" ]; then
        minutes=$(to_minutes "$time"); half=$(( minutes / 2 )); quarter=$(( minutes / 4 ))
        [ $half -ge 5 ] && printf 'time halved (%s)|--time=%s|-|2\n' "$(from_minutes $half)" "$(from_minutes $half)"
        [ $quarter -ge 5 ] && printf 'time quartered (%s)|--time=%s|-|2\n' "$(from_minutes $quarter)" "$(from_minutes $quarter)"
        [ $minutes -ge 60 ] && printf 'flexible: --time-min=%s|--time-min=%s|-|2\n' "$(from_minutes $((minutes/4 > 10 ? minutes/4 : 10)))" "$(from_minutes $((minutes/4 > 10 ? minutes/4 : 10)))"
    fi
    # tier 3: memory
    if [[ ${mem:-} =~ ^([0-9]+)G$ ]] && [ "${BASH_REMATCH[1]}" -gt 16 ]; then printf 'memory halved (%dG)|--mem=%dG|-|3\n' $((BASH_REMATCH[1]/2)) $((BASH_REMATCH[1]/2)); fi
    # tier 4: GPUs
    if [[ ${gres:-} =~ gpu(:[a-z0-9]+)?:([2-9]) ]]; then printf 'one GPU instead of %s|--gres=gpu:1|-|4\n' "${BASH_REMATCH[2]}"; fi
    # tier 5: cores
    if [ "${cpus:-1}" -gt 16 ]; then printf '16 cores (placement not guaranteed)|--cpus-per-task=16|-|5\n'; fi
    if [ "${cpus:-1}" -gt 4 ];  then printf '4 cores (placement not guaranteed)|--cpus-per-task=4|-|5\n'; fi
    # tier 6: no GPU (CPU-only phases)
    if [ -n "$gres" ]; then
        printf 'no GPU, compute-short (CPU phases only)|--partition=compute-short|nogpu|6\n'
        [ -n "$part" ] && printf 'no GPU, same node type %s|--partition=%s|nogpu|6\n' "${part%%,*}" "${part%%,*}"
    fi
    # tier 7: combinations
    if [ -n "$gres" ] && [ -n "$time" ] && [ "${cpus:-1}" -gt 16 ]; then
        printf 'gpu-h100 + 16 cores + half time|--partition=gpu-h100 --cpus-per-task=16 --time=%s|-|7\n' "$(from_minutes $(( $(to_minutes "$time") / 2 > 5 ? $(to_minutes "$time") / 2 : 5 )))"
    fi
}

render_rows() {   # $1 remote output, $2 script name
    local out=$1 script=$2 now nowiso budget_s rows errs
    budget_s=$(( ${JARVIS_WAIT_BUDGET_H%.*} * 3600 ))
    now=$(awk -F'|' '$1=="NOW"{print $2}' <<< "$out"); nowiso=$(awk -F'|' '$1=="NOW"{print $3}' <<< "$out")
    [ -z "$now" ] && { echo "$out"; return 1; }
    echo "cluster time $nowiso   wait budget ${JARVIS_WAIT_BUDGET_H} h   script $script"
    printf '%-3s %-42s %-20s %-10s %-6s %-12s %s\n' "" VARIANT PREDICTED_START WAIT NODE PARTITION OPTIONS
    rows=$(awk -F'|' '$1=="ROW"' <<< "$out" | sort -t'|' -k5,5n -k2,2n)
    while IFS='|' read -r _ tier label opts ep ts node part; do
        [ -z "$label" ] && continue
        w=$((ep-now)); [ $w -lt 0 ] && w=0
        mark=" "; [ $w -le $budget_s ] && mark="✓"
        printf '%-3s %-42.42s %-20s %-10s %-6s %-12s %s\n' "$mark" "$label" "$ts" "$(fmt_dur $w)" "$node" "$part" "$opts"
    done <<< "$rows"
    errs=$(awk -F'|' '$1=="ERR"{printf "    %s: %s\n", $2, $4}' <<< "$out")
    [ -n "$errs" ] && { echo "not schedulable as asked:"; echo "$errs"; }
    echo "✓ = predicted start within the budget. Predictions are upper bounds (running jobs rarely use their full limit)."
}

do_shop() {
    banner
    local script=${1:?job script path}; shift
    while [ $# -gt 0 ]; do case "$1" in --budget) JARVIS_WAIT_BUDGET_H=$2; shift 2 ;; --budget=*) JARVIS_WAIT_BUDGET_H=${1#*=}; shift ;; *) die "shop: unknown option $1" ;; esac; done
    local local_f="$REPO_ROOT/$script"; [ -f "$script" ] && local_f=$script
    local variants rs out
    variants=$(build_variants "$local_f")
    rs=$(remote_script_path "$script")
    echo "shop: $(grep -c . <<< "$variants") dry runs of $rs (sbatch --test-only; nothing is submitted)"
    out=$(testonly_remote "$rs" "$variants")
    render_rows "$out" "$script"
    cat <<EOF

how to read it: tiers are ordered by how little they change the measurement:
  partition list (label the GPU) < shorter/flexible time, less memory (change nothing measured)
  < fewer GPUs (defers work) < fewer cores (GPU-local placement no longer guaranteed; bind and label)
  < no GPU (CPU phases on a shared node). A --partition list's real start is the earliest of its
  members' rows. To act:  jarvis submit SCRIPT <chosen options>   or, for a job already pending,
  jarvis modify <id> Partition=...  TimeLimit=...  NumCPUs=...
EOF
}

# ---------------------------------------------------------------- act on the queue
do_submit() {
    banner
    local script=${1:?job script path (relative to $JARVIS_DIR on the cluster)}; shift
    local opts="$*" rs out local_f outdir
    rs=$(remote_script_path "$script")
    local_f="$REPO_ROOT/$script"; [ -f "$script" ] && local_f=$script
    # SLURM does not create --output/--error directories; a missing one kills the job at start
    outdir=""
    if [ -f "$local_f" ]; then
        local o e
        o=$(parse_directive "$local_f" output); e=$(parse_directive "$local_f" error)
        for f in "$o" "$e"; do [ -n "$f" ] && case "$f" in */*) outdir="$outdir $(dirname "$f")" ;; esac; done
    fi
    echo "submit: sbatch $opts $rs"
    # multi-word or EMPTY fields travel base64-encoded behind a marker (b64): with no options,
    # a plain empty argument used to vanish in ssh's join and sbatch received the log folder as the script
    out=$(rbash "$rs" "$(b64 "$opts")" "$(b64 "$outdir")" <<'EOF'
script=${1/#\~/$HOME}; opts=$(printf '%s' "$2" | base64 -d); opts=${opts#x}; dirs=$(printf '%s' "$3" | base64 -d); dirs=${dirs#x}
[ -f "$script" ] || { echo "ERR script not found on the cluster: $script (push it first)"; exit 1; }
cd "$(dirname "$script")"
for d in $dirs; do mkdir -p "$d"; done
sbatch --test-only $opts "$script" 2>&1 | sed 's/^/  dry run: /'
sbatch $opts "$script" 2>&1
EOF
) || { echo "$out"; echo "submit: FAILED"; exit 1; }
    echo "$out"
    local id; id=$(sed -n 's/^Submitted batch job \([0-9]*\).*/\1/p' <<< "$out")
    [ -n "$id" ] || { echo "submit: FAILED (no job id in the output above)"; exit 1; }
    echo "submit: job $id is in the queue.  jarvis why $id  explains it;  jarvis cancel $id  withdraws it."
}
do_cancel() {
    banner
    [ $# -gt 0 ] || die "cancel: give one or more job ids"
    local id; for id in "$@"; do [[ "$id" =~ ^[0-9]+(_[0-9]+)?$ ]] || die "cancel: '$id' is not a job id"; done
    echo "cancel: scancel $*"
    rssh "squeue -h -j $(IFS=,; echo "$*") -o '  %i %T %j %P %r' 2>/dev/null; scancel $* && echo 'cancel: done'" \
        || { echo "cancel: FAILED"; exit 1; }
}
do_modify() {
    banner
    local id=${1:?job id}; shift
    [[ "$id" =~ ^[0-9]+(_[0-9]+)?$ ]] || die "modify: '$id' is not a job id"
    [ $# -gt 0 ] || die "modify: give KEY=VALUE pairs, e.g. Partition=gpu-h100sxm,gpu-h100 TimeLimit=02:00:00"
    local kv; for kv in "$@"; do [[ "$kv" == *=* ]] || die "modify: '$kv' is not KEY=VALUE"; done
    echo "modify: scontrol update JobId=$id $*"
    rssh "scontrol update JobId=$id $* && echo 'modify: done' && scontrol show job $id | grep -E -o '(JobState|Partition|TimeLimit|NumCPUs|MinMemoryNode|Deadline|StartTime|Reason)=[^ ]*' | sed 's/^/  /'" \
        || { echo "modify: FAILED (only a pending job can be widened; TimeLimit, NumCPUs and memory can only decrease)"; exit 1; }
}

# ---------------------------------------------------------------- sync
do_push() {
    banner
    local ex=() e
    for e in $JARVIS_EXCLUDES; do ex+=(--exclude "$e"); done
    echo "push: $REPO_ROOT/{$JARVIS_PUSH} -> $TARGET:$JARVIS_DIR"
    rssh "mkdir -p $JARVIS_DIR"
    ( cd "$REPO_ROOT" && rsync -az -R "${ex[@]}" -e "ssh $SSH_OPTS" $JARVIS_PUSH "$TARGET:$JARVIS_DIR/" )
    echo "push: done"
}
do_build() {
    banner
    local out warnings
    out=$(mktemp)
    echo "build: $TARGET:$JARVIS_DIR   module load $JARVIS_MODULES && $JARVIS_BUILD"
    if ! rssh "cd $JARVIS_DIR && source /etc/profile.d/modules.sh 2>/dev/null; module load $JARVIS_MODULES && $JARVIS_BUILD" >"$out" 2>&1; then
        cat "$out"; rm -f "$out"; echo "build: FAILED"; exit 1
    fi
    cat "$out"
    warnings=$(grep -v 'post-quantum' "$out" | grep -c -i 'warning' || true)
    rm -f "$out"
    echo "build: warnings=$warnings"
}
do_pull() {
    banner
    local d
    for d in $JARVIS_PULL; do
        mkdir -p "$REPO_ROOT/$d"
        echo "pull: $TARGET:$JARVIS_DIR/$d/ -> $d/  (new files only; nothing local is overwritten)"
        rsync -az --ignore-existing -e "ssh $SSH_OPTS" "$TARGET:$JARVIS_DIR/$d/" "$REPO_ROOT/$d/" 2> >(grep -v -E '^\*\*|No such file' >&2) || true
    done
    ( cd "$REPO_ROOT" && git status --short -- $JARVIS_PULL 2>/dev/null | sed 's/^/  /' ) || true
    echo "pull: done"
}
do_ssh() {
    if [ $# -eq 0 ]; then exec ssh $KEY_OPT -o LogLevel=ERROR "$TARGET"; else rssh "$@"; fi
}

# ---------------------------------------------------------------- the `jarvis` command
shell_rc() {   # the file a new interactive shell of the user's $SHELL reads
    case "${SHELL:-}" in
        */zsh)  echo "$HOME/.zshrc" ;;
        */bash) if [ "$(uname)" = Darwin ] || [ -f "$HOME/.bash_profile" ]; then echo "$HOME/.bash_profile"; else echo "$HOME/.bashrc"; fi ;;
        *)      echo "" ;;
    esac
}
do_link() {   # a symlink named jarvis in a directory on the PATH -> this script
    local target="$HERE/jarvis.sh" dir="" d link rc
    while [ $# -gt 0 ]; do case "$1" in --dir) dir=$2; shift 2 ;; --dir=*) dir=${1#*=}; shift ;; *) die "link: unknown option $1" ;; esac; done
    if [ -z "$dir" ]; then
        # a writable directory already on the PATH, the user's own first
        for d in "$HOME/.local/bin" "$HOME/bin" /opt/homebrew/bin /usr/local/bin; do
            case ":$PATH:" in *":$d:"*) if [ -d "$d" ] && [ -w "$d" ]; then dir=$d; break; fi ;; esac
        done
    fi
    if [ -z "$dir" ]; then
        dir=$HOME/.local/bin; mkdir -p "$dir"
        rc=$(shell_rc)
        if [ -n "$rc" ]; then
            if ! grep -qs '\.local/bin' "$rc"; then
                printf '\n# jarvis (Stevens JARVIS skill): the command lives in ~/.local/bin\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$rc"
                echo "link: added ~/.local/bin to the PATH in $rc"
            fi
            echo "link: ~/.local/bin is not on this shell's PATH yet: open a new terminal, or run   source $rc"
        else
            echo "link: add $dir to your PATH (shell ${SHELL:-unknown}): e.g.  export PATH=\"$dir:\$PATH\""
        fi
    fi
    link=$dir/jarvis
    if [ -e "$link" ] && [ ! -L "$link" ]; then die "link: $link exists and is not a symlink; remove it or pass --dir DIR"; fi
    mkdir -p "$dir"
    ln -sfn "$target" "$link" || die "link: cannot write $link"
    echo "link: $link -> $target"
    if [ "$(command -v jarvis 2>/dev/null)" = "$link" ]; then echo "link: 'jarvis <command>' works from any directory"
    elif command -v jarvis >/dev/null 2>&1; then echo "link: note: another 'jarvis' ($(command -v jarvis)) comes first on the PATH"; fi
}
do_unlink() {
    local l; l=$(command -v jarvis 2>/dev/null || true)
    [ -n "$l" ] || l=$HOME/.local/bin/jarvis
    if [ -L "$l" ]; then rm -f "$l"; echo "unlink: removed $l"; else echo "unlink: no jarvis symlink found (looked at ${l})"; fi
}

# ---------------------------------------------------------------- update
SKILL_DIR=$(cd "$HERE/.." && pwd -P)
do_update() {
    banner
    local check=0; [ "${1:-}" = "--check" ] && check=1
    if [ "$(git -C "$SKILL_DIR" rev-parse --show-toplevel 2>/dev/null)" != "$SKILL_DIR" ]; then
        if git -C "$SKILL_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
            echo "update: $SKILL_DIR is part of a larger repository, not its own clone; update it with that repository."
        else
            echo "update: $SKILL_DIR is not a git clone. Reinstall with:"
            echo "        git clone https://github.com/tirandagan/stevens-jarvis.git $SKILL_DIR"
        fi
        return 1
    fi
    local local_head remote_head behind ahead
    if ! git -C "$SKILL_DIR" fetch --quiet origin 2>/dev/null; then echo "update: cannot reach the repository (offline?). Installed: $(git -C "$SKILL_DIR" log -1 --format='%h %ad %s' --date=short)"; return 1; fi
    local_head=$(git -C "$SKILL_DIR" rev-parse --short HEAD); remote_head=$(git -C "$SKILL_DIR" rev-parse --short origin/HEAD 2>/dev/null || git -C "$SKILL_DIR" rev-parse --short origin/main)
    behind=$(git -C "$SKILL_DIR" rev-list --count HEAD..origin/main 2>/dev/null || echo 0)
    ahead=$(git -C "$SKILL_DIR" rev-list --count origin/main..HEAD 2>/dev/null || echo 0)
    echo "update: installed $local_head, repository $remote_head, behind by $behind commit(s)$([ "$ahead" -gt 0 ] && echo ", with $ahead local commit(s)")"
    if [ "$behind" -eq 0 ]; then echo "update: up to date"; return 0; fi
    echo "update: new in the repository:"; git -C "$SKILL_DIR" log --format='  %h %ad %s' --date=short HEAD..origin/main
    [ $check -eq 1 ] && { echo "update: run  jarvis.sh update  to apply"; return 0; }
    if [ -n "$(git -C "$SKILL_DIR" status --porcelain)" ]; then echo "update: local changes in $SKILL_DIR; commit or stash them first (git -C $SKILL_DIR status)"; return 1; fi
    git -C "$SKILL_DIR" pull --ff-only --quiet origin main && echo "update: now at $(git -C "$SKILL_DIR" rev-parse --short HEAD). A new Claude Code session picks up a changed SKILL.md."
}

# ---------------------------------------------------------------- dispatch
cmd=${1:-}; shift || true
case "$cmd" in
    setup)    do_setup "$@" ;;
    check)    do_check ;;
    conf)     do_conf ;;
    status)   do_status ;;
    history)  do_history "$@" ;;
    node)     do_node "$@" ;;
    queue)    do_queue "$@" ;;
    why)      do_why "$@" ;;
    estimate) do_estimate "$@" ;;
    shop)     do_shop "$@" ;;
    submit)   do_submit "$@" ;;
    cancel)   do_cancel "$@" ;;
    modify)   do_modify "$@" ;;
    push)     do_push ;;
    build)    do_build ;;
    pull)     do_pull ;;
    all)      do_push; do_build ;;
    ssh)      do_ssh "$@" ;;
    banner)   banner ;;
    update)   do_update "$@" ;;
    link)     do_link "$@" ;;
    unlink)   do_unlink ;;
    version)  echo "jarvis $VERSION ($(git -C "$SKILL_DIR" rev-parse --short HEAD 2>/dev/null || echo 'not a git clone'))" ;;
    *)        usage ;;
esac
