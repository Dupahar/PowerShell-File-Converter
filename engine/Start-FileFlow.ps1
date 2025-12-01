# =====================================================================
# FileFlow – Automatic PDF <-> DOCX + PPTX + IMAGE converter with OCR
# =====================================================================

# ---------- 1. Load config ----------
$configPath = Join-Path $PSScriptRoot "..\config.json"
if (-not (Test-Path $configPath)) {
    Write-Host "Config file not found: $configPath"
    exit 1
}

$config = Get-Content $configPath | ConvertFrom-Json

$watchFolder           = $config.watchFolder
$logFile               = $config.logFile
$libreOfficePath       = $config.libreOfficePath

$pdfToDocxOutputFolder = $config.pdfToDocxOutputFolder
$processedPdfFolder    = $config.processedPdfFolder
$processedDocxFolder   = $config.processedDocxFolder
$failedFolder          = $config.failedFolder

$scanInterval          = $config.scanIntervalSec

# ---------- 2. Ensure folders exist ----------
$folders = @(
    $watchFolder,
    $pdfToDocxOutputFolder,
    $processedPdfFolder,
    $processedDocxFolder,
    $failedFolder,
    (Split-Path $logFile -Parent)
) | Where-Object { $_ -and ($_ -ne "") }

foreach ($folder in $folders) {
    if (-not (Test-Path $folder)) {
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
    }
}

# ---------- 3. Logging helper ----------
function Write-Log {
    param(
        [string]$Level,
        [string]$Message
    )
    $ts   = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
    $line = "$ts - [$Level] $Message"
    $line | Out-File -FilePath $logFile -Append -Encoding utf8
    Write-Host $line
}

Write-Log "INFO"  "======================================================="
Write-Log "INFO"  "FileFlow Activated. Monitoring '$watchFolder'."
Write-Log "INFO"  "LibreOffice path: $libreOfficePath"
Write-Log "INFO"  "PDF->DOCX output: $pdfToDocxOutputFolder"
Write-Log "INFO"  "Processed PDFs: $processedPdfFolder"
Write-Log "INFO"  "Processed DOCX/PPTX PDFs: $processedDocxFolder"
Write-Log "INFO"  "Failed folder: $failedFolder"

# Path to helper Python script for PDF->DOCX
$pdf2docxScript = Join-Path $PSScriptRoot "pdf2docx_run.py"

