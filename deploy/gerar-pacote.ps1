# ============================================================================
# Gera o pacote de atualizacao (hsa-atualizacao.zip) para producao.
# Executar NESTE computador de teste, na pasta do projeto:
#   powershell -ExecutionPolicy Bypass -File .\deploy\gerar-pacote.ps1
#
# O zip contem SOMENTE os arquivos de codigo alterados (nunca o banco
# local nem uploads). Depois e so copiar para o servidor e rodar
# ./atualizar.sh hsa-atualizacao.zip la.
#
# Ao alterar outros arquivos no futuro, basta acrescentar o caminho
# relativo na lista $Arquivos abaixo.
# ============================================================================
$ErrorActionPreference = 'Stop'

$Raiz = Split-Path -Parent $PSScriptRoot
$CaminhoZip = Join-Path $Raiz 'hsa-atualizacao.zip'
$Stage = Join-Path $env:TEMP "hsa-pacote-$([guid]::NewGuid().ToString('N').Substring(0,8))"

$Arquivos = @(
    'app\database.py',
    'app\server.py',
    'app\auth.py',
    'app\templates\index.html',
    'tests\test_opcoes.py'
)

try {
    New-Item -ItemType Directory -Path $Stage | Out-Null

    foreach ($rel in $Arquivos) {
        $origem = Join-Path $Raiz $rel
        if (-not (Test-Path -LiteralPath $origem)) {
            throw "Arquivo nao encontrado: $origem"
        }
        $destArq = Join-Path $Stage $rel
        New-Item -ItemType Directory -Path (Split-Path -Parent $destArq) -Force | Out-Null
        Copy-Item -LiteralPath $origem -Destination $destArq -Force
        Write-Host "  + $rel"
    }

    # O script de deploy vai junto na raiz do zip (o servidor extrai para uma
    # pasta temporaria; o script que roda e a copia que ja esta na raiz do
    # projeto no servidor).
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'atualizar.sh') -Destination (Join-Path $Stage 'atualizar.sh') -Force
    Write-Host "  + atualizar.sh"

    if (Test-Path -LiteralPath $CaminhoZip) { Remove-Item -LiteralPath $CaminhoZip -Force }
    # NAO usar Compress-Archive: no PowerShell 5.1 ele grava os nomes das
    # entradas com '\' (ex.: "app\server.py"), o que nao descompacta direito
    # no Linux. Criamos o zip via .NET com '/' nos nomes das entradas.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::Open($CaminhoZip, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Get-ChildItem -LiteralPath $Stage -Recurse -File | ForEach-Object {
            $entryName = $_.FullName.Substring($Stage.Length + 1).Replace('\', '/')
            [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $_.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
        }
    } finally {
        $zip.Dispose()
    }
} finally {
    if (Test-Path -LiteralPath $Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
}

Write-Host ""
Write-Host "Pacote criado: $CaminhoZip"
Write-Host ""
Write-Host "Proximos passos:"
Write-Host "  1) (so na primeira vez) copie o script para o servidor:"
Write-Host "       scp deploy\atualizar.sh usuario@SERVIDOR:/opt/hsa-fornecedores/"
Write-Host "  2) copie o pacote:"
Write-Host "       scp hsa-atualizacao.zip usuario@SERVIDOR:/opt/hsa-fornecedores/"
Write-Host "  3) no servidor, na pasta do projeto, rode:"
Write-Host "       chmod +x atualizar.sh   (so na primeira vez)"
Write-Host "       ./atualizar.sh hsa-atualizacao.zip"
