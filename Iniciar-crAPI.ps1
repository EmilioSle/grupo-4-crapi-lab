param(
    [ValidatePattern('^[0-9a-fA-F]{40}$')]
    [string]$Commit
)

$ErrorActionPreference = 'Stop'

function Invoke-Docker {
    & docker --context desktop-linux @args
    if ($LASTEXITCODE -ne 0) { throw "Docker fallo: $($args -join ' ')." }
}

function Invoke-Git {
    & git @args
    if ($LASTEXITCODE -ne 0) { throw 'Git fallo. Comprueba la conexion a GitHub y el commit.' }
}

$official = 'https://github.com/OWASP/crAPI.git'
$repo = Join-Path $PSScriptRoot 'crapi-oficial'
$reference = Join-Path $PSScriptRoot 'commit-crapi.txt'
$lock = Join-Path $PSScriptRoot 'imagenes-crapi.yaml'

if ((Test-Path $reference) -ne (Test-Path $lock)) {
    throw 'Se requieren juntos commit-crapi.txt e imagenes-crapi.yaml.'
}
if (Test-Path $reference) {
    $sharedCommit = (Get-Content -LiteralPath $reference -Raw).Trim()
    if ($sharedCommit -notmatch '^[0-9a-fA-F]{40}$') { throw 'Commit compartido invalido.' }
    if ($Commit -and $Commit -ne $sharedCommit) { throw 'El commit indicado difiere del paquete.' }
    $Commit = $sharedCommit
}

Invoke-Docker info --format '{{.ServerVersion}}' | Out-Host
if (-not (Test-Path $repo)) {
    Invoke-Git clone --branch main --single-branch $official $repo
}
if ((Invoke-Git -C $repo remote get-url origin) -ne $official) {
    throw 'La carpeta crapi-oficial tiene otro repositorio de origen.'
}
if (Invoke-Git -C $repo status --porcelain --untracked-files=no) {
    throw 'Hay cambios en archivos del repositorio. Usa una copia limpia para la infraestructura base.'
}
if (-not $Commit) { $Commit = Invoke-Git -C $repo rev-parse HEAD }
Invoke-Git -C $repo checkout --detach $Commit

$previousListenIp = $env:LISTEN_IP
$env:LISTEN_IP = '127.0.0.1'
Push-Location (Join-Path $repo 'deploy/docker')
try {
    $compose = @('compose', '-p', 'crapi-grupo4', '-f', 'docker-compose.yml', '--compatibility')
    if (-not (Test-Path $lock)) {
        $lockedImages = Invoke-Docker @compose config --lock-image-digests
        $lockedImages | Set-Content -LiteralPath $lock -Encoding ascii
        $Commit | Set-Content -LiteralPath $reference -Encoding ascii
    }
    $compose += @('-f', $lock)
    $config = (Invoke-Docker @compose config --format json) -join [Environment]::NewLine | ConvertFrom-Json
    foreach ($service in $config.services.PSObject.Properties) {
        foreach ($port in $service.Value.ports) {
            if ($port.host_ip -ne '127.0.0.1') {
                throw "El puerto de $($service.Name) no esta limitado a localhost."
            }
        }
        if ($service.Value.image -notmatch '@sha256:[0-9a-f]{64}$') {
            throw "La imagen de $($service.Name) no esta fijada por digest."
        }
    }
    Invoke-Docker @compose pull
    Invoke-Docker @compose up -d --wait --wait-timeout 240
    Invoke-Docker @compose ps | Tee-Object -FilePath (Join-Path $PSScriptRoot 'estado-crapi.txt')
    Write-Host "Commit: $Commit"
    Write-Host 'Abre https://localhost:8443 en el navegador.'
} finally {
    Pop-Location
    $env:LISTEN_IP = $previousListenIp
}
