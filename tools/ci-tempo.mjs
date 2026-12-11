#!/usr/bin/env node
// How long a repository's CI takes, job by job, and on which machine: the baseline to compare before and
// after a change to the CI (moving it to the runner on your PC, the scope job, fewer shards).
//
// Usage (from a copy of the kit, with `gh` logged in):
//   node tools/ci-tempo.mjs <owner>/<repo> [--workflow ci.yml] [--runs 10] [--branch <name>] [--json]
//
// For each of the last finished runs of the workflow it prints:
//   wall     from the run's start to its last job's end (what a PR waits for)
//   machine  minutes of work summed over the jobs; on GitHub's machines that is what the minutes bill
//            counts (each job rounded up to the minute), on your PC it is how long the PC was busy
//   queue    the longest wait of a job for a free machine (runners all busy, or the PC off)
//   where    PC (a runner of your own, runner/) or GitHub (ubuntu-latest), or both
// then the median of each, overall and per job. Skipped jobs (the scope job said no) do not count.
import { execFileSync } from 'node:child_process'
import { pathToFileURL } from 'node:url'

const secondsBetween = (from, to) => (Date.parse(to) - Date.parse(from)) / 1000

/** PC for a runner of your own, GitHub for a GitHub-hosted machine. */
export function machineOf(job) {
  if ((job.labels || []).includes('self-hosted')) return 'PC'
  return /^GitHub Actions\b/.test(job.runner_name || '') ? 'GitHub' : 'PC'
}

/** One run and its jobs (as the REST API returns them) → its timings; null when no job ran. */
export function summarizeRun(run, jobs) {
  const ran = jobs.filter((job) => job.started_at && job.completed_at && job.conclusion !== 'skipped')
  if (ran.length === 0) return null
  const start = run.run_started_at || run.created_at
  const end = ran.map((job) => job.completed_at).sort().at(-1)
  const perJob = ran.map((job) => ({
    name: job.name,
    seconds: secondsBetween(job.started_at, job.completed_at),
    queue: Math.max(0, secondsBetween(job.created_at || job.started_at, job.started_at)),
    machine: machineOf(job),
    conclusion: job.conclusion,
  }))
  const machines = [...new Set(perJob.map((job) => job.machine))].sort()
  return {
    id: run.id,
    date: start.slice(0, 10),
    branch: run.head_branch,
    conclusion: run.conclusion,
    attempt: run.run_attempt || 1,
    wall: secondsBetween(start, end),
    machine: perJob.reduce((sum, job) => sum + job.seconds, 0),
    billed: perJob.reduce((sum, job) => sum + Math.ceil(job.seconds / 60), 0),
    queue: Math.max(...perJob.map((job) => job.queue)),
    where: machines.join('+'),
    skipped: jobs.length - ran.length,
    jobs: perJob,
  }
}

export function median(values) {
  if (values.length === 0) return 0
  const sorted = [...values].sort((a, b) => a - b)
  const mid = Math.floor(sorted.length / 2)
  return sorted.length % 2 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

/** Medians over the runs, overall and per job name (shards keep their own names: "e2e (1/7)"). */
export function summarize(runs) {
  const byJob = new Map()
  for (const run of runs) {
    for (const job of run.jobs) {
      if (!byJob.has(job.name)) byJob.set(job.name, [])
      byJob.get(job.name).push(job.seconds)
    }
  }
  return {
    runs: runs.length,
    wall: median(runs.map((run) => run.wall)),
    machine: median(runs.map((run) => run.machine)),
    billed: median(runs.map((run) => run.billed)),
    queue: median(runs.map((run) => run.queue)),
    jobs: [...byJob]
      .map(([name, seconds]) => ({ name, runs: seconds.length, median: median(seconds), max: Math.max(...seconds) }))
      .sort((a, b) => b.median - a.median),
  }
}

/** 754 → "12m34s"; under a minute, "41s". */
export function duration(seconds) {
  const s = Math.round(seconds)
  return s < 60 ? `${s}s` : `${Math.floor(s / 60)}m${String(s % 60).padStart(2, '0')}s`
}

export function report(repo, workflow, runs) {
  const lines = [`${repo} · ${workflow} · last ${runs.length} finished runs that ran a job`, '']
  lines.push('date        run          branch                          result     wall    machine  queue   where  skipped')
  for (const run of runs) {
    lines.push(
      [
        run.date.padEnd(11),
        String(run.id).padEnd(12),
        String(run.branch).slice(0, 31).padEnd(31),
        String(run.conclusion).padEnd(10),
        duration(run.wall).padEnd(7),
        duration(run.machine).padEnd(8),
        duration(run.queue).padEnd(7),
        run.where.padEnd(6),
        String(run.skipped),
      ].join(' '),
    )
  }
  const total = summarize(runs)
  lines.push('', `median: wall ${duration(total.wall)} · machine ${duration(total.machine)} (${total.billed} billed min on GitHub's machines) · queue ${duration(total.queue)}`, '')
  lines.push('job                                         runs  median   max')
  for (const job of total.jobs) {
    lines.push(`${job.name.slice(0, 43).padEnd(43)} ${String(job.runs).padStart(4)}  ${duration(job.median).padEnd(8)} ${duration(job.max)}`)
  }
  return lines.join('\n')
}

function gh(path) {
  const out = execFileSync('gh', ['api', '-H', 'Accept: application/vnd.github+json', path], {
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
  })
  return JSON.parse(out)
}

function parseArgs(argv) {
  const args = { workflow: 'ci.yml', runs: 10, branch: '', json: false, repo: '' }
  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i]
    if (arg === '--json') args.json = true
    else if (arg === '--workflow') args.workflow = argv[++i]
    else if (arg === '--runs') args.runs = Number(argv[++i])
    else if (arg === '--branch') args.branch = argv[++i]
    else if (!arg.startsWith('--') && !args.repo) args.repo = arg
    else throw new Error(`unknown argument: ${arg}`)
  }
  if (!/^[\w.-]+\/[\w.-]+$/.test(args.repo)) throw new Error('usage: node tools/ci-tempo.mjs <owner>/<repo> [--workflow ci.yml] [--runs 10] [--branch <name>] [--json]')
  if (!Number.isInteger(args.runs) || args.runs < 1 || args.runs > 100) throw new Error('--runs: a whole number from 1 to 100')
  return args
}

function main() {
  const args = parseArgs(process.argv.slice(2))
  const query = new URLSearchParams({ status: 'completed', per_page: '100' })
  if (args.branch) query.set('branch', args.branch)
  const listed = gh(`repos/${args.repo}/actions/workflows/${encodeURIComponent(args.workflow)}/runs?${query}`)
  const runs = []
  for (const run of listed.workflow_runs) {
    if (run.conclusion === 'cancelled' || run.conclusion === 'skipped') continue
    const { jobs } = gh(`repos/${args.repo}/actions/runs/${run.id}/attempts/${run.run_attempt || 1}/jobs?per_page=100`)
    const summary = summarizeRun(run, jobs)
    if (summary) runs.push(summary)
    if (runs.length === args.runs) break
  }
  if (args.json) console.log(JSON.stringify({ repo: args.repo, workflow: args.workflow, runs, summary: summarize(runs) }, null, 2))
  else console.log(report(args.repo, args.workflow, runs))
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    main()
  } catch (error) {
    console.error(`ci-tempo: ${error.message}`)
    process.exit(1)
  }
}