# ---------- 4. Main loop ----------
while ($true) {

    $files = Get-ChildItem -Path $watchFolder -File -ErrorAction SilentlyContinue

    if (-not $files) {
        Start-Sleep -Seconds $scanInterval
        continue
    }

    foreach ($f in $files) {
        $full = $f.FullName
        $ext  = $f.Extension.ToLower()
        $base = $f.BaseName

        try {

            # ======================================================
            # A) PDF  -> DOCX  (with OCR)
            # ======================================================
            if ($ext -eq ".pdf") {

                Write-Log "INFO" "Detected PDF '$($f.Name)' -> Running OCR."

                $ocrTemp = Join-Path $watchFolder "ocr_temp.pdf"

                # Clean temp if exists
                if (Test-Path $ocrTemp) { Remove-Item -Force $ocrTemp -ErrorAction SilentlyContinue }

                # Run ocrmypdf exactly as we tested
                Write-Log "INFO" "OCR Running..."
                ocrmypdf --force-ocr --output-type pdf "$full" "$ocrTemp"
                $ocrExit = $LASTEXITCODE
                Write-Log "DEBUG" "OCR exit code: $ocrExit"

                if ($ocrExit -ne 0 -or -not (Test-Path $ocrTemp)) {
                    Write-Log "ERROR" "OCR FAILED for '$($f.Name)'; moving to FAILED."
                    Move-Item -Force "$full" (Join-Path $failedFolder $f.Name)
                    continue
                }

                Write-Log "INFO" "OCR Success -> Converting PDF -> DOCX"

                $outDocx = Join-Path $pdfToDocxOutputFolder "$base.docx"

                # Run helper Python script
                python "$pdf2docxScript" "$ocrTemp" "$outDocx"
                $pdf2docxExit = $LASTEXITCODE
                Write-Log "DEBUG" "pdf2docx exit code: $pdf2docxExit"

                if ($pdf2docxExit -eq 0 -and (Test-Path $outDocx)) {
                    Write-Log "INFO" "PDF->DOCX done: $outDocx"
                    # Move original PDF to processed_pdfs
                    Move-Item -Force "$full" (Join-Path $processedPdfFolder $f.Name)
                }
                else {
                    Write-Log "ERROR" "PDF->DOCX FAILED for '$($f.Name)'; moving to FAILED."
                    Move-Item -Force "$full" (Join-Path $failedFolder $f.Name)
                }

                # Clean temp OCR file
                if (Test-Path $ocrTemp) { Remove-Item -Force $ocrTemp -ErrorAction SilentlyContinue }
            }

            # ======================================================
            # B) DOCX  -> PDF  (LibreOffice)
            # ======================================================
            elseif ($ext -eq ".docx") {

                Write-Log "INFO" "Detected DOCX '$($f.Name)' -> Converting to PDF"

                $outPdf = Join-Path $processedDocxFolder ($base + ".pdf")
                if (Test-Path $outPdf) { Remove-Item -Force $outPdf -ErrorAction SilentlyContinue }

                # Use EXACT command that worked manually:
                & "$libreOfficePath" --headless --invisible --nologo --norestore `
                    --convert-to pdf "$full" --outdir "$processedDocxFolder"

                # Give LibreOffice a moment to write the file
                Start-Sleep -Seconds 3

                if (Test-Path $outPdf) {
                    Write-Log "INFO" "DOCX→PDF SUCCESS: $outPdf"
                    # Move original DOCX out of watch folder (optional: to processed_docx)
                    Move-Item -Force "$full" (Join-Path $processedDocxFolder $f.Name)
                }
                else {
                    Write-Log "ERROR" "DOCX→PDF FAILED for '$($f.Name)' -> Moving to FAILED"
                    Move-Item -Force "$full" (Join-Path $failedFolder $f.Name)
                }
            }

            # ======================================================
            # C) PPTX  -> PDF  (LibreOffice)
            # ======================================================
            elseif ($ext -eq ".pptx") {

                Write-Log "INFO" "Detected PPTX '$($f.Name)' -> Converting to PDF"

                $outPdf = Join-Path $processedDocxFolder ($base + ".pdf")
                if (Test-Path $outPdf) { Remove-Item -Force $outPdf -ErrorAction SilentlyContinue }

                & "$libreOfficePath" --headless --invisible --nologo --norestore `
                    --convert-to pdf "$full" --outdir "$processedDocxFolder"

                Start-Sleep -Seconds 3

                if (Test-Path $outPdf) {
                    Write-Log "INFO" "PPTX→PDF SUCCESS: $outPdf"
                    Move-Item -Force "$full" (Join-Path $processedDocxFolder $f.Name)
                }
                else {
                    Write-Log "ERROR" "PPTX→PDF FAILED for '$($f.Name)' -> Moving to FAILED"
                    Move-Item -Force "$full" (Join-Path $failedFolder $f.Name)
                }
            }

            # ======================================================
            # D) IMAGE -> PDF (via ocrmypdf image support)
            # ======================================================
            elseif ($ext -in @(".png", ".jpg", ".jpeg", ".tif", ".tiff")) {

                Write-Log "INFO" "Detected IMAGE '$($f.Name)' -> Converting to PDF"

                $outPdf = Join-Path $processedPdfFolder ($base + ".pdf")
                if (Test-Path $outPdf) { Remove-Item -Force $outPdf -ErrorAction SilentlyContinue }

                # ocrmypdf can take image input directly
                ocrmypdf --force-ocr --output-type pdf "$full" "$outPdf"
                $imgExit = $LASTEXITCODE
                Write-Log "DEBUG" "Image OCR/convert exit code: $imgExit"

                if ($imgExit -eq 0 -and (Test-Path $outPdf)) {
                    Write-Log "INFO" "IMAGE→PDF SUCCESS: $outPdf"
                    Move-Item -Force "$full" (Join-Path $processedPdfFolder $f.Name)
                }
                else {
                    Write-Log "ERROR" "Image→PDF FAILED for '$($f.Name)' -> Moving to FAILED"
                    Move-Item -Force "$full" (Join-Path $failedFolder $f.Name)
                }
            }

            # ======================================================
            # E) Unsupported types
            # ======================================================
            else {
                Write-Log "INFO" "Ignoring unsupported file type '$($f.Name)'"
            }

        }
        catch {
            Write-Log "ERROR" "Unexpected error for '$($f.Name)': $_"
            try {
                Move-Item -Force "$full" (Join-Path $failedFolder $f.Name)
            } catch {}
        }
    }

    Write-Log "INFO" "Scan finished. Sleeping $scanInterval seconds."
    Start-Sleep -Seconds $scanInterval
}
