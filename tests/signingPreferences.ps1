function Select-TestPfx([Diagnostics.Process]$Viewer, [IntPtr]$Window, $Identity, [bool]$Remember) {
    [SumiSmoke]::Click($Window, 132)
    $filePicker = Wait-Dialog $Viewer.Id 'Open a PFX file for signing'
    [SumiSmoke]::SetFileName($filePicker, $Identity.Path)
    $prompt = Wait-Dialog $Viewer.Id 'PFX password'
    [SumiSmoke]::PasswordPreference($prompt, $Remember)
    [SumiSmoke]::EnterTestPassword($prompt, $Identity.Password)
    Wait-SignatureState $Window "Signer: $($Identity.Name)" $true $true
}

function Wait-WatermarkButton([IntPtr]$Window, [bool]$Custom) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $labels = if ($Custom) {
        @('Choose watermark (custom image)', 'Signature appearance (custom watermark)')
    } else {
        @('Choose watermark (default)', 'Signature appearance (default watermark)')
    }
    do {
        if ([SumiSmoke]::IsWindowEnabled($Window) -and [ReadingProbe]::ControlName($Window, 128) -in $labels) { return }
        Start-Sleep -Milliseconds 40
    } while ($timer.ElapsedMilliseconds -lt 10000)
    throw 'The watermark menu did not save the expected choice.'
}

function Assert-GuiSignature([string]$OutputPdf, [string]$Thumbprint, [string]$Watermark, [string]$SignatureImage) {
    # Verify the actual CMS signature and its signer using the PDF's signed byte ranges.
    $bytes = [IO.File]::ReadAllBytes($OutputPdf)
    $pdf = [Text.Encoding]::Latin1.GetString($bytes)
    $image = [regex]::Match($pdf, '/Watermark\s+(\d+)\s+(\d+)\s+R')
    if ($image.Success -ne ($Watermark -ne 'builtin')) {
        throw "Unexpected signature watermark in $OutputPdf."
    }
    if ($image.Success) {
        $objectPattern = "(?ms)^$($image.Groups[1].Value) $($image.Groups[2].Value) obj\s*<<(.*?)>>\s*stream"
        $dict = [regex]::Match($pdf, $objectPattern).Groups[1].Value
        $width = [int][regex]::Match($dict, '/Width\s+(\d+)').Groups[1].Value
        $height = [int][regex]::Match($dict, '/Height\s+(\d+)').Groups[1].Value
        if (($Watermark -eq 'png' -and ($width -ne 17 -or $height -ne 9)) -or
            ($Watermark -eq 'pdf' -and ($height -le 9 -or $width -ne 2 * $height))) {
            throw "Wrong image for the selected $Watermark watermark ($width x $height)."
        }
    }
    $left = [regex]::Match($pdf, '/SignatureImage\s+(\d+)\s+(\d+)\s+R')
    if ($left.Success -ne ($SignatureImage -ne 'none')) {
        throw "Unexpected signature image in $OutputPdf."
    }
    if ($left.Success) {
        $objectPattern = "(?ms)^$($left.Groups[1].Value) $($left.Groups[2].Value) obj\s*<<(.*?)>>\s*stream"
        $dict = [regex]::Match($pdf, $objectPattern).Groups[1].Value
        $width = [int][regex]::Match($dict, '/Width\s+(\d+)').Groups[1].Value
        $height = [int][regex]::Match($dict, '/Height\s+(\d+)').Groups[1].Value
        $alpha = $dict -match '/SMask\b'
        if (($SignatureImage -eq 'png' -and ($width -ne 19 -or $height -ne 7 -or !$alpha)) -or
            ($SignatureImage -eq 'jpeg' -and ($width -ne 16 -or $height -ne 8 -or $alpha))) {
            throw "Wrong signature image in $OutputPdf ($width x $height, alpha $alpha)."
        }
    }
    $range = [regex]::Match($pdf, '/ByteRange\s*\[\s*0\s+(\d+)\s+(\d+)\s+(\d+)\s*\]')
    if (!$range.Success) { throw 'No signature byte range in the GUI output.' }
    $prefix = [int]$range.Groups[1].Value
    $suffix = [int]$range.Groups[2].Value
    $tail = [int]$range.Groups[3].Value
    if ($prefix -ge $suffix -or $suffix + $tail -ne $bytes.Length -or $pdf[$prefix] -ne '<' -or $pdf[$suffix - 1] -ne '>') {
        throw 'The signature byte range does not cover the GUI output.'
    }
    $signed = [byte[]]::new($prefix + $tail)
    [Array]::Copy($bytes, $signed, $prefix)
    [Array]::Copy($bytes, $suffix, $signed, $prefix, $tail)
    $cms = [Security.Cryptography.Pkcs.SignedCms]::new([Security.Cryptography.Pkcs.ContentInfo]::new($signed), $true)
    $padded = [Convert]::FromHexString($pdf.Substring($prefix + 1, $suffix - $prefix - 2))
    $reader = [System.Formats.Asn1.AsnReader]::new($padded, [System.Formats.Asn1.AsnEncodingRules]::BER)
    $cms.Decode($reader.ReadEncodedValue().ToArray())
    $cms.CheckSignature($true)
    if ($cms.SignerInfos.Count -ne 1 -or $cms.SignerInfos[0].Certificate.Thumbprint -ne $Thumbprint) {
        throw "Unexpected PFX signer in $OutputPdf."
    }
}

