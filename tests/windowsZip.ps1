[CmdletBinding()]
param([string] $Directory = 'target/distribution')

$ErrorActionPreference = 'Stop'
if ($IsWindows) { $shell = New-Object -ComObject Shell.Application }

function Test-DistributionZip([string] $Name, [string[]] $RequiredFiles) {
    $path = (Resolve-Path -LiteralPath (Join-Path $Directory $Name)).Path
    $zip = [IO.Compression.ZipFile]::OpenRead($path)
    try {
        foreach ($entry in $zip.Entries) {
            # Reject literal "." and ".." path components, but keep .cargo and .github.
            if ($entry.FullName -match '(^|/)\.{1,2}(/|$)|^/|//|\\|^[a-z]:') {
                throw "Invalid Windows ZIP path '$($entry.FullName)' in $Name."
            }
        }
        foreach ($file in $RequiredFiles) {
            $entry = $zip.GetEntry($file)
            if ($null -eq $entry -or $entry.Length -eq 0) {
                throw "Expected a non-empty $file in $Name."
            }
        }
    } finally { $zip.Dispose() }

    # Successful extraction with tar alone does not guarantee Explorer can list the ZIP.
    if ($IsWindows) {
        $folder = $shell.NameSpace($path)
        if ($null -eq $folder -or $folder.Items().Count -eq 0) {
            throw "Windows Explorer cannot list the contents of $Name."
        }
    }
}

Test-DistributionZip 'SetsunaWindowsX64.zip' @(
    'Setsuna.exe', 'LICENSE', 'THIRD-PARTY-NOTICES.md', 'signingGuide.md', 'licenses/mupdf/COPYING'
)
Test-DistributionZip 'SetsunaSource.zip' @(
    'Cargo.toml', 'Cargo.lock', '.cargo/config.toml', '.github/workflows/windows.yml', 'src/main.rs'
)
