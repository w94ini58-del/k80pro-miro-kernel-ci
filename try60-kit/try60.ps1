# try60.ps1 -- the iOS root volume (5 GiB, the dyld shared cache inside it) into userdata's tail.
#
# Put everything here first:
#   C:\Users\Admin\miro\try60\Mu-miro-ios-try60.img
#   C:\Users\Admin\miro\try60\kit\b00.bin .. b20.bin        (64 x 4 MiB pieces each, b20 holds 18)
# Then, with the phone on and adb working:
#   powershell -ExecutionPolicy Bypass -File C:\Users\Admin\miro\try60\try60.ps1
#
# Phase 0  the phone into the loader
# Phase 1  oem diskprobe 144680   (1328768 blocks, the range's place is computed from userdata's end)
# Phase 2  the originals: every 4 MiB piece of the range is checked; only the pieces that are not
#          all zeroes are pulled to backup\ (a full 5 GiB copy is not needed, and free f2fs space is)
# Phase 3  the volume: 21 bundles, each split here into 4 MiB pieces and staged in order
# Phase 4  oem run and the log
#
# Restore, at any time, with the same loader booted:
#   fastboot oem diskprobe 144680
#   fastboot oem diskrewind
#   fastboot oem diskwrite
#   (stage backup\bkNNNN.bin for the pieces that exist, in order, skipping as recorded in backup\pieces.txt
#    -- see restore.ps1, which does exactly that)
#   fastboot oem diskwrite end

$ErrorActionPreference = "Stop"
$fb   = "C:\Users\Admin\platform-tools\fastboot.exe"
$adb  = "C:\Users\Admin\platform-tools\adb.exe"
$root = "C:\Users\Admin\miro\try60"
$img  = Join-Path $root "Mu-miro-ios-try60.img"
$kit  = Join-Path $root "kit"
$bk   = Join-Path $root "backup"
$tmp  = Join-Path $root "tmp"
$chunk = 4194304
$blocks = "144680"          # 1328768 blocks of 4096
$pieces = 1298              # ceil(1328768 / 1024)

New-Item -ItemType Directory -Force $bk  | Out-Null
New-Item -ItemType Directory -Force $tmp | Out-Null
$log = Join-Path $root "try60.log"
"=== try60 " + (Get-Date -Format o) | Out-File -Append -Encoding utf8 $log

function Note($s) {
    $line = (Get-Date -Format HH:mm:ss) + "  " + $s
    Write-Host $line
    $line | Out-File -Append -Encoding utf8 $log
}

# ---- 写盘前先点一遍包：少一个、短一字节都不许动手机 ---------------------------------------------
$bundles = @(Get-ChildItem $kit -Filter "b??.bin" | Sort-Object Name)
if ($bundles.Count -ne 21) {
    Note ("preflight: " + $bundles.Count + " bundles in " + $kit + " (21 expected): stop, nothing is touched")
    exit 1
}
$total = ($bundles | Measure-Object Length -Sum).Sum
if ($total -ne 5442633728) {
    Note ("preflight: the bundles hold " + $total + " bytes (5442633728 expected): stop, nothing is touched")
    exit 1
}
Note ("preflight: " + $bundles.Count + " bundles, " + $total + " bytes")

# ---- phase 0: into the loader -------------------------------------------------------------
Note "phase 0: adb reboot bootloader"
& $adb reboot bootloader | Out-Null
Start-Sleep -Seconds 8
Note "phase 0: fastboot boot $img"
& $fb boot $img | Out-Null
$ok = $false
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Seconds 2
    $d = & $fb devices 2>&1 | Out-String
    if ($d -match "xnuloader") { $ok = $true; break }
}
if (-not $ok) { Note "phase 0: the loader did not come up: stop"; exit 1 }
Note "phase 0: the loader is up"

# ---- phase 1: the range --------------------------------------------------------------------
$o = & $fb oem ("diskprobe " + $blocks) 2>&1 | Out-String
Note ("phase 1: " + ($o.Trim() -replace "`r`n", " | "))
if ($o -notmatch "OKAY") { Note "phase 1: diskprobe refused: stop"; exit 1 }

