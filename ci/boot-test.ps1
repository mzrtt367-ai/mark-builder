<#
  Boots an ISO under QEMU with software emulation and captures the emulated
  VGA to a numbered series of PPM frames.

  No KVM, no nested virtualization: -accel tcg only, so this runs on a stock
  GitHub windows-latest runner.
#>
param(
  [Parameter(Mandatory = $true)][string]$IsoPath,
  [Parameter(Mandatory = $true)][string]$OutDir,
  [int]$CaptureMinutes = 20,
  [int]$FrameSeconds = 15,
  [int]$MemoryMb = 3000,
  [int]$MonitorPort = 5555
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path $IsoPath)) { throw "ISO not found: $IsoPath" }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$log = Join-Path $OutDir 'boot-test.log'
$serial = Join-Path $OutDir 'serial.log'

function Log([string]$msg) {
  $line = "{0} {1}" -f (Get-Date).ToString('HH:mm:ss'), $msg
  Write-Host $line
  Add-Content -Path $log -Value $line
}

$qemu = (Get-Command qemu-system-x86_64.exe -ErrorAction SilentlyContinue).Source
if (-not $qemu) { throw "qemu-system-x86_64.exe not on PATH" }
Log "qemu: $qemu"
Log "iso:  $IsoPath ($([math]::Round((Get-Item $IsoPath).Length / 1GB, 2)) GB)"

$qemuArgs = @(
  '-accel', 'tcg',
  '-m', "$MemoryMb",
  '-smp', '2',
  '-vga', 'std',
  '-cdrom', $IsoPath,
  '-boot', 'd',
  '-display', 'none',
  '-nic', 'none',
  '-monitor', "tcp:127.0.0.1:$MonitorPort,server,nowait",
  '-serial', "file:$serial"
)
Log "args: $($qemuArgs -join ' ')"

$proc = Start-Process -FilePath $qemu -ArgumentList $qemuArgs -PassThru -NoNewWindow
Log "qemu pid $($proc.Id)"

# wait for the monitor socket
$client = $null
for ($i = 0; $i -lt 60; $i++) {
  try {
    $client = New-Object System.Net.Sockets.TcpClient
    $client.Connect('127.0.0.1', $MonitorPort)
    break
  } catch {
    Start-Sleep -Seconds 1
  }
}
if (-not $client -or -not $client.Connected) {
  Log "ERROR: monitor socket never came up"
  if (-not $proc.HasExited) { $proc.Kill() }
  exit 1
}
Log "monitor connected"

$stream = $client.GetStream()
$writer = New-Object System.IO.StreamWriter($stream)
$writer.AutoFlush = $true
$reader = New-Object System.IO.StreamReader($stream)

function Send-Monitor([string]$cmd) {
  $writer.WriteLine($cmd)
  Start-Sleep -Milliseconds 250
}

$total = [int](($CaptureMinutes * 60) / $FrameSeconds)
Log "capturing $total frames, one every $FrameSeconds s"

$prevHash = ''
$kept = 0
$dropped = 0
for ($n = 0; $n -lt $total; $n++) {
  $file = Join-Path $OutDir ("frame_{0:d3}.ppm" -f $n)
  $arg = $file
  if ($arg -match ' ') { $arg = '"' + $arg + '"' }
  Send-Monitor "screendump $arg"
  if ($proc.HasExited) {
    Log "qemu exited early with code $($proc.ExitCode) after frame $n"
    break
  }
  # give qemu a moment to write the frame before hashing it
  Start-Sleep -Seconds 1
  if (Test-Path $file) {
    $h = (Get-FileHash $file -Algorithm SHA256).Hash
    if ($h -eq $prevHash) {
      Remove-Item $file -Force
      $dropped++
    } else {
      $prevHash = $h
      $kept++
    }
  }
  $rest = $FrameSeconds - 1
  if ($rest -gt 0) { Start-Sleep -Seconds $rest }
}

Log "stopping qemu"
try { Send-Monitor 'quit' } catch { }
Start-Sleep -Seconds 2
if (-not $proc.HasExited) { $proc.Kill() }
try { $client.Close() } catch { }

$frames = @(Get-ChildItem -Path $OutDir -Filter 'frame_*.ppm')
Log "frames kept: $kept (dropped $dropped unchanged)"
if ($frames.Count -eq 0) {
  Log "ERROR: no frames captured"
  exit 1
}
