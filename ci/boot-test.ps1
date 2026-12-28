<#
  Boots an ISO under QEMU with software emulation and captures the emulated
  VGA to a numbered series of frames.

  No KVM, no nested virtualization: -accel tcg only, so this runs on a stock
  GitHub windows-latest runner.

  Frames are written as PNG by default: QEMU writes PNG natively (7.1 and later)
  and it is a few hundred KB per frame instead of the 2.7 MB of a raw PPM, which
  is what filled the disk and made two captures hang silently. If this QEMU has
  no PNG support the script notices on the first frame and falls back to PPM.

  The capture stops itself, with a message and the free-space figure, when frames
  stop appearing or the output drive runs low. It never sits waiting on a dead
  QEMU until the job timeout.
#>
param(
  [Parameter(Mandatory = $true)][string]$IsoPath,
  [Parameter(Mandatory = $true)][string]$OutDir,
  [int]$CaptureMinutes = 20,
  [int]$FrameSeconds = 15,
  [int]$FrameDelayMs = 0,
  [string]$FrameFormat = 'png',
  [int]$LoginAtSeconds = 0,
  [string]$Password = '',
  [switch]$KeepUnchanged,
  [int]$MemoryMb = 3000,
  [int]$Cpus = 3,
  [string]$Vga = 'std',
  [int]$MonitorPort = 5555,
  [string]$Kernel = '',
  [string]$Initrd = '',
  [string]$Append = '',
  [int]$CapturePort = 0,
  [string]$ReceiveDir = ''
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

function Free-GB([string]$path) {
  try {
    $d = (Split-Path -Qualifier (Resolve-Path $path).Path).TrimEnd(':')
    return [math]::Round((Get-PSDrive -Name $d).Free / 1GB, 2)
  } catch { return -1 }
}

$qemu = (Get-Command qemu-system-x86_64.exe -ErrorAction SilentlyContinue).Source
if (-not $qemu) { throw "qemu-system-x86_64.exe not on PATH" }
Log "qemu: $qemu"
Log "iso:  $IsoPath ($([math]::Round((Get-Item $IsoPath).Length / 1GB, 2)) GB)"

$qemuArgs = @(
  '-accel', 'tcg',
  '-m', "$MemoryMb",
  '-smp', "$Cpus",
  '-vga', $Vga
)
# Direct kernel boot lets a candidate kernel or initrd be tried without rebuilding
# the ISO: the ISO stays attached so casper can find the squashfs on it.
if (-not [string]::IsNullOrWhiteSpace($Kernel)) {
  $qemuArgs += @('-kernel', $Kernel)
  if (-not [string]::IsNullOrWhiteSpace($Initrd)) { $qemuArgs += @('-initrd', $Initrd) }
  if (-not [string]::IsNullOrWhiteSpace($Append)) { $qemuArgs += @('-append', $Append) }
}
# The guest only needs a network when it is asked to push its own screenshots out.
$nic = if ($CapturePort -gt 0) { 'user,model=e1000' } else { 'none' }
$qemuArgs += @(
  '-cdrom', $IsoPath,
  '-boot', 'd',
  '-display', 'none',
  '-nic', $nic,
  '-monitor', "tcp:127.0.0.1:$MonitorPort,server,nowait",
  '-serial', "file:$serial"
)
# Start-Process joins the argument list with spaces and quotes nothing, so an
# -append string with spaces in it has to be quoted here or qemu sees it as flags.
$argLine = ($qemuArgs | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
Log "args: $argLine"

$proc = Start-Process -FilePath $qemu -ArgumentList $argLine -PassThru -NoNewWindow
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

# A booted guest cannot show a Wayland desktop through an emulated VGA adapter, so
# the guest can also push its own screenshots here. It only does that when the
# kernel command line carries fox.capture=1; the receiver is harmless otherwise.
$recvJob = $null
if ($CapturePort -gt 0 -and -not [string]::IsNullOrWhiteSpace($ReceiveDir)) {
  New-Item -ItemType Directory -Force -Path $ReceiveDir | Out-Null
  $recvJob = Start-Job -ArgumentList $CapturePort, $ReceiveDir -ScriptBlock {
    param($Port, $Dir)
    $l = New-Object System.Net.HttpListener
    $l.Prefixes.Add("http://+:$Port/")
    $l.Start()
    while ($l.IsListening) {
      try { $ctx = $l.GetContext() } catch { break }
      $name = $ctx.Request.Headers['X-Fox-Name']
      if ([string]::IsNullOrWhiteSpace($name)) { $name = "upload-$(Get-Date -Format HHmmss).bin" }
      $name = Split-Path $name -Leaf
      $path = Join-Path $Dir $name
      $fs = [IO.File]::Create($path)
      try { $ctx.Request.InputStream.CopyTo($fs) } finally { $fs.Close() }
      $ctx.Response.StatusCode = 200
      $ctx.Response.Close()
      Add-Content -Path (Join-Path $Dir 'received.log') -Value "$name $((Get-Item $path).Length)"
    }
  }
  Log "guest capture receiver on port $CapturePort, saving to $ReceiveDir"
}

$stream = $client.GetStream()
$writer = New-Object System.IO.StreamWriter($stream)
$writer.AutoFlush = $true
$reader = New-Object System.IO.StreamReader($stream)

function Send-Monitor([string]$cmd) {
  $writer.WriteLine($cmd)
  Start-Sleep -Milliseconds 250
}

$delayMs = if ($FrameDelayMs -gt 0) { $FrameDelayMs } else { $FrameSeconds * 1000 }
$total = [int](($CaptureMinutes * 60 * 1000) / $delayMs)
$ext = if ($FrameFormat -eq 'ppm') { 'ppm' } else { 'png' }
Log "capturing up to $total frames, one every $delayMs ms, as $ext"
Log "free space on the output drive: $(Free-GB $OutDir) GB"

function Send-Key([string]$k) {
  Send-Monitor "sendkey $k"
  Start-Sleep -Milliseconds 60
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$prevHash = ''
$kept = 0
$dropped = 0
$missing = 0
$loggedIn = $false
$fmtChecked = $false
$abort = ''
for ($n = 0; $n -lt $total; $n++) {
  $file = Join-Path $OutDir ("frame_{0:d4}.{1}" -f $n, $ext)
  $arg = $file
  if ($arg -match ' ') { $arg = '"' + $arg + '"' }
  Send-Monitor "screendump $arg"
  if ($proc.HasExited) {
    Log "qemu exited early with code $($proc.ExitCode) after frame $n"
    break
  }
  Start-Sleep -Milliseconds 250

  if (-not (Test-Path $file)) {
    # screendump wrote nothing. On a full disk QEMU says nothing and the file simply
    # never appears, which is exactly how the last two runs hung. Count it, and stop.
    $missing++
    if ($missing -ge 40) {
      $abort = "no frame written for $missing attempts (about $([int]($missing * $delayMs / 1000)) s)"
      Log "ERROR: $abort"
      Log "ERROR: free space on the output drive: $(Free-GB $OutDir) GB"
      Log "ERROR: last frame written was frame $($n - $missing)"
      break
    }
  } else {
    $missing = 0
    if (-not $fmtChecked) {
      # If this QEMU has no PNG support it still writes a PPM into the .png name.
      # Read the magic and switch the whole run to the format it actually produces.
      $head = [IO.File]::ReadAllBytes($file)[0..7]
      $isPng = ($head[0] -eq 0x89 -and $head[1] -eq 0x50 -and $head[2] -eq 0x4E -and $head[3] -eq 0x47)
      if ($ext -eq 'png' -and -not $isPng) {
        Log "WARNING: screendump is not writing PNG on this QEMU, switching to PPM frames"
        $moved = Join-Path $OutDir ("frame_{0:d4}.ppm" -f $n)
        Move-Item -Force $file $moved
        $file = $moved
        $ext = 'ppm'
      } else {
        Log "frame format: $ext"
      }
      $fmtChecked = $true
    }
    if (-not $KeepUnchanged) {
      $h = (Get-FileHash $file -Algorithm SHA256).Hash
      if ($h -eq $prevHash) { Remove-Item $file -Force; $dropped++ } else { $prevHash = $h; $kept++ }
    } else { $kept++ }
  }

  if ($n -gt 0 -and ($n % 60) -eq 0) {
    $free = Free-GB $OutDir
    Log "frame $n of $total  free on the output drive: $free GB"
    if ($free -ge 0 -and $free -lt 0.2) {
      $abort = "the output drive is down to $free GB"
      Log "ERROR: $abort, stopping before it fills"
      break
    }
  }

  if (-not $loggedIn -and $LoginAtSeconds -gt 0 -and $sw.Elapsed.TotalSeconds -ge $LoginAtSeconds) {
    Log "typing the password at $([math]::Round($sw.Elapsed.TotalSeconds)) s"
    foreach ($ch in $Password.ToCharArray()) {
      $key = switch ($ch) {
        '0' { '0' }; '1' { '1' }; '2' { '2' }; '3' { '3' }; '4' { '4' }
        '5' { '5' }; '6' { '6' }; '7' { '7' }; '8' { '8' }; '9' { '9' }
        default { $null }
      }
      if ($key) { Send-Key $key }
    }
    Send-Key 'ret'
    $loggedIn = $true
    Log "password sent"
  }

  $elapsed = $sw.Elapsed.TotalMilliseconds
  $target = ($n + 1) * $delayMs
  $wait = [int]($target - $elapsed - 250)
  if ($wait -gt 0) { Start-Sleep -Milliseconds $wait }
}

Log "stopping qemu"
try { Send-Monitor 'quit' } catch { }
Start-Sleep -Seconds 2
if (-not $proc.HasExited) { $proc.Kill() }
try { $client.Close() } catch { }

if ($recvJob) {
  Stop-Job $recvJob -ErrorAction SilentlyContinue
  Receive-Job $recvJob -ErrorAction SilentlyContinue | Out-Null
  Remove-Job $recvJob -Force -ErrorAction SilentlyContinue
  $got = @(Get-ChildItem -Path $ReceiveDir -File -ErrorAction SilentlyContinue)
  Log "guest pushed $($got.Count) files"
}

$frames = @(Get-ChildItem -Path $OutDir -Filter 'frame_*')
$bytes = ($frames | Measure-Object Length -Sum).Sum
Log "frames kept: $($frames.Count) ($kept kept, $dropped dropped unchanged)  $([math]::Round($bytes/1MB,1)) MB"
Log "free space at the end: $(Free-GB $OutDir) GB"
Log "wall clock: $([math]::Round($sw.Elapsed.TotalSeconds)) s"
if (-not [string]::IsNullOrWhiteSpace($abort)) {
  Log "ERROR: capture aborted: $abort"
  exit 1
}
if ($frames.Count -eq 0) {
  Log "ERROR: no frames captured"
  exit 1
}
