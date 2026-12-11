// scope.mjs (the CI scope job) and tools/ci-tempo.mjs (CI timings): node --test test/
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { checkExamples, loadRules, scope } from '../scope.mjs'
import { duration, machineOf, median, summarize, summarizeRun } from '../tools/ci-tempo.mjs'

const kit = fileURLToPath(new URL('..', import.meta.url))
const rules = {
  jobs: ['test', 'e2e', 'docker'],
  unknown: ['test', 'e2e'],
  rules: [
    { match: '^(package\\.json|\\.github/workflows/ci\\.yml)$', jobs: ['test', 'e2e', 'docker'] },
    { match: '^Dockerfile$', jobs: ['docker'] },
    { match: '\\.md$', jobs: [] },
    { match: '^prototipo/(?!imagens/)', jobs: [] },
    { match: '(^|/)[^/]+\\.test\\.ts$', jobs: ['test'] },
    { match: '^e2e/', jobs: ['e2e'] },
  ],
  examples: {
    'README.md': [],
    'prototipo/board.html': [],
    'prototipo/imagens/a.webp': ['test', 'e2e'],
    'src/a.test.ts': ['test'],
    'e2e/home.spec.ts': ['e2e'],
    'src/page.tsx': ['test', 'e2e'],
    Dockerfile: ['docker'],
    'package.json': ['test', 'e2e', 'docker'],
  },
}
const config = loadRules(JSON.stringify(rules))
const jobsOf = (files) => scope(config, files).needed

test('each file gets the jobs of the first rule it matches', () => {
  assert.deepEqual(jobsOf(['docs/a.md']), { test: false, e2e: false, docker: false })
  assert.deepEqual(jobsOf(['e2e/a.spec.ts']), { test: false, e2e: true, docker: false })
  assert.deepEqual(jobsOf(['Dockerfile']), { test: false, e2e: false, docker: true })
})

test('a file no rule knows gets "unknown"; without "unknown", every job', () => {
  assert.deepEqual(jobsOf(['something-new.txt']), { test: true, e2e: true, docker: false })
  const noUnknown = loadRules(JSON.stringify({ ...rules, unknown: undefined, examples: {} }))
  assert.deepEqual(scope(noUnknown, ['x.txt']).needed, { test: true, e2e: true, docker: true })
})

test('joins what each file needs, and says which file asked first', () => {
  const { needed, why } = scope(config, ['docs/x.md', 'e2e/home.spec.ts', 'src/money.test.ts'])
  assert.deepEqual(needed, { test: true, e2e: true, docker: false })
  assert.equal(why.e2e, 'e2e/home.spec.ts')
  assert.equal(why.test, 'src/money.test.ts')
})

test('no file read, or the rules file itself → every job', () => {
  assert.deepEqual(jobsOf([]), { test: true, e2e: true, docker: true })
  assert.deepEqual(jobsOf(['', '  ', '\r']), { test: true, e2e: true, docker: true })
  assert.deepEqual(jobsOf(['.github/ci-scope.json']), { test: true, e2e: true, docker: true })
})

test('ignores blank lines and Windows line ends', () => {
  assert.deepEqual(jobsOf(['', 'README.md\r', '  ']), { test: false, e2e: false, docker: false })
})

test('the examples are checked against the rules', () => {
  assert.deepEqual(checkExamples(config), [])
  const drifted = loadRules(JSON.stringify({ ...rules, examples: { 'README.md': ['test'] } }))
  assert.deepEqual(checkExamples(drifted), ['README.md: needs [], the example says [test]'])
})

test('a broken rules file is refused with every problem at once', () => {
  assert.throws(() => loadRules('{'), /not valid JSON/)
  assert.throws(
    () => loadRules(JSON.stringify({ jobs: ['test'], rules: [{ match: '(', jobs: ['lint'] }], examples: { a: ['x'] } })),
    (error) =>
      /rules\[0\]\.match/.test(error.message) &&
      /rules\[0\]\.jobs: "lint" is not in "jobs"/.test(error.message) &&
      /examples\["a"\]: "x" is not in "jobs"/.test(error.message),
  )
})

