# restore.ps1 -- put userdata's tail back exactly as it was before try60.
#
# Needs the same loader booted (fastboot devices shows xnuloader) and the backup made by try60.ps1:
#   C:\Users\Admin\miro\try60\backup\bkNNNN.bin   the pieces that were not all zeroes
#   C:\Users\Admin\miro\try60\backup\pieces.txt   which pieces those are
#
# The pieces that were zeroes are written back as zeroes, so the range ends up byte for byte what
# it was.  This is also the way back if a later Android boot overwrote part of the volume.

$ErrorActionPreference = "Stop"
$fb   = "C:\Users\Admin\platform-tools\fastboot.exe"
$root = "C:\Users\Admin\miro\try60"
$bk   = Join-Path $root "backup"
$tmp  = Join-Path $root "tmp"
$chunk = 4194304
$blocks = "144680"
$pieces = 1298

New-Item -ItemType Directory -Force $tmp | Out-Null
$keep = (Get-Content (Join-Path $bk "pieces.txt") -Raw).Trim() -split "\s+"
$keep = $keep | Where-Object { $_ -ne "" }

$o = & $fb oem ("diskprobe " + $blocks) 2>&1 | Out-String
if ($o -notmatch "OKAY") { Write-Host ("diskprobe refused: " + $o); exit 1 }
$o = & $fb oem ("diskrewind") 2>&1 | Out-String
if ($o -notmatch "OKAY") { Write-Host ("diskrewind refused: " + $o); exit 1 }
$o = & $fb oem ("diskwrite") 2>&1 | Out-String
if ($o -notmatch "lands in the volume") { Write-Host ("diskwrite did not arm: " + $o); exit 1 }

$zero = New-Object byte[] $chunk
[System.IO.File]::WriteAllBytes((Join-Path $tmp "z.bin"), $zero)
# the range is not a whole number of 4 MiB pieces: the last one is 640 blocks
$lastlen = (1328768 % 1024) * 4096
if ($lastlen -eq 0) { $lastlen = $chunk }
[System.IO.File]::WriteAllBytes((Join-Path $tmp "zlast.bin"), (New-Object byte[] $lastlen))

# every piece in order: the kept ones from backup\, the rest as zeroes
$n = 0
for ($i = 0; $i -lt $pieces; $i++) {
    $tag = "{0:d4}" -f $i
    $last = ($i -eq ($pieces - 1))
    $src = Join-Path $tmp "z.bin"
    if ($last) { $src = Join-Path $tmp "zlast.bin" }
    if ($keep -contains $tag) { $src = Join-Path $bk ("bk" + $tag + ".bin") }
    $o = & $fb stage $src 2>&1 | Out-String
    if ($o -notmatch "OKAY") { Write-Host ("stage refused at piece " + $i + ": " + $o); exit 1 }
    $n++
    if (($n % 64) -eq 0) { Write-Host ($n.ToString() + "/" + $pieces) }
}
& $fb oem ("diskwrite end") | Out-Null
Write-Host "the range is back to what userdata held before try60"
