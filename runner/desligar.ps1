<#
Stops the self-hosted runners started by ligar.ps1. Jobs then wait in the queue until they are
back (or until the repository variable RUNS_ON is deleted, which sends them to GitHub's machines).

  .\runner\desligar.ps1                                   # every repository's runners, kept registered
  .\runner\desligar.ps1 Kaina-Ribeiro/lojinha-do-cafezin  # only this one's
  .\runner\desligar.ps1 Kaina-Ribeiro/lojinha-do-cafezin -Apagar
      # also removes them from GitHub and deletes their volumes (engine, cache, identity);
      # ligar.ps1 registers them again from scratch

GitHub forgets a runner offline for 14 days: after that, run with -Apagar, then ligar.ps1.
#>
param(
  [string]$Repo = '',
  [switch]$Apagar
)
# Not 'Stop': Windows PowerShell turns docker's progress on stderr into errors. Each step checks $LASTEXITCODE.
if ($Apagar -and -not $Repo) { throw '-Apagar needs the repository, e.g. Kaina-Ribeiro/lojinha-do-cafezin.' }

$prefix = 'runner-'
if ($Repo) { $prefix = 'runner-' + ($Repo -split '/')[1].ToLower() + '-' }
$projects = @(docker compose ls -a --format json | ConvertFrom-Json | ForEach-Object { $_.Name } |
  Where-Object { $_ -like "$prefix*" })
if ($projects.Count -eq 0) { Write-Output "No runners running ($prefix*)." }

foreach ($p in $projects) {
  docker compose -p $p down
  if ($LASTEXITCODE -ne 0) { throw "Could not stop $p." }
  if ($Apagar) {
    docker volume ls -q --filter "label=com.docker.compose.project=$p" | ForEach-Object { docker volume rm $_ | Out-Null }
  }
}

if ($Apagar) {
  $slug = ($Repo -split '/')[1].ToLower()
  $machine = $env:COMPUTERNAME.ToLower()
  foreach ($r in (gh api "repos/$Repo/actions/runners" | ConvertFrom-Json).runners) {
    if ($r.name -like "$machine-$slug-*") {
      gh api -X DELETE "repos/$Repo/actions/runners/$($r.id)" | Out-Null
      Write-Output "Removed from GitHub: $($r.name)"
    }
  }
  Remove-Item -ErrorAction SilentlyContinue (Join-Path $PSScriptRoot "$slug.env")
}
Write-Output "Stopped: $($projects -join ', ')"