test('the command line prints GITHUB_OUTPUT lines, --all and --check', () => {
  const dir = mkdtempSync(join(tmpdir(), 'scope-'))
  const file = join(dir, 'ci-scope.json')
  writeFileSync(file, JSON.stringify(rules))
  const run = (args, input = '') =>
    execFileSync(process.execPath, [join(kit, 'scope.mjs'), '--rules', file, ...args], { input, encoding: 'utf8', stdio: ['pipe', 'pipe', 'pipe'] })
  assert.equal(run([], 'README.md\ne2e/a.spec.ts\n'), 'test=false\ne2e=true\ndocker=false\njobs={"test":false,"e2e":true,"docker":false}\n')
  assert.equal(run(['--all']), 'test=true\ne2e=true\ndocker=true\njobs={"test":true,"e2e":true,"docker":true}\n')
  assert.equal(run(['--check']), '')
  writeFileSync(file, JSON.stringify({ ...rules, examples: { 'README.md': ['e2e'] } }))
  assert.throws(() => run([], 'README.md\n'), (error) => /1 example\(s\) disagree/.test(error.stderr) && error.status === 1)
})

const job = (name, start, end, extra = {}) => ({
  name,
  created_at: start,
  started_at: start,
  completed_at: end,
  conclusion: 'success',
  runner_name: 'pc-estafeta-x-1',
  labels: ['release-kit'],
  ...extra,
})

test('ci-tempo: wall, machine time, queue and where, skipped jobs left out', () => {
  const run = { id: 1, head_branch: 'feat/x', conclusion: 'success', run_started_at: '2026-12-11T10:00:00Z' }
  const summary = summarizeRun(run, [
    job('scope', '2026-12-11T10:00:00Z', '2026-12-11T10:00:10Z'),
    job('test', '2026-12-11T10:00:20Z', '2026-12-11T10:02:20Z', { created_at: '2026-12-11T10:00:12Z' }),
    job('e2e', '2026-12-11T10:00:15Z', '2026-12-11T10:05:15Z', {
      runner_name: 'GitHub Actions 12',
      labels: ['ubuntu-latest'],
    }),
    { name: 'docker', conclusion: 'skipped', started_at: null, completed_at: null },
  ])
  assert.equal(summary.wall, 315)
  assert.equal(summary.machine, 10 + 120 + 300)
  assert.equal(summary.billed, 1 + 2 + 5)
  assert.equal(summary.queue, 8)
  assert.equal(summary.where, 'GitHub+PC')
  assert.equal(summary.skipped, 1)
  assert.equal(summarizeRun(run, [{ name: 'x', conclusion: 'skipped' }]), null)
})

test('ci-tempo: medians, machines and durations', () => {
  assert.equal(median([3, 1, 2]), 2)
  assert.equal(median([4, 1, 2, 3]), 2.5)
  assert.equal(median([]), 0)
  assert.equal(machineOf({ runner_name: 'GitHub Actions 3', labels: ['ubuntu-latest'] }), 'GitHub')
  assert.equal(machineOf({ runner_name: 'GitHub Actions 3', labels: ['self-hosted'] }), 'PC')
  assert.equal(duration(41), '41s')
  assert.equal(duration(754), '12m34s')
  const total = summarize([
    { wall: 100, machine: 200, billed: 4, queue: 1, jobs: [{ name: 'e2e', seconds: 90 }] },
    { wall: 300, machine: 400, billed: 8, queue: 3, jobs: [{ name: 'e2e', seconds: 30 }, { name: 'test', seconds: 20 }] },
  ])
  assert.equal(total.wall, 200)
  assert.deepEqual(total.jobs[0], { name: 'e2e', runs: 2, median: 60, max: 90 })
})
