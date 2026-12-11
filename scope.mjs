#!/usr/bin/env node
// The `scope` job of .github/workflows/ci-scope.yml: which of a project's CI jobs a pull request needs, from
// the files it changes. A job the PR cannot affect is skipped, so the machine (your PC, runner/) builds and
// boots only what is worth it: a docs-only PR runs nothing.
//
// The rules are the project's, in a JSON file (default .github/ci-scope.json):
//   {
//     "jobs":     ["test", "e2e", "docker"],          the jobs this decides (names of your choice)
//     "unknown":  ["test", "e2e"],                    what a file no rule knows needs (default: every job)
//     "rules": [                                      first match wins; "match" is a JavaScript regex on the
//       { "match": "\\.md$", "jobs": [] },            path from the repository's root, with "/"
//       { "match": "^e2e/", "jobs": ["e2e"] }
//     ],
//     "examples": { "README.md": [], "e2e/a.spec.ts": ["e2e"] }   one file → the jobs it must need; checked
//   }                                                              on every run, so a rule that drifts fails
//
// Always: no file read (the diff failed) → every job; the rules file itself → every job, so the PR that
// changes the rules proves them. Unknown means "test it": a new kind of file gets its rule, with an example.
//
// Usage: git diff --no-renames --name-only <base> <head> | node scope.mjs [--rules <file>] [--all]
//   prints `<job>=true|false` per job and `jobs=<json object>` for $GITHUB_OUTPUT, and on stderr why each
//   job runs. --all: every job, without reading the diff (a push, not a pull request). --check: only check
//   the file and its examples (exit 1 on a problem), e.g. before you commit a rule.
import { readFileSync } from 'node:fs'
import { pathToFileURL } from 'node:url'

export const DEFAULT_RULES = '.github/ci-scope.json'

/** The rules file, read and checked: throws with every problem found. */
export function loadRules(text, file = DEFAULT_RULES) {
  let raw
  try {
    raw = JSON.parse(text)
  } catch (error) {
    throw new Error(`${file}: not valid JSON (${error.message})`)
  }
  const problems = []
  const jobs = raw.jobs
  if (!Array.isArray(jobs) || jobs.length === 0 || !jobs.every((job) => /^[A-Za-z][\w-]*$/.test(job))) {
    problems.push('"jobs": a list of job names (letters, digits, - and _), at least one')
  }
  const known = new Set(Array.isArray(jobs) ? jobs : [])
  const jobList = (value, where) => {
    if (!Array.isArray(value)) return problems.push(`${where}: a list of jobs`), []
    for (const job of value) if (!known.has(job)) problems.push(`${where}: "${job}" is not in "jobs"`)
    return value
  }
  const unknown = raw.unknown === undefined ? [...known] : jobList(raw.unknown, '"unknown"')
  const rules = (Array.isArray(raw.rules) ? raw.rules : (problems.push('"rules": a list'), [])).map((rule, i) => {
    let match = null
    try {
      match = new RegExp(rule.match)
    } catch (error) {
      problems.push(`rules[${i}].match: ${error.message}`)
    }
    if (typeof rule.match !== 'string' || rule.match === '') problems.push(`rules[${i}].match: a regex as text`)
    return { match, jobs: jobList(rule.jobs, `rules[${i}].jobs`) }
  })
  const examples = raw.examples ?? {}
  if (typeof examples !== 'object' || Array.isArray(examples)) problems.push('"examples": an object, file → jobs')
  else for (const [path, value] of Object.entries(examples)) jobList(value, `examples["${path}"]`)
  if (problems.length) throw new Error(`${file}:\n  ${problems.join('\n  ')}`)
  return { file, jobs: [...known], unknown, rules, examples }
}

/** The jobs the changed files need, and for each job the first file that asked for it. */
export function scope(config, files) {
  const paths = files.map((file) => file.trim()).filter(Boolean)
  const needed = Object.fromEntries(config.jobs.map((job) => [job, false]))
  const why = {}
  const every = (reason) => {
    for (const job of config.jobs) (needed[job] = true), (why[job] ??= reason)
  }
  if (paths.length === 0) every('no changed file was read')
  for (const path of paths) {
    if (path === config.file) {
      every(`${path} (the rules themselves)`)
      continue
    }
    const rule = config.rules.find(({ match }) => match.test(path))
    for (const job of rule ? rule.jobs : config.unknown) {
      needed[job] = true
      why[job] ??= rule ? path : `${path} (no rule knows it)`
    }
  }
  return { needed, why }
}

/** Each example checked against the rules: the list of those that disagree. */
export function checkExamples(config) {
  const wrong = []
  for (const [path, expected] of Object.entries(config.examples)) {
    const { needed } = scope(config, [path])
    const got = config.jobs.filter((job) => needed[job])
    const want = config.jobs.filter((job) => expected.includes(job))
    if (got.join() !== want.join()) wrong.push(`${path}: needs [${got.join(', ')}], the example says [${want.join(', ')}]`)
  }
  return wrong
}

function main(argv) {
  let file = DEFAULT_RULES
  let all = false
  let checkOnly = false
  for (let i = 0; i < argv.length; i++) {
    if (argv[i] === '--rules') file = argv[++i]
    else if (argv[i] === '--all') all = true
    else if (argv[i] === '--check') checkOnly = true
    else throw new Error(`unknown argument: ${argv[i]}`)
  }
  let text
  try {
    text = readFileSync(file, 'utf8')
  } catch {
    throw new Error(`${file}: not found. Write the project's rules there (see the kit's README, "Run only what a PR needs").`)
  }
  const config = loadRules(text, file)
  const wrong = checkExamples(config)
  if (wrong.length) throw new Error(`${file}: ${wrong.length} example(s) disagree with the rules:\n  ${wrong.join('\n  ')}`)
  if (checkOnly) return console.error(`${file}: ${config.rules.length} rules, ${Object.keys(config.examples).length} examples, all agree`)
  const { needed, why } = all ? scope(config, []) : scope(config, readFileSync(0, 'utf8').split('\n'))
  if (all) for (const job of config.jobs) why[job] = 'not a pull request: every job'
  for (const job of config.jobs) {
    console.log(`${job}=${needed[job]}`)
    console.error(needed[job] ? `${job}: runs (${why[job]})` : `${job}: skipped`)
  }
  console.log(`jobs=${JSON.stringify(needed)}`)
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    main(process.argv.slice(2))
  } catch (error) {
    console.error(`scope: ${error.message}`)
    process.exit(1)
  }
}
