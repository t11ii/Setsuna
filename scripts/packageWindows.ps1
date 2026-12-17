[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Executable,
    [string] $OutputDirectory = 'target/distribution'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    $exe = (Resolve-Path -LiteralPath $Executable).Path
    $mupdf = (Resolve-Path -LiteralPath $env:SUMIPDF_MUPDF_DIR).Path
    $archiveName = "$(Split-Path -Leaf $mupdf).tar.gz"
    $archive = (Resolve-Path -LiteralPath $env:SUMIPDF_MUPDF_SOURCE_ARCHIVE).Path
    $out = (New-Item -ItemType Directory -Force $OutputDirectory).FullName
    $stage = New-Item -ItemType Directory (Join-Path $env:TEMP ("Setsuna-" + [Guid]::NewGuid()))
    try {
        $source = (New-Item -ItemType Directory (Join-Path $stage.FullName 'source')).FullName
        $binary = (New-Item -ItemType Directory (Join-Path $stage.FullName 'binary')).FullName
        $gitArchive = Join-Path $stage.FullName 'repository.tar'
        git archive --format=tar -o $gitArchive HEAD -- . ':(exclude)dist/watermarkDesigner.html'
        if ($LASTEXITCODE) { throw 'Could not archive the Setsuna source.' }
        tar.exe -xf $gitArchive -C $source
        if ($LASTEXITCODE) { throw 'Could not stage the Setsuna source.' }
        Remove-Item -LiteralPath (Join-Path $source 'dist/SumiPDF.exe') -ErrorAction SilentlyContinue
        $vendor = (New-Item -ItemType Directory (Join-Path $source 'vendor')).FullName
        Copy-Item -LiteralPath $archive -Destination (Join-Path $vendor $archiveName)
        Push-Location $source
        try {
            $config = cargo vendor --locked --versioned-dirs vendor/rust
            if ($LASTEXITCODE) { throw 'Could not vendor the Rust dependencies.' }
            Add-Content -LiteralPath '.cargo/config.toml' -Value ('' + [Environment]::NewLine)
            Add-Content -LiteralPath '.cargo/config.toml' -Value $config
            cargo metadata --offline --locked --format-version 1 | Out-Null
            if ($LASTEXITCODE) { throw 'The source package cannot resolve the locked dependencies offline.' }
        } finally { Pop-Location }

        Copy-Item -LiteralPath $exe -Destination (Join-Path $binary 'Setsuna.exe')
        Copy-Item -LiteralPath @('dist/signingGuide.md', 'LICENSE', 'THIRD-PARTY-NOTICES.md') -Destination $binary

        $licenses = (New-Item -ItemType Directory (Join-Path $binary 'licenses')).FullName
        $muFiles = @(
            'COPYING', 'thirdparty/brotli/LICENSE', 'thirdparty/cmark-gfm/COPYING',
            'thirdparty/freetype/LICENSE.TXT', 'thirdparty/freetype/docs/FTL.TXT',
            'thirdparty/freetype/docs/GPLv2.TXT', 'thirdparty/gumbo-parser/COPYING',
            'thirdparty/harfbuzz/COPYING', 'thirdparty/jbig2dec/LICENSE', 'thirdparty/jbig2dec/COPYING',
            'thirdparty/libjpeg/README', 'thirdparty/lcms2/LICENSE', 'thirdparty/openjpeg/LICENSE',
            'thirdparty/zlib/LICENSE', 'resources/fonts/noto/COPYING',
            'resources/fonts/droid/NOTICE', 'resources/fonts/urw/OFL.txt', 'resources/fonts/sil/OFL.txt'
        )
        foreach ($relative in $muFiles) {
            $target = Join-Path $licenses "mupdf/$relative"
            New-Item -ItemType Directory -Force (Split-Path -Parent $target) | Out-Null
            Copy-Item -LiteralPath (Join-Path $mupdf $relative) -Destination $target
        }
        Get-ChildItem -LiteralPath (Join-Path $vendor 'rust') -Directory | ForEach-Object {
            $crate = $_.Name
            Get-ChildItem -LiteralPath $_.FullName -File |
                Where-Object { $_.Name -match '^(licen[cs]e|copying|notice)([._-].*)?$' } |
                ForEach-Object {
                    $folder = Join-Path $licenses "rust/$crate"
                    New-Item -ItemType Directory -Force $folder | Out-Null
                    Copy-Item -LiteralPath $_.FullName -Destination $folder
                }
        }

        # Explorer can show an empty ZIP if tar stores the root as "./".
        # ZipFile writes paths relative to each directory and includes dotfiles.
        $windowsZip = Join-Path $stage.FullName 'SetsunaWindowsX64.zip'
        $sourceZip = Join-Path $stage.FullName 'SetsunaSource.zip'
        [IO.Compression.ZipFile]::CreateFromDirectory($binary, $windowsZip)
        [IO.Compression.ZipFile]::CreateFromDirectory($source, $sourceZip)
        Move-Item -LiteralPath $windowsZip, $sourceZip -Destination $out -Force
    } finally {
        Remove-Item -LiteralPath $stage.FullName -Recurse -Force
    }
} finally {
    Pop-Location
}
