# Apply db/migrations to RDS with the same dbmate image the test suite uses.
#
# RDS only admits the n8n instance, so this opens an SSM port-forward *through*
# that instance (traffic originates there and passes the security group), reads
# the credentials from Secrets Manager, and points dbmate at the tunnel.
#
# Requires: AWS CLI v2 + Session Manager plugin, Docker, AWS credentials for the account.
#
# Usage:
#   ./db/migrate-rds.ps1             # show migration status (default, read-only)
#   ./db/migrate-rds.ps1 -Action up  # apply pending migrations
#   ./db/migrate-rds.ps1 -Action sql -File db/fixtures/smoke-direct-purchase.sql
#                                    # run one SQL file with psql (stops on the first error)
param(
    [ValidateSet('status', 'up', 'sql')]
    [string]$Action = 'status',
    [string]$File,
    [string]$ProjectName = 'st-marys-po',
    [string]$Region = 'us-east-1',
    [int]$LocalPort = 15432
)
$ErrorActionPreference = 'Stop'

if ($Action -eq 'sql') {
    if (-not $File -or -not (Test-Path $File -PathType Leaf)) { throw "-Action sql needs -File <path to a .sql file>" }
    $File = (Resolve-Path $File).Path
}

function Invoke-Aws {
    $out = & aws @args --region $Region --output text
    if ($LASTEXITCODE -ne 0) { throw "aws $($args -join ' ') failed" }
    return $out
}

# Relax error handling for this probe: PS 5.1 turns redirected native stderr into errors.
$ErrorActionPreference = 'Continue'
docker info --format '{{.ServerVersion}}' *> $null
$dockerUp = $LASTEXITCODE -eq 0
$ErrorActionPreference = 'Stop'
if (-not $dockerUp) { throw 'Docker is not running. Start Docker Desktop, wait for "Engine running", and try again.' }

$secret = Invoke-Aws secretsmanager get-secret-value --secret-id "$ProjectName/rds/master" --query SecretString | ConvertFrom-Json
$instanceId = Invoke-Aws ec2 describe-instances `
    --filters "Name=tag:Name,Values=$ProjectName-n8n-server" "Name=instance-state-name,Values=running" `
    --query 'Reservations[0].Instances[0].InstanceId'
if (-not $instanceId -or $instanceId -eq 'None') { throw "No running n8n instance tagged $ProjectName-n8n-server" }

Write-Host "Opening tunnel localhost:$LocalPort -> $($secret.host):$($secret.port) via $instanceId"
$tunnel = Start-Process aws -PassThru -WindowStyle Hidden -ArgumentList @(
    'ssm', 'start-session', '--region', $Region, '--target', $instanceId,
    '--document-name', 'AWS-StartPortForwardingSessionToRemoteHost',
    '--parameters', "host=$($secret.host),portNumber=$($secret.port),localPortNumber=$LocalPort"
)

try {
    $deadline = (Get-Date).AddSeconds(30)
    while (-not (Test-NetConnection localhost -Port $LocalPort -InformationLevel Quiet -WarningAction SilentlyContinue)) {
        if ((Get-Date) -gt $deadline) { throw 'SSM tunnel did not open within 30s' }
        Start-Sleep -Seconds 1
    }

    # Password is restricted to URL-safe characters by Terraform; escape anyway.
    $user = [uri]::EscapeDataString($secret.username)
    $pass = [uri]::EscapeDataString($secret.password)
    $env:DATABASE_URL = "postgres://${user}:${pass}@host.docker.internal:${LocalPort}/$($secret.dbname)?sslmode=require"

    if ($Action -eq 'sql') {
        # Mount the file's folder, not the file: Docker Desktop on Windows can show a
        # single-file mount as an empty directory (e.g. after git replaced the file).
        $dir = Split-Path $File -Parent
        $name = Split-Path $File -Leaf
        docker run --rm -e DATABASE_URL -e SCRIPT="/work/$name" -v "${dir}:/work:ro" postgres:17-bookworm `
            sh -c 'psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$SCRIPT"'
        if ($LASTEXITCODE -ne 0) { throw "psql failed on $File" }
    }
    else {
        $migrations = Join-Path $PSScriptRoot 'migrations'
        docker run --rm -e DATABASE_URL -v "${migrations}:/db/migrations:ro" `
            ghcr.io/amacneil/dbmate:2 --migrations-dir /db/migrations --no-dump-schema $Action
        if ($LASTEXITCODE -ne 0) { throw "dbmate $Action failed" }
    }
}
finally {
    Remove-Item Env:DATABASE_URL -ErrorAction SilentlyContinue
    if ($tunnel) {
        # aws.exe spawns session-manager-plugin, which holds the port; stop both.
        Get-CimInstance Win32_Process -Filter "ParentProcessId=$($tunnel.Id)" |
            ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
        if (-not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id -Force }
    }
}
