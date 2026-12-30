param(
    [ValidateSet("Preflight", "Running")]
    [string]$Stage = "Preflight",
    [string]$ManualDockerDataPath = ""
)

$ErrorActionPreference = "Stop"

$hasFailure = $false

function Write-Pass([string]$msg) { Write-Host "[PASS] $msg" -ForegroundColor Green }
function Write-Info([string]$msg) { Write-Host "[INFO] $msg" -ForegroundColor Cyan }
function Write-Fail([string]$msg) { Write-Host "[FAIL] $msg" -ForegroundColor Red; $script:hasFailure = $true }

function Test-IsOnDDrive([string]$pathVal) {
    if (-not $pathVal) { return $false }
    $normalized = ($pathVal -replace '^\\\\\?\\', '') -replace '/', '\'
    return ($normalized -match '^[Dd]:\\')
}

Write-Host "=== SupportGraph D-Drive & Local Environment Verification (Stage: $Stage) ==="

# 1. Resolve code root from script file location (not CWD)
$codeRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
if (Test-IsOnDDrive $codeRoot) {
    Write-Pass "Code root is on D: ($codeRoot)"
} else {
    Write-Fail "Code root is NOT on D: ($codeRoot)"
}

# 2. Verify required out-of-repo data directories already exist on D: (read-only check; never create/mutate)
$requiredDataDirs = @(
    "D:\Workspace\Project 1\data\postgres",
    "D:\Workspace\Project 1\data\redis"
)
foreach ($dir in $requiredDataDirs) {
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
        Write-Fail "Required data directory missing (create manually before docker compose up): $dir"
    } else {
        $resolved = (Resolve-Path -LiteralPath $dir).Path
        if (Test-IsOnDDrive $resolved) {
            Write-Pass "Data directory exists on D: ($resolved)"
        } else {
            Write-Fail "Data directory resolves outside D: ($resolved)"
        }
    }
}

# 3. Verify D-drive cache/temp/Python env variables (strict: must be on D:)
$envChecks = @(
    @{ Name = "UV_CACHE_DIR"; Required = $true },
    @{ Name = "UV_PYTHON_INSTALL_DIR"; Required = $true },
    @{ Name = "PIP_CACHE_DIR"; Required = $true },
    @{ Name = "TEMP"; Required = $true },
    @{ Name = "TMP"; Required = $true },
    @{ Name = "PYTHONPYCACHEPREFIX"; Required = $true }
)
foreach ($item in $envChecks) {
    $val = [Environment]::GetEnvironmentVariable($item.Name)
    if (Test-IsOnDDrive $val) {
        Write-Pass "$($item.Name) is on D: ($val)"
    } else {
        Write-Fail "$($item.Name) is unset or not on D: (current: '$val')"
    }
}

# Check uv actual cache dir & python dir via native uv CLI
$uvCmd = Get-Command uv -ErrorAction SilentlyContinue
if (-not $uvCmd) {
    Write-Fail "uv CLI not found in PATH"
} else {
    $uvCacheDir = (& uv cache dir 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "uv cache dir failed (exit $LASTEXITCODE): $uvCacheDir"
    } elseif (Test-IsOnDDrive $uvCacheDir) {
        Write-Pass "uv actual cache dir is on D: ($uvCacheDir)"
    } else {
        Write-Fail "uv actual cache dir is NOT on D: ($uvCacheDir)"
    }

    $uvPyDir = (& uv python dir 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "uv python dir failed (exit $LASTEXITCODE): $uvPyDir"
    } elseif (Test-IsOnDDrive $uvPyDir) {
        Write-Pass "uv actual python dir is on D: ($uvPyDir)"
    } else {
        Write-Fail "uv actual python dir is NOT on D: ($uvPyDir)"
    }
}

# Check .venv location if already created
$venvDir = Join-Path $codeRoot ".venv"
if (Test-Path -LiteralPath $venvDir -PathType Container) {
    $venvResolved = (Resolve-Path -LiteralPath $venvDir).Path
    if (Test-IsOnDDrive $venvResolved) {
        Write-Pass ".venv is on D: ($venvResolved)"
    } else {
        Write-Fail ".venv resolves outside D: ($venvResolved)"
    }
} else {
    Write-Info ".venv not created yet (expected before uv sync)"
}

