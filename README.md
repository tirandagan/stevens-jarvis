# Jarvis Skill

A [Claude Code](https://claude.com/claude-code) skill for **JARVIS**, Stevens Institute of
Technology's SLURM GPU cluster. It teaches Claude the cluster, dry-runs your job before you submit,
and when the job will not start within your wait budget it shops the alternatives (other partitions,
smaller or shorter requests, a no-GPU fallback, changing the pending job in place) and tells you
what each one costs. Then it submits the one you pick, explains the job while it waits, widens or
shrinks it in place, or cancels it, each on your say-so and with the exact SLURM command echoed.
Everything in it was measured on the real cluster.

https://github.com/user-attachments/assets/198c9c43-9e68-4ffa-a6c3-21fcbde62de6

## Install

Paste this into Claude Code (or any coding agent that can run `git`):

> Install the Claude Code skill from https://github.com/tirandagan/stevens-jarvis into this
> project and set it up for me. Follow the "Instructions for the installing agent" section of its
> docs/guide.md.

Or by hand, inside a project (use `~/.claude/skills/jarvis` for every project on the machine):

```bash
git clone https://github.com/tirandagan/stevens-jarvis.git .claude/skills/jarvis
.claude/skills/jarvis/scripts/jarvis.sh setup     # username, SSH key, and the `jarvis` command on your PATH
jarvis check                                       # VPN, login, your GPU groups, CUDA modules, fairshare
```

`setup` asks for your Stevens password and an OKTA approval once; after that `ssh jarvis` and every
`jarvis` command work without either. Off campus, connect the Stevens VPN first.

## Then

- Talk to Claude about JARVIS, SLURM, a pending job or the H100 partitions and the skill loads itself.
- `jarvis estimate jobs/x.sbatch` predicts the wait; `jarvis shop jobs/x.sbatch` tables the alternatives;
  `jarvis submit jobs/x.sbatch` submits; `jarvis why <jobid>` explains a pending job;
  `jarvis modify <jobid> Partition=gpu-h100sxm,gpu-h100` widens it without losing its place;
  `jarvis cancel <jobid>` withdraws it; `jarvis update` keeps the skill current.
- The full guide, with the agent install steps, project configuration (`.jarvis.conf`), example
  prompts and every command: **[docs/guide.md](docs/guide.md)**.

Not affiliated with Stevens IT. Facts in the references carry the date they were verified.

## License

MIT. See `LICENSE`.
