# Start Agentic-J with the image that fits this machine (Windows, Docker Desktop).
# The same logic as start.sh; see there for the variants.
#
#   .\start.ps1                  detect the GPU, fetch the image if needed, start
#   .\start.ps1 -DryRun          only print what would be chosen
#   .\start.ps1 -Variant cpu     skip the detection: cpu | cu126 | cu128
#   .\start.ps1 -Update          pull (or rebuild) the image even if it is present
#   .\start.ps1 logs -f          any other docker compose command instead of "up -d"
#
# If Windows refuses to run the script:
#   powershell -ExecutionPolicy Bypass -File .\start.ps1
#
# Environment: IMAGENTJ_REPO, IMAGENTJ_VERSION, IMAGENTJ_VARIANT (see start.sh).
# No param() block: everything that is not one of the three options above goes to
# docker compose unchanged, also options such as "-d" or "-f".
$DryRun = $false
$Update = $false
$Variant = $env:IMAGENTJ_VARIANT
$ComposeArgs = @()
for ($i = 0; $i -lt $args.Count; $i++) {
    $arg = "$($args[$i])"
    if ($ComposeArgs.Count -gt 0) { $ComposeArgs += $arg; continue }
    switch -Regex ($arg) {
        '^(-DryRun|--dry-run)$' { $DryRun = $true; break }
        '^(-Update|--update)$'  { $Update = $true; break }
        '^(-Variant|--variant)$' { $i++; $Variant = "$($args[$i])"; break }
        default { $ComposeArgs += $arg }
    }
}
# Not 'Stop': Windows PowerShell 5.1 turns the discarded error output of a
# program (2>$null) into a terminating error then. Exit codes are checked instead.
$ErrorActionPreference = 'Continue'
Set-Location -LiteralPath $PSScriptRoot

function Say([string]$Text) { Write-Host "[start] $Text" }
function Die([string]$Text) { Write-Host "[start] ERROR: $Text" -ForegroundColor Red; exit 1 }

if ($Variant -and (@('cpu', 'cu126', 'cu128') -notcontains $Variant)) {
    Write-Host "start.ps1: unknown variant '$Variant' (cpu, cu126, cu128)"; exit 2
}
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { Die 'docker not found. Install Docker Desktop first.' }
$null = & docker compose version 2>$null
if ($LASTEXITCODE -ne 0) { Die "'docker compose' not available. Update Docker Desktop." }

# "10.3" -> 103, "8.6" -> 86
function Cap10([string]$Cap) {
    $parts = $Cap.Trim().Split('.')
    $minor = 0
    if ($parts.Length -gt 1 -and $parts[1].Length -gt 0) { $minor = [int]$parts[1].Substring(0, 1) }
    return ([int]$parts[0]) * 10 + $minor
}

# Can Docker give an NVIDIA GPU to a container? docker-compose.gpu.yml asks for
# it through CDI, so the daemon must list a nvidia.com/gpu device.
function Test-DockerGpu {
    $devices = & docker info --format '{{json .DiscoveredDevices}}' 2>$null
    return ($LASTEXITCODE -eq 0 -and ("$devices" -match 'nvidia\.com/gpu'))
}

# Returns @(variant, reason) from the GPUs, the driver and Docker's GPU support.
function Get-Variant {
    $smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
    if (-not $smi) { return @('cpu', 'no NVIDIA GPU found (nvidia-smi is not installed)') }

    $rows = @(& $smi.Source --query-gpu=driver_version,compute_cap,name --format=csv,noheader 2>$null)
    if ($LASTEXITCODE -ne 0 -or $rows.Count -eq 0) {
        # compute_cap is unknown to nvidia-smi of drivers older than about 510
        $old = @(& $smi.Source --query-gpu=driver_version --format=csv,noheader 2>$null)
        if ($old.Count -gt 0 -and "$($old[0])" -match '^\s*\d+\.\d+') {
            return @('cpu', "NVIDIA driver $("$($old[0])".Trim()) is older than 560. Update the driver to use the GPU")
        }
        return @('cpu', 'nvidia-smi is installed but finds no GPU (driver not loaded?)')
    }

    $driver = ''
    $minCap = 999
    $maxCap = 0
    $names = @()
    foreach ($row in $rows) {
        $cells = "$row".Split(',')
        if ($cells.Length -lt 3 -or $cells[1].Trim() -notmatch '^\d+(\.\d+)?$') { continue }
        if (-not $driver) { $driver = $cells[0].Trim() }
        $cap = Cap10 $cells[1]
        if ($cap -lt $minCap) { $minCap = $cap }
        if ($cap -gt $maxCap) { $maxCap = $cap }
        $names += ($cells[2..($cells.Length - 1)] -join ',').Trim()
    }
    if ($driver -notmatch '^(\d+)\.') { return @('cpu', 'cannot read the NVIDIA driver version') }
    $driverMajor = [int]$Matches[1]
    if ($maxCap -eq 0) { return @('cpu', 'cannot read the GPU generation from nvidia-smi') }
    $counted = $names | Group-Object | Sort-Object Name | ForEach-Object { "$($_.Count)x $($_.Name)" }
    $gpu = "$($counted -join ', '), driver $driver"

    if (-not (Test-DockerGpu)) {
        return @('cpu', "$gpu, but Docker cannot pass it to containers (no nvidia.com/gpu device in 'docker info', see 'GPU support' in README.md)")
    }
    if ($driverMajor -ge 570 -and $minCap -ge 75) { return @('cu128', $gpu) }
    if ($driverMajor -ge 560 -and $minCap -ge 50 -and $maxCap -le 90) { return @('cu126', $gpu) }
    if ($driverMajor -ge 570 -and $maxCap -ge 100) {
        return @('cu128', "$gpu. GPUs older than RTX 20xx in this machine will not be usable")
    }
    if ($driverMajor -lt 560) { return @('cpu', "${gpu}: the driver is older than 560. Update the driver to use the GPU") }
    if ($maxCap -ge 100) { return @('cpu', "${gpu}: this GPU needs driver 570 or newer. Update the driver to use the GPU") }
    return @('cpu', "${gpu}: this GPU is too old for the PyTorch build of the image")
}