# ---- phase 2: the originals ----------------------------------------------------------------
$keep = New-Object System.Collections.Generic.List[string]
$kept = 0
$lastlen = (1328768 % 1024) * 4096
if ($lastlen -eq 0) { $lastlen = $chunk }
for ($i = 0; $i -lt $pieces; $i++) {
    $want = $chunk
    if ($i -eq ($pieces - 1)) { $want = $lastlen }
    $o = & $fb oem ("backupstat " + $i) 2>&1 | Out-String
    if ($o -match "zero") { continue }
    if ($o -notmatch "data") {
        Note ("phase 2: backupstat " + $i + " did not answer: " + ($o.Trim() -replace "`r`n", " | "))
        Note "phase 2: stop before anything is written"
        exit 1
    }
    $file = Join-Path $bk ("bk{0:d4}.bin" -f $i)
    & $fb oem ("dumpbackup " + $i) | Out-Null
    & $fb get_staged $file | Out-Null
    if ((Test-Path $file) -and ((Get-Item $file).Length -eq $want)) {
        $keep.Add(("{0:d4}" -f $i))
        $kept++
    } else {
        Note ("phase 2: piece " + $i + " did not come back whole: stop before anything is written")
        exit 1
    }
    if (($i % 64) -eq 0) { Note ("phase 2: " + $i + "/" + $pieces + " checked, " + $kept + " kept") }
}
$keep -join " " | Out-File -Encoding ascii (Join-Path $bk "pieces.txt")
Note ("phase 2: " + $kept + " of " + $pieces + " pieces kept in " + $bk)

# ---- phase 3: the volume -------------------------------------------------------------------
$o = & $fb oem ("diskrewind") 2>&1 | Out-String
$o = & $fb oem ("diskwrite") 2>&1 | Out-String
Note ("phase 3: " + ($o.Trim() -replace "`r`n", " | "))
if ($o -notmatch "lands in the volume") { Note "phase 3: diskwrite did not arm: stop"; exit 1 }

$sent = 0
$bundles = Get-ChildItem $kit -Filter "b??.bin" | Sort-Object Name
foreach ($b in $bundles) {
    Note ("phase 3: " + $b.Name + " (" + $b.Length + " bytes)")
    $fs = [System.IO.File]::OpenRead($b.FullName)
    $buf = New-Object byte[] $chunk
    while ($true) {
        $read = $fs.Read($buf, 0, $chunk)
        if ($read -le 0) { break }
        $out = New-Object byte[] $read
        [Array]::Copy($buf, $out, $read)
        [System.IO.File]::WriteAllBytes((Join-Path $tmp "c.bin"), $out)
        $o = & $fb stage (Join-Path $tmp "c.bin") 2>&1 | Out-String
        if ($o -notmatch "OKAY") { $fs.Close(); Note ("phase 3: stage refused at piece " + $sent + ": " + ($o.Trim())); exit 1 }
        $sent++
        if (($sent % 64) -eq 0) { Note ("phase 3: " + $sent + "/" + $pieces + " pieces written") }
    }
    $fs.Close()
}
# 21 个包必须一片不落地写完，再去 boot 一个半写的卷 ----------------------------------------------
if ($sent -ne $pieces) { Note ("phase 3: only " + $sent + "/" + $pieces + " pieces staged: stop"); exit 1 }
$o = & $fb oem ("diskwrite end") 2>&1 | Out-String
$o = & $fb oem ("diskstate") 2>&1 | Out-String
Note ("phase 3: " + ($o.Trim() -replace "`r`n", " | "))
# diskstate 报的是 loader 眼里真正落盘的块数：不是整卷就不许 oem run ------------------------------
if ($o -notmatch "144680 of 144680 blocks written") { Note "phase 3: diskstate is not the whole volume: stop"; exit 1 }

# ---- phase 4: boot it ----------------------------------------------------------------------
Note "phase 4: oem run"
$o = & $fb oem ("run") 2>&1 | Out-String
Note ("phase 4: " + ($o.Trim() -replace "`r`n", " | "))
for ($i = 0; $i -lt 15; $i++) { Start-Sleep -Seconds 20; Note ("phase 4: " + ((20 * ($i + 1))) + " s") }
& $fb oem ("log") | Out-Null
$out = Join-Path $root "t60.bin"
& $fb get_staged $out | Out-Null
Note ("phase 4: the log is in " + $out)