# 4. Verify docker-compose.yml binds strictly to 127.0.0.1 and D:/Workspace/Project 1/data
$composePath = Join-Path $codeRoot "docker-compose.yml"
if (-not (Test-Path -LiteralPath $composePath -PathType Leaf)) {
    Write-Fail "docker-compose.yml not found at $composePath"
} else {
    $composeText = Get-Content -Raw -LiteralPath $composePath
    if ($composeText -match '127\.0\.0\.1:5432:5432' -and $composeText -match '127\.0\.0\.1:(\$\{REDIS_HOST_PORT:-6380\}|6379|6380):6379') {
        Write-Pass "docker-compose.yml binds PostgreSQL and Redis strictly to 127.0.0.1"
    } else {
        Write-Fail "docker-compose.yml port bindings must be restricted to 127.0.0.1"
    }
    if ($composeText -match "D:/Workspace/Project 1/data/postgres" -and $composeText -match "D:/Workspace/Project 1/data/redis") {
        Write-Pass "docker-compose.yml bind mounts target D:/Workspace/Project 1/data"
    } else {
        Write-Fail "docker-compose.yml bind mounts must target D:/Workspace/Project 1/data"
    }
    if ($composeText -match 'create_host_path:\s*false') {
        Write-Pass "docker-compose.yml sets bind.create_host_path=false"
    } else {
        Write-Fail "docker-compose.yml must set bind.create_host_path=false"
    }
}

# 5. Verify Docker CLI & actual Docker/WSL2 virtual disk location on D: (fail-closed if unknown or on C:)
$dockerCmd = Get-Command docker -ErrorAction SilentlyContinue
if (-not $dockerCmd) {
    Write-Fail "Docker CLI not found in PATH"
} else {
    Write-Pass "Docker CLI found at $($dockerCmd.Source)"
    $dockerRoot = (& docker info --format '{{.DockerRootDir}}' 2>&1 | Out-String).Trim()
    if ($LASTEXITCODE -ne 0) {
        Write-Fail "Docker daemon unreachable (exit $LASTEXITCODE): $dockerRoot"
    } else {
        Write-Info "Docker daemon reachable (VM DockerRootDir: $dockerRoot)"
    }

    $diskPathFound = $null
    $lxssKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss"
    if (Test-Path $lxssKey) {
        Get-ChildItem $lxssKey | ForEach-Object {
            $props = Get-ItemProperty $_.PSPath
            if ($props.DistributionName -eq "docker-desktop" -and $props.BasePath) {
                $diskPathFound = $props.BasePath -replace '^\\\\\?\\', ''
            }
        }
    }
    if (-not $diskPathFound -and $ManualDockerDataPath) {
        $diskPathFound = $ManualDockerDataPath
    }
    if (-not $diskPathFound) {
        Write-Fail "Could not determine Docker/WSL2 virtual disk path automatically. Pass -ManualDockerDataPath with verified D: path."
    } elseif (Test-IsOnDDrive $diskPathFound) {
        Write-Pass "Docker/WSL2 virtual disk location is on D: ($diskPathFound)"
    } else {
        Write-Fail "Docker/WSL2 virtual disk location is NOT on D: ($diskPathFound)"
    }
}

# 6. Running-stage checks: containers healthy, actual published ports strictly 127.0.0.1, actual mounts on D:
if ($Stage -eq "Running" -and $dockerCmd) {
    foreach ($cname in @("supportgraph-postgres", "supportgraph-redis")) {
        $health = (& docker inspect --format '{{.State.Health.Status}}' $cname 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -ne 0) {
            Write-Fail "Container $cname not found or inspect failed (exit $LASTEXITCODE)"
            continue
        }
        if ($health -eq "healthy") {
            Write-Pass "Container $cname is healthy"
        } else {
            Write-Fail "Container $cname health is '$health' (expected 'healthy')"
        }

        $portBindings = (& docker inspect --format '{{range $p, $conf := .HostConfig.PortBindings}}{{range $conf}}{{$p}}={{.HostIp}}:{{.HostPort}};{{end}}{{end}}' $cname 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $portBindings) {
            Write-Fail "Container $cname has no inspectable port bindings"
        } elseif ($portBindings -match '=127\.0\.0\.1:\d+;' -and $portBindings -notmatch '=(0\.0\.0\.0|::):') {
            Write-Pass "Container $cname port bindings restricted to 127.0.0.1 ($portBindings)"
        } else {
            Write-Fail "Container $cname exposes non-loopback port binding: $portBindings"
        }

        $mounts = (& docker inspect --format '{{range .Mounts}}{{.Type}}:{{.Source}}->{{.Destination}};{{end}}' $cname 2>&1 | Out-String).Trim()
        if ($LASTEXITCODE -ne 0 -or -not $mounts) {
            Write-Fail "Container $cname has no inspectable mounts"
        } elseif ($mounts -match 'bind:([Dd]:[/\\]|/run/desktop/mnt/host/d/)') {
            Write-Pass "Container $cname bind mount verified on D: ($mounts)"
        } else {
            Write-Fail "Container $cname bind mount NOT verified on D: ($mounts)"
        }
    }
}

Write-Host "============================================================="
if ($hasFailure) {
    Write-Host "Verification FAILED ($Stage). Fix [FAIL] items above." -ForegroundColor Red
    exit 1
} else {
    Write-Host "All checks PASSED ($Stage)." -ForegroundColor Green
    exit 0
}
