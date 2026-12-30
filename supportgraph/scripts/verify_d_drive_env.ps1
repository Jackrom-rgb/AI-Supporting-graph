$ErrorActionPreference = "Stop"

$hasFailure = $false
$hasWarning = $false

function Write-Pass([string]$msg) { Write-Host "[PASS] $msg" -ForegroundColor Green }
function Write-Warn([string]$msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow; $script:hasWarning = $true }
function Write-Fail([string]$msg) { Write-Host "[FAIL] $msg" -ForegroundColor Red; $script:hasFailure = $true }

Write-Host "=== SupportGraph D-Drive & Local Environment Verification ==="

# 1. Verify project root is on D:
$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
if ($projectRoot -like "D:\*") {
    Write-Pass "Project root is on D: ($projectRoot)"
} else {
    Write-Fail "Project root is NOT on D: ($projectRoot)"
}

# 2. Verify data bind-mount directories exist on D:
$dataDirs = @(
    "D:\Workspace\Project 1\data\postgres",
    "D:\Workspace\Project 1\data\redis",
    "D:\Workspace\Project 1\.cache\pip"
)
foreach ($dir in $dataDirs) {
    if (-not (Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    if ((Resolve-Path $dir).Path -like "D:\*") {
        Write-Pass "Data/cache directory ready on D: ($dir)"
    } else {
        Write-Fail "Directory not on D: ($dir)"
    }
}

# 3. Check uv & pip cache env vars
if ($env:UV_CACHE_DIR -and ($env:UV_CACHE_DIR -like "D:\*")) {
    Write-Pass "UV_CACHE_DIR is on D: ($env:UV_CACHE_DIR)"
} else {
    Write-Fail "UV_CACHE_DIR is missing or not on D: (current: '$env:UV_CACHE_DIR'). Set it to D:\uv_data\cache"
}

if ($env:UV_PYTHON_INSTALL_DIR -and ($env:UV_PYTHON_INSTALL_DIR -like "D:\*")) {
    Write-Pass "UV_PYTHON_INSTALL_DIR is on D: ($env:UV_PYTHON_INSTALL_DIR)"
} else {
    Write-Warn "UV_PYTHON_INSTALL_DIR is not set to D: (current: '$env:UV_PYTHON_INSTALL_DIR'). Recommended: D:\uv_data\python"
}

if ($env:PIP_CACHE_DIR -and ($env:PIP_CACHE_DIR -like "D:\*")) {
    Write-Pass "PIP_CACHE_DIR is on D: ($env:PIP_CACHE_DIR)"
} else {
    Write-Warn "PIP_CACHE_DIR is unset or not on D: (current: '$env:PIP_CACHE_DIR'). Recommended: setx PIP_CACHE_DIR `"D:\Workspace\Project 1\.cache\pip`""
}

# 4. Check docker-compose.yml binds strictly to 127.0.0.1 and D:
$composePath = Join-Path $projectRoot "docker-compose.yml"
$composeText = Get-Content -Raw -Path $composePath
if ($composeText -match "127\.0\.0\.1:5432:5432" -and $composeText -match "127\.0\.0\.1:(\$\{REDIS_HOST_PORT:-6380\}|6379|6380):6379") {
    Write-Pass "docker-compose.yml binds PostgreSQL and Redis strictly to 127.0.0.1"
} else {
    Write-Fail "docker-compose.yml must bind ports strictly to 127.0.0.1"
}
if ($composeText -match "D:/Workspace/Project 1/data/postgres" -and $composeText -match "D:/Workspace/Project 1/data/redis") {
    Write-Pass "docker-compose.yml bind mounts point to D:/Workspace/Project 1/data"
} else {
    Write-Fail "docker-compose.yml data volumes must mount to D:/Workspace/Project 1/data"
}

# 5. Check Docker CLI & WSL2 disk location
$dockerCmd = Get-Command docker -ErrorAction SilentlyContinue
if (-not $dockerCmd) {
    Write-Warn "Docker CLI not found in PATH. Install Docker Desktop and set WSL2/disk image location to D: before running docker compose up -d."
} else {
    Write-Pass "Docker CLI found at $($dockerCmd.Source)"
    $dockerDataRoot = docker info --format '{{.DockerRootDir}}' 2>$null
    if ($LASTEXITCODE -eq 0 -and $dockerDataRoot) {
        Write-Host "[INFO] DockerRootDir (inside WSL2/Linux VM): $dockerDataRoot"
    } else {
        Write-Warn "Docker daemon is not running. Start Docker Desktop first."
    }

    # Check WSL2 docker-desktop BasePath in registry for true disk image location
    $lxssKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss"
    $checkedLxss = $false
    if (Test-Path $lxssKey) {
        Get-ChildItem $lxssKey | ForEach-Object {
            $props = Get-ItemProperty $_.PSPath
            if ($props.DistributionName -eq "docker-desktop") {
                $checkedLxss = $true
                $basePath = $props.BasePath -replace '^\\\\\?\\', ''
                if ($basePath -like "D:\*") {
                    Write-Pass "Docker Desktop WSL2 disk image is on D: ($basePath)"
                } else {
                    Write-Warn "Docker Desktop WSL2 disk image is NOT on D: ($basePath). Move it to D:\Docker\data in Docker Desktop Settings -> Resources -> Disk image location."
                }
            }
        }
    }
    if (-not $checkedLxss) {
        Write-Warn "Could not find docker-desktop WSL2 distribution in registry. Verify Disk image location is on D:."
    }
}

Write-Host "============================================================="
if ($hasFailure) {
    Write-Host "Environment check FAILED. Fix [FAIL] items above." -ForegroundColor Red
    exit 1
} elseif ($hasWarning) {
    Write-Host "Environment check passed with warnings. Review [WARN] items above." -ForegroundColor Yellow
    exit 0
} else {
    Write-Host "All D-drive and local environment checks PASSED." -ForegroundColor Green
    exit 0
}