function Test-DrawnSignature([string]$ExecutablePath, [string]$ProfileDirectory, [string]$Folder, $Identity) {
    # Reuse the previous launch's PFX and artwork. This PDF has no form fields.
    $original = Join-Path $Folder '申請書.v2.pdf'
    $taken = Join-Path $Folder '申請書.v2-signed.pdf'
    $output = Join-Path $Folder '申請書.v2-signed-2.pdf'
    Write-ReadingPdf $original 2
    Copy-Item -LiteralPath $original -Destination $taken
    $before = (Get-FileHash -LiteralPath $original).Hash
    $viewer = Start-SmokeViewer $ExecutablePath $ProfileDirectory @($original)
    try {
        $window = Wait-Page $viewer '申請書.v2.pdf' '1 / 2' ([Diagnostics.Stopwatch]::StartNew()) -Quiet
        $baseline = $viewer.WorkingSet64
        $timer = [Diagnostics.Stopwatch]::StartNew()
        [SumiSmoke]::Click($window, 107)
        Wait-SignatureState $window 'Drag from corner to corner' $false $true -PollMs 5
        $drawMs = $timer.Elapsed.TotalMilliseconds
        if ([SumiSmoke]::IsWindowVisible([SumiSmoke]::GetDlgItem($window, 147))) {
            throw 'Sign and save appeared before placing a box.'
        }
        $timer.Restart()
        [SumiSmoke]::DragOnPage($window, 612, 792, 0.45, 0.86, 0.95, 0.99)
        while (![SumiSmoke]::QuickSignReady($window) -and $timer.ElapsedMilliseconds -lt 5000) {
            [Threading.Thread]::Sleep(2)
        }
        $buttonMs = $timer.Elapsed.TotalMilliseconds
        if (![SumiSmoke]::QuickSignReady($window) -or (Test-Path -LiteralPath $output)) {
            throw 'Drawing must show a clickable button and wait for confirmation.'
        }
        Wait-SignatureState $window 'Drag to redraw' $true $true
        $timer.Restart()
        [SumiSmoke]::Click($window, 147)
        Wait-SavedCopy $window '申請書.v2-signed-2.pdf' $true
        [void](Wait-Page $viewer '申請書.v2-signed-2.pdf' '1 / 2' $timer -Quiet)
        # Observe the controls from a different process. These times include polling.
        Write-Host (("Quick signing (2 pages, remembered PFX, includes polling): draw ready {0:N1} ms, " +
            "drag to clickable button {1:N1} ms, save to signed tab {2:N1} ms, " +
            "initial / peak working set {3:N1} / {4:N1} MiB, EXE {5} bytes.") -f
            $drawMs, $buttonMs, $timer.Elapsed.TotalMilliseconds, ($baseline / 1048576),
            ($viewer.PeakWorkingSet64 / 1048576), (Get-Item -LiteralPath $ExecutablePath).Length)
        if ((Get-FileHash -LiteralPath $original).Hash -ne $before -or
            (Get-FileHash -LiteralPath $taken).Hash -ne $before) {
            throw 'Quick signing changed the original or an earlier signed copy.'
        }
        Assert-GuiSignature $output $Identity.Thumbprint 'png' 'png'
        if (!$viewer.CloseMainWindow() -or !$viewer.WaitForExit(5000) -or $viewer.ExitCode -ne 0) {
            throw 'Quick signing viewer did not close normally.'
        }
        Write-Host 'Verified a drawn signature, one-click save beside original, and no overwrites.'
    } finally {
        if (!$viewer.HasExited) { $viewer.Kill(); $viewer.WaitForExit() }
        $viewer.Dispose()
    }
}

