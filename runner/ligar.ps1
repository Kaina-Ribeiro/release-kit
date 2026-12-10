<#
Starts the self-hosted runners of one PRIVATE repository in this PC's Docker, and waits until
GitHub sees them online. Jobs go to them only where the repository variable RUNS_ON is
["self-hosted","release-kit"].

  .\runner\ligar.ps1 Kaina-Ribeiro/lojinha-do-cafezin
  .\runner\ligar.ps1 Kaina-Ribeiro/npac-corporation-crm -Runners 4

Needs: Docker Desktop running, gh logged in as an admin of the repository.
The registration token goes only into runner\<repo>.env (ignored by git); it is never printed.
#>
param(
  [Parameter(Mandatory = $true)][string]$Repo,
  [int]$Runners = 3
)
# Not 'Stop': Windows PowerShell turns docker's progress on stderr into errors. Each step checks $LASTEXITCODE.

$visibility = gh repo view $Repo --json visibility --jq .visibility
if ($LASTEXITCODE -ne 0) { throw "gh could not read $Repo." }
if ($visibility -ne 'PRIVATE') {
  throw "$Repo is $visibility. A runner of your own goes only on a PRIVATE repository: on a public one, a stranger's pull request would run code on this PC."
}

$slug = ($Repo -split '/')[1].ToLower()
$envFile = Join-Path $PSScriptRoot "$slug.env"
$compose = Join-Path $PSScriptRoot 'docker-compose.yml'
$machine = $env:COMPUTERNAME.ToLower()

$token = gh api -X POST "repos/$Repo/actions/runners/registration-token" --jq .token
if ($LASTEXITCODE -ne 0 -or -not $token) { throw "GitHub gave no registration token for $Repo." }
Set-Content -ErrorAction Stop -Path $envFile -Encoding ascii -Value @("REPO=$Repo", "RUNNER_TOKEN=$token", 'RUNNER_LABELS=release-kit')
Remove-Variable token

$names = @()
for ($i = 1; $i -le $Runners; $i++) {
  $env:RUNNER_NAME = "$machine-$slug-$i"
  $names += $env:RUNNER_NAME
  docker compose -f $compose --env-file $envFile -p "runner-$slug-$i" up -d --build --quiet-pull
  if ($LASTEXITCODE -ne 0) { throw "Runner $i of $Repo did not start." }
}
Remove-Item Env:RUNNER_NAME

$deadline = (Get-Date).AddSeconds(90)
do {
  Start-Sleep -Seconds 3
  # Filtered here, not with --jq: Windows PowerShell drops the double quotes it would need.
  $online = @((gh api "repos/$Repo/actions/runners" | ConvertFrom-Json).runners |
    Where-Object { $_.status -eq 'online' -and $names -contains $_.name })
} while ($online.Count -lt $names.Count -and (Get-Date) -lt $deadline)

if ($online.Count -lt $names.Count) {
  Write-Warning "Online: $($online.Count) of $($names.Count). See: docker compose -p runner-$slug-1 logs runner"
  exit 1
}
Write-Output "Online on ${Repo}: $($names -join ', ')"
$runsOn = gh variable get RUNS_ON --repo $Repo 2>$null
if ($runsOn) { Write-Output "RUNS_ON = $runsOn" } else {
  Write-Output 'RUNS_ON is not set, so jobs still go to GitHub. To send them here:'
  # The encoding line keeps Windows PowerShell from putting a BOM before the JSON, which fromJSON rejects.
  Write-Output "  `$OutputEncoding = [Text.UTF8Encoding]::new(`$false); '[""self-hosted"",""release-kit""]' | gh variable set RUNS_ON --repo $Repo"
}
