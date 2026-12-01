# Start a throwaway Postgres, apply all migrations, run the pgTAP suite, tear down.
# Usage (from anywhere):  ./db/test.ps1
# No ErrorActionPreference=Stop: Windows PowerShell 5.1 treats docker's stderr
# progress output as errors. The exit code below is what matters.
$compose = Join-Path $PSScriptRoot 'compose.yml'

try {
    docker compose -f $compose run --rm --build tests
    $code = $LASTEXITCODE
}
finally {
    docker compose -f $compose down --volumes --remove-orphans 2>$null | Out-Null
}
exit $code
