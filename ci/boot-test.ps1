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
  # Type the password at the lock screen when serial.log says the session locked. This is the
  # only route that reaches a Wayland lock screen: sendkey injects at the emulated keyboard,
  # below the guest's input stack, so the locker cannot tell it from real hardware.
  [switch]$LockTypeOnSerial,
  [int]$LockTypeDelaySeconds = 5,
  [switch]$KeepUnchanged,
  [int]$MemoryMb = 3000,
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
  '-smp', '2',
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

function Read-SerialTail([string]$path, [int]$maxBytes = 4096) {
  # QEMU holds serial.log open for writing for the whole capture, so the reader must share
  # both read and write or the guest's next write fails. Nothing here may throw into the
  # capture loop, so every failure returns an empty string.
  try {
    $fs = [IO.File]::Open($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
      $len = $fs.Length
      $start = [Math]::Max([long]0, $len - $maxBytes)
      $fs.Position = $start
      $buf = New-Object byte[] ($len - $start)
      $read = $fs.Read($buf, 0, $buf.Length)
      return [Text.Encoding]::UTF8.GetString($buf, 0, $read)
    } finally { $fs.Dispose() }
  } catch { return '' }
}

function Send-Text([string]$text) {
  # QEMU's sendkey takes key names, so map the characters a password can hold. Anything
  # unmapped is skipped rather than typed as a wrong key.
  $named = @{
    ' ' = 'spc'; '!' = 'shift-1'; '@' = 'shift-2'; '#' = 'shift-3'; '$' = 'shift-4'
    '%' = 'shift-5'; '^' = 'shift-6'; '&' = 'shift-7'; '*' = 'shift-8'; '(' = 'shift-9'
    ')' = 'shift-0'; '-' = 'minus'; '_' = 'shift-minus'; '=' = 'equal'; '+' = 'shift-equal'
    '.' = 'dot'; ',' = 'comma'; '/' = 'slash'; '\' = 'backslash'; ';' = 'semicolon'
    ':' = 'shift-semicolon'; "'" = 'apostrophe'; '"' = 'shift-apostrophe'
    '[' = 'bracket_left'; ']' = 'bracket_right'; '{' = 'shift-bracket_left'
    '}' = 'shift-bracket_right'
  }
  foreach ($ch in $text.ToCharArray()) {
    try {
      $c = [string]$ch
      if ($named.ContainsKey($c)) { Send-Key $named[$c] }
      elseif ($c -cmatch '^[a-z0-9]$') { Send-Key $c }
      elseif ($c -cmatch '^[A-Z]$') { Send-Key ('shift-' + $c.ToLower()) }
    } catch {
      Log "WARNING: could not send one key: $($_.Exception.Message)"
      return
    }
  }
}

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$prevHash = ''
$kept = 0
$dropped = 0
$missing = 0
$loggedIn = $false
$fmtChecked = $false
$lockTyped = $false
$lockReadyAt = 0.0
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
    Send-Text $Password
    Send-Key 'ret'
    $loggedIn = $true
    Log "password sent"
  }

  # The lock screen: the guest's own lock test writes its state to serial.log, so the harness
  # reads it there instead of guessing a time. It types once, only if the guest has not already
  # opened the session itself, and it says so in the log either way.
  if ($LockTypeOnSerial -and -not $lockTyped -and ($n % 5) -eq 0 -and (Test-Path $serial)) {
    try {
    $tail = Read-SerialTail $serial 4096
    if ($tail -match 'locked hint after the lock: yes' -and $lockReadyAt -eq 0) {
      $lockReadyAt = $sw.Elapsed.TotalSeconds
      Log "lock seen in serial.log at $([math]::Round($lockReadyAt)) s"
    }
    if ($tail -match 'unlocked by the typed password' -or $tail -match 'after the dbus unlock, locked hint: no') {
      $lockTyped = $true
      Log "the guest opened the session itself, the monitor stays quiet"
    } elseif ($tail -match 'typing the password through uinput') {
      # The guest's own lock test is typing the password through uinput. Two typists on one field
      # is what broke the first attempt in builds 56 and 57: both started in the same second, the
      # field held eight characters instead of four, and the submit was rejected. One typist only.
      $lockTyped = $true
      Log "the guest is typing the password itself, the monitor stays quiet"
    } elseif ($lockReadyAt -gt 0 -and ($sw.Elapsed.TotalSeconds - $lockReadyAt) -ge $LockTypeDelaySeconds) {
      if ([string]::IsNullOrWhiteSpace($Password)) {
        Log "WARNING: the session locked and no password was given to type"
        $lockTyped = $true
      } else {
        Log "typing the lock password through the QEMU monitor"
        # One throwaway BackSpace first. A hidden field that has just taken focus can eat the
        # keystroke that follows it, which costs one character of the password and makes the rest
        # of the typing look like a wrong password. On an empty field BackSpace changes nothing,
        # so this is insurance either way and never a character of its own.
        Send-Key 'backspace'
        Start-Sleep -Milliseconds 400
        Send-Text $Password
        Send-Key 'ret'
        $lockTyped = $true
        Log "lock password sent at $([math]::Round($sw.Elapsed.TotalSeconds)) s"
      }
    }
    } catch {
      Log "WARNING: the lock typing block failed, the capture continues: $($_.Exception.Message)"
    }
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
# Exit with an explicit code. A script that falls off its end leaves $LASTEXITCODE at whatever
# the last native command returned, or $null when there was none, and the workflow's
# `$LASTEXITCODE -ne 0` guard then reads $null as a failure and throws away a complete capture.
exit 0