function Test-SigningPreferences([string]$ExecutablePath, [string]$InputPdf, [string]$Folder, $Identity) {
    Add-Type -AssemblyName System.Security.Cryptography.Pkcs
    Add-Type -AssemblyName System.Drawing
    $profileDir = Join-Path $Folder 'PFX profile'
    $acrobatDirectory = Join-Path $profileDir 'Roaming/Adobe/Acrobat/DC/Security'
    [void][IO.Directory]::CreateDirectory($acrobatDirectory)
    $acrobatLogo = Join-Path $acrobatDirectory 'SignatureLogo.pdf'
    $drawing = "0 0.5 0.9 rg 10 10 90 30 re f`n"
    Write-PdfObjects $acrobatLogo @(
        '<< /Type /Catalog /Pages 2 0 R >>'
        '<< /Type /Pages /Count 1 /Kids [3 0 R] >>'
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 60] /Resources << >> /Contents 4 0 R >>'
        "<< /Length $($drawing.Length) >>`nstream`n${drawing}endstream"
    )
    $logo = Join-Path $Folder '背景 logo.png'
    $bitmap = [Drawing.Bitmap]::new(17, 9)
    try {
        $bitmap.SetPixel(5, 4, [Drawing.Color]::Red)
        $bitmap.Save($logo, [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
    $artworkFolder = Join-Path $Folder 'Signature artwork'
    [void][IO.Directory]::CreateDirectory($artworkFolder)
    $signaturePng = Join-Path $artworkFolder '手書きサイン.png'
    $signatureJpeg = Join-Path $artworkFolder 'SignatureImage.jpg'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'fixtures/SignatureImage.jpg') -Destination $signatureJpeg
    $signatureSetting = Join-Path $profileDir 'Setsuna/signatureImage.json'
    $bitmap = [Drawing.Bitmap]::new(19, 7)
    try {
        $bitmap.SetPixel(9, 3, [Drawing.Color]::Blue)
        $bitmap.Save($signaturePng, [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }

    foreach ($run in 1..4) {
        # Exercise the proposed filename after picking artwork in a different folder.
        $basename = "Preference test $run $([guid]::NewGuid().ToString('N'))"
        if ($run -eq 4) { $basename = "契約 & $basename" }
        $runPdf = Join-Path $Folder "$basename.pdf"
        $savedName = "$basename-signed.pdf"
        Copy-Item -LiteralPath $InputPdf -Destination $runPdf
        $viewer = Start-SmokeViewer $ExecutablePath $profileDir @($runPdf)
        try {
            $window = Wait-Page $viewer ([IO.Path]::GetFileName($runPdf)) '1 / 2' ([Diagnostics.Stopwatch]::StartNew()) -Quiet
            [SumiSmoke]::Click($window, 107)
            Wait-SignatureState $window 'The blue box shows the selected signature field' $true $true
            if ($run -eq 1) {
                Select-TestPfx $viewer $window $Identity $true
            } else {
                Wait-SignatureState $window "Signer: $($Identity.Name)" $true $true
            }
            Wait-WatermarkButton $window ($run -lt 4)
            $supportsImage = [ReadingProbe]::ControlName($window, 128).StartsWith('Signature appearance')
            $expectedImage = 'none'
            if ($supportsImage) {
                $expectedImage = @('png', 'png', 'jpeg', 'none')[$run - 1]
                if ($run -in 1, 3) {
                    [SumiSmoke]::PickWatermark($window, 4)
                    $path = if ($run -eq 1) { $signaturePng } else { $signatureJpeg }
                    $imageDialog = Wait-Dialog $viewer.Id 'Choose a PNG or JPEG signature image'
                    [SumiSmoke]::SetFileName($imageDialog, $path)
                    Wait-SignatureState $window "Signer: $($Identity.Name)" $true $true
                } elseif ($run -eq 4) {
                    if (!(Test-Path -LiteralPath $signatureSetting)) { throw 'The selected signature image was not remembered.' }
                    [SumiSmoke]::PickWatermark($window, 3)
                    $timer = [Diagnostics.Stopwatch]::StartNew()
                    while ((Test-Path -LiteralPath $signatureSetting) -and $timer.ElapsedMilliseconds -lt 5000) {
                        Start-Sleep -Milliseconds 40
                    }
                    if (Test-Path -LiteralPath $signatureSetting) { throw 'The signature image choice did not clear.' }
                }
            }
            [SumiSmoke]::Click($window, 129)
            if ($run -eq 4) {
                $prompt = Wait-Dialog $viewer.Id 'PFX password'
                [SumiSmoke]::PasswordPreference($prompt, $false)
                [SumiSmoke]::EnterTestPassword($prompt, $Identity.Password)
            }
            # After opting in, the saved PFX must reach Save without another password prompt.
            $dialog = Wait-Dialog $viewer.Id 'Save a signed copy'
            [SumiSmoke]::AcceptFileDialog($dialog)
            [void](Wait-Page $viewer $savedName '2 / 2' ([Diagnostics.Stopwatch]::StartNew()) -Quiet)
            if ([ReadingProbe]::TabCount($window) -ne 2 -or ![SumiSmoke]::IsWindowEnabled($window)) {
                throw 'The signed copy should be visible in its own tab without a confirmation dialog.'
            }
            if ([SumiSmoke]::IsWindowEnabled([SumiSmoke]::GetDlgItem($window, 108))) {
                throw 'The signed copy is offering to edit annotations.'
            }
            $copiedFile = $null
            if ([SumiSmoke]::GetDlgItem($window, 118) -ne [IntPtr]::Zero) {
                Wait-SavedCopy $window $savedName $true
                if ($run -eq 4) {
                    # Only exercise the live clipboard on a disposable CI runner.
                    if ($env:RUNNER_ENVIRONMENT -eq 'github-hosted') {
                        [SumiSmoke]::Click($window, 150)
                        $copiedFile = [ReadingProbe]::CopiedFile($window)
                    }
                    [SumiSmoke]::Click($window, 152)
                    $timer = [Diagnostics.Stopwatch]::StartNew()
                    while ([ReadingProbe]::TabCount($window) -ne 1 -and $timer.ElapsedMilliseconds -lt 5000) {
                        Start-Sleep -Milliseconds 25
                    }
                    if ([ReadingProbe]::TabCount($window) -ne 1 -or ![SumiSmoke]::ReadText($window).Contains($savedName)) {
                        throw 'Close original should leave the signed copy open.'
                    }
                }
            }
            $expectedWatermark = @('pdf', 'png', 'pdf', 'builtin')[$run - 1]
            if ($run -lt 4) {
                $original = [IO.Path]::GetFileName($runPdf)
                [ReadingProbe]::ClickTab($window, $original)
                [void](Wait-Page $viewer $original '2 / 2' ([Diagnostics.Stopwatch]::StartNew()) -Quiet)
                if ([SumiSmoke]::IsWindowVisible([SumiSmoke]::GetDlgItem($window, 150))) {
                    throw 'Saved-file actions followed the user into the original tab.'
                }
                [SumiSmoke]::Click($window, 107)
                Wait-SignatureState $window "Signer: $($Identity.Name)" $true $true
                if ($run -eq 3) {
                    [SumiSmoke]::PickWatermark($window, 0)
                    Wait-WatermarkButton $window $false
                    Select-TestPfx $viewer $window $Identity $false
                } else {
                    [SumiSmoke]::PickWatermark($window, $run)
                    $title = if ($run -eq 1) { 'Choose a PNG for the signature background' } else { 'Choose a single-page Acrobat watermark PDF' }
                    $path = if ($run -eq 1) { $logo } else { $acrobatLogo }
                    [SumiSmoke]::SetFileName((Wait-Dialog $viewer.Id $title), $path)
                    Wait-SignatureState $window "Signer: $($Identity.Name)" $true $true
                }
            }
            if (!$viewer.CloseMainWindow() -or !$viewer.WaitForExit(5000) -or $viewer.ExitCode -ne 0) {
                throw "Signing preference viewer $run did not close normally."
            }
            # The Windows dialog can keep a recently used directory. The saved
            # tab records the exact path the viewer opened after accepting it.
            $session = Get-Content -LiteralPath (Join-Path $profileDir 'Setsuna/session.json') -Raw | ConvertFrom-Json
            $signedPaths = @(foreach ($tab in $session.tabs) {
                $path = [string]::new([char[]][int[]]$tab.path.Windows)
                if ([IO.Path]::GetFileName($path) -ceq $savedName) { $path }
            })
            if ($signedPaths.Count -ne 1) { throw "Expected a saved tab for $savedName." }
            try {
                if ($copiedFile -and $copiedFile -ne $signedPaths[0]) {
                    throw "Copy file targeted the wrong PDF: $copiedFile"
                }
                Assert-GuiSignature $signedPaths[0] $Identity.Thumbprint $expectedWatermark $expectedImage
            }
            finally { Remove-Item -LiteralPath $signedPaths[0] }
            if ($run -eq 1) { Test-DrawnSignature $ExecutablePath $profileDir $Folder $Identity }
        } finally {
            if (!$viewer.HasExited) { $viewer.Kill(); $viewer.WaitForExit() }
            $viewer.Dispose()
        }
    }
    Write-Host 'Verified that saving opens the signed PDF at the signature page and keeps the original tab. Confirmed the PFX signer, password reuse and opt-out, Acrobat watermark discovery, and saved watermark choices across four GUI launches.'
    if ($supportsImage) { Write-Host 'Verified PNG and JPEG signature images, reuse across launches, and return to the certificate name.' }
}