if ($Variant) {
    $reason = 'set by -Variant / IMAGENTJ_VARIANT'
} else {
    $choice = Get-Variant
    $Variant = $choice[0]
    $reason = $choice[1]
}

$arch = $env:PROCESSOR_ARCHITECTURE
if (-not $arch) { $arch = (& uname -m) }      # PowerShell on Linux or macOS
if (@('AMD64', 'x86_64', 'amd64') -notcontains $arch) {
    Die "this image exists for x86-64 only and this machine is $arch. Build the conda image instead:  docker compose up --build"
}

$repo = $env:IMAGENTJ_REPO
if (-not $repo) { $repo = 'mmvlab/agentic_j' }
$version = $env:IMAGENTJ_VERSION
if (-not $version) {
    $hit = Select-String -LiteralPath 'pyproject.toml' -Pattern '^version\s*=\s*"([^"]+)"' | Select-Object -First 1
    if ($hit) { $version = $hit.Matches[0].Groups[1].Value }
}
if (-not $version) { Die 'no version found in pyproject.toml. Set IMAGENTJ_VERSION.' }

$image = "${repo}:$version-$Variant"
$env:IMAGENTJ_IMAGE = $image
$env:IMAGENTJ_DOCKERFILE = 'Dockerfile.uv'
$files = @('-f', 'docker-compose.yml')
if ($Variant -ne 'cpu') {
    $files += @('-f', 'docker-compose.gpu.yml')
    $env:CUDA_TAG = $Variant
}
# Passing -f switches off Compose's own pick-up of the override file: keep it.
if (Test-Path -LiteralPath 'docker-compose.override.yml') { $files += @('-f', 'docker-compose.override.yml') }

Say "variant: $Variant  ($reason)"
Say "image:   $image"
if ($DryRun) { exit 0 }

if ($ComposeArgs.Count -eq 0) { $ComposeArgs = @('up', '-d') }
if ($ComposeArgs[0] -eq 'up') {
    $null = & docker image inspect $image 2>$null
    if ($Update -or $LASTEXITCODE -ne 0) {
        if ($repo.Contains('/')) {
            Say "pulling $image"
            & docker pull $image
            if ($LASTEXITCODE -ne 0) {
                Die "could not pull $image. If version $version is not published yet, build it here instead: set IMAGENTJ_REPO=agenticj and run the script again."
            }
        } else {
            Say "building $image from Dockerfile.uv (takes a while the first time)"
            & docker compose @files build
        }
        if ($LASTEXITCODE -ne 0) { Die "could not build $image" }
    }
    & docker compose @files @ComposeArgs --no-build
    $code = $LASTEXITCODE
    if ($code -eq 0 -and (($ComposeArgs -contains '-d') -or ($ComposeArgs -contains '--detach'))) {
        # the published port, in case an override file moved it
        $port = '6080'
        $addr = @(& docker compose @files port imagentj 6080 2>$null)
        if ($LASTEXITCODE -eq 0 -and $addr.Count -gt 0 -and "$($addr[0])" -match ':(\d+)\s*$') { $port = $Matches[1] }
        Say "Agentic-J is starting: open http://localhost:$port/vnc.html"
    }
    exit $code
}
& docker compose @files @ComposeArgs
exit $LASTEXITCODE
