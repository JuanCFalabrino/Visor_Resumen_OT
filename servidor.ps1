param(
    [string]$Carpeta,
    [int]$Puerto = 8787,
    [switch]$SinNavegador
)

$ErrorActionPreference = 'Stop'
$raiz = Split-Path -Parent $MyInvocation.MyCommand.Path
$subruta = 'TECNOSOFTWARE S.A\Base de Tramites - documentacion Funcional\onboarding'

function Resolve-CarpetaOt {
    if ($Carpeta) { return $Carpeta }
    $candidatas = @(
        (Join-Path $env:USERPROFILE $subruta)
    )
    if ($env:OneDriveCommercial) {
        $candidatas += (Join-Path (Split-Path -Parent $env:OneDriveCommercial) $subruta)
    }
    foreach ($c in $candidatas) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $candidatas[0]
}

$carpetaOt = Resolve-CarpetaOt

function Get-Documentos {
    if (-not (Test-Path -LiteralPath $carpetaOt)) { return @() }
    $base = (Resolve-Path -LiteralPath $carpetaOt).ProviderPath.TrimEnd('\') + '\'
    Get-ChildItem -LiteralPath $carpetaOt -Recurse -File -Filter '*.docx' |
        Where-Object { -not $_.Name.StartsWith('~$') } |
        ForEach-Object {
            [pscustomobject]@{
                name  = $_.FullName.Substring($base.Length).Replace('\', '/')
                size  = $_.Length
                mtime = $_.LastWriteTimeUtc.ToString('o')
                full  = $_.FullName
            }
        }
}

function Send-Respuesta($ctx, [int]$status, [string]$tipo, [byte[]]$cuerpo) {
    $r = $ctx.Response
    $r.StatusCode = $status
    $r.ContentType = $tipo
    $r.Headers['Cache-Control'] = 'no-store'
    $r.ContentLength64 = $cuerpo.Length
    $r.OutputStream.Write($cuerpo, 0, $cuerpo.Length)
    $r.OutputStream.Close()
}

function Send-Json($ctx, $obj, [int]$status = 200) {
    $json = ConvertTo-Json -InputObject $obj -Depth 4 -Compress
    Send-Respuesta $ctx $status 'application/json; charset=utf-8' ([Text.Encoding]::UTF8.GetBytes($json))
}

$estaticos = @{
    '/'           = @('index.html', 'text/html; charset=utf-8')
    '/index.html' = @('index.html', 'text/html; charset=utf-8')
    '/fondo.webp' = @('fondo.webp', 'image/webp')
}

$listener = $null
for ($p = $Puerto; $p -lt $Puerto + 20; $p++) {
    try {
        $listener = New-Object System.Net.HttpListener
        # localhost-only prefix: binding to + or * would need an admin URL ACL.
        $listener.Prefixes.Add("http://localhost:$p/")
        $listener.Start()
        $Puerto = $p
        break
    } catch {
        $listener = $null
    }
}
if (-not $listener) { throw "No hay puertos libres entre $Puerto y $($Puerto + 19)." }

$url = "http://localhost:$Puerto/"
Write-Host ''
Write-Host '  Visor de OT - Base de Tramites' -ForegroundColor Green
Write-Host "  Carpeta : $carpetaOt"
if (-not (Test-Path -LiteralPath $carpetaOt)) {
    Write-Host '  ATENCION: la carpeta no existe. Sincronizarla desde OneDrive o pasar -Carpeta <ruta>.' -ForegroundColor Yellow
}
Write-Host "  Abrir   : $url"
Write-Host '  Cerrar esta ventana (o Ctrl+C) para detener el visor.'
Write-Host ''

if (-not $SinNavegador) { Start-Process $url }

try {
    while ($listener.IsListening) {
        $pendiente = $listener.GetContextAsync()
        # Polling keeps Ctrl+C responsive; a blocking GetContext() ignores it in Windows PowerShell.
        while (-not $pendiente.Wait(500)) { }
        $ctx = $pendiente.Result
        try {
            $ruta = $ctx.Request.Url.AbsolutePath
            if ($estaticos.ContainsKey($ruta)) {
                $archivo = Join-Path $raiz $estaticos[$ruta][0]
                Send-Respuesta $ctx 200 $estaticos[$ruta][1] ([IO.File]::ReadAllBytes($archivo))
            }
            elseif ($ruta -eq '/api/info') {
                Send-Json $ctx @{ carpeta = $carpetaOt; existe = (Test-Path -LiteralPath $carpetaOt); usuario = $env:USERNAME }
            }
            elseif ($ruta -eq '/api/docs') {
                $docs = @(Get-Documentos | Select-Object name, size, mtime)
                Send-Json $ctx @{ carpeta = $carpetaOt; docs = $docs }
            }
            elseif ($ruta -eq '/api/doc') {
                $nombre = $ctx.Request.QueryString['name']
                # Only names from the listing are served, which rules out path traversal.
                $doc = Get-Documentos | Where-Object { $_.name -eq $nombre } | Select-Object -First 1
                if ($doc) {
                    Send-Respuesta $ctx 200 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' ([IO.File]::ReadAllBytes($doc.full))
                } else {
                    Send-Json $ctx @{ error = 'Documento no encontrado' } 404
                }
            }
            else {
                Send-Json $ctx @{ error = 'No encontrado' } 404
            }
        } catch {
            try { Send-Json $ctx @{ error = $_.Exception.Message } 500 } catch { }
        }
    }
} finally {
    $listener.Stop()
    $listener.Close()
}
