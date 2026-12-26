param([switch]$SkipBuild, [int]$SampleSeconds = 5)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$env:PUB_CACHE = Join-Path $root '.tools\pub-cache'
$app = Join-Path $root 'desktop\flutter'
if (-not $SkipBuild) {
  Push-Location $app
  try {
    & (Join-Path $root '.tools\flutter\bin\flutter.bat') build windows --release --no-pub --target test_driver/idle_smoke.dart
    if ($LASTEXITCODE -ne 0) { throw 'Idle Flutter build failed' }
  } finally { Pop-Location }
}
$source = Join-Path $app 'build\windows\x64\runner\Release'
$exe = Join-Path $source 'WebDesk.exe'
& node (Join-Path $root 'scripts\exe-manifest.cjs') $exe --as-invoker
if ($LASTEXITCODE -ne 0 -or !(Test-Path (Join-Path $source 'WebDeskHost.exe'))) { throw 'Expected the isolated idle test build' }
$stage = Join-Path $root ('test-results\idle-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory $stage | Out-Null
$bundle = Join-Path $stage 'WebDesk Client'
Copy-Item -LiteralPath $source -Destination $bundle -Recurse
$exe = Join-Path $bundle 'WebDesk.exe'
$loginExe = Join-Path $bundle 'WebDeskLogin.exe'
& node (Join-Path $root 'scripts\exe-manifest.cjs') $loginExe --as-invoker
if ($LASTEXITCODE -ne 0) { throw 'Expected the ordinary user login tray' }
Add-Type -IgnoreWarnings -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class IdleTray {
  [DllImport("user32.dll", CharSet=CharSet.Unicode)]
  static extern IntPtr FindWindow(string name, string title);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wp, IntPtr lp);
  public static uint Owner(string name) {
    uint pid;
    var hwnd = FindWindow("WebDesk.IdleTest." + name, null);
    return hwnd != IntPtr.Zero && GetWindowThreadProcessId(hwnd, out pid) != 0 ? pid : 0;
  }
  public static void OpenSettings(uint owner) {
    var hwnd = FindWindow("WebDesk.IdleTest.Login", null);
    uint pid;
    GetWindowThreadProcessId(hwnd, out pid);
    if (owner != pid || !PostMessage(hwnd, 0x8002, new IntPtr(1), IntPtr.Zero))
      throw new Exception("Login tray missing");
  }
  public static void Send(uint owner, uint msg, int wp) {
    var hwnd = FindWindow("WebDesk.IdleTest.Tray", null);
    uint pid;
    GetWindowThreadProcessId(hwnd, out pid);
    if (pid != owner || !PostMessage(hwnd, msg, new IntPtr(wp), IntPtr.Zero))
      throw new Exception("Test tray missing");
  }
}
'@
$server = [Diagnostics.Process]::new()
$server.StartInfo.FileName = 'node.exe'
$server.StartInfo.Arguments = 'tests/fixtures/idle-server.mjs'
$server.StartInfo.WorkingDirectory = $root
$server.StartInfo.UseShellExecute = $false
$server.StartInfo.CreateNoWindow = $true
$server.StartInfo.RedirectStandardInput = $true
$server.StartInfo.RedirectStandardOutput = $true
$null = $server.Start()
function Invoke-Fixture([string]$Command) {
  $server.StandardInput.WriteLine($Command)
  $response = $server.StandardOutput.ReadLineAsync()
  if (!$response.Wait(20000) -or !$response.Result) { throw "Fixture failed during $Command" }
  Write-Host "$Command $($response.Result)"
}
function Get-ClientProcesses {
  Get-Process -Name WebDesk, WebDeskHost -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and (Split-Path $_.Path -Parent) -eq $bundle }
}
function Wait-Client([int]$Count, [int]$Visible) {
  $until = [DateTime]::UtcNow.AddSeconds(15)
  do {
    if ($tray.HasExited) {
      if (Test-Path "$stage\failure.log") { Get-Content "$stage\failure.log" }
      throw "Tray exited $($tray.ExitCode)"
    }
    $items = @(Get-ClientProcesses)
    $windows = @($items | Where-Object { $_.MainWindowHandle -ne 0 })
    if ($items.Count -eq $Count -and $windows.Count -eq $Visible) { return }
    Start-Sleep -Milliseconds 100
  } while ([DateTime]::UtcNow -lt $until)
  $items | Format-Table Name, Id, MainWindowHandle, WS
  throw "Expected $Count processes, $Visible visible"
}
function Hide-Client {
  $window = Get-ClientProcesses | Where-Object { $_.MainWindowHandle -ne 0 }
  if (!$window.CloseMainWindow()) { throw 'Could not close window' }
}
function Measure-Standby([string]$Phase) {
  Wait-Client 2 0
  $items = @(Get-ClientProcesses)
  foreach ($item in $items) {
    if ($item.Modules.ModuleName -match '^(flutter_windows|libwebrtc|flutter_webrtc_plugin)\.dll$') { throw 'Flutter or media library still loaded' }
  }
  $cpu = ($items | Measure-Object CPU -Sum).Sum
  Start-Sleep -Seconds $SampleSeconds
  Wait-Client 2 0
  $items = @(Get-ClientProcesses)
  [PSCustomObject]@{
    phase=$Phase
    workingSetMiB=[Math]::Round(($items | Measure-Object WorkingSet64 -Sum).Sum / 1MB, 2)
    privateMiB=[Math]::Round(($items | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB, 2)
    threads=($items | ForEach-Object { $_.Threads.Count } | Measure-Object -Sum).Sum
    cpuMs=[Math]::Round((($items | Measure-Object CPU -Sum).Sum - $cpu) * 1000, 2)
    seconds=$SampleSeconds
  } | ConvertTo-Json -Compress
}
try {
  $env:WEBDESK_TEST_PORT = $server.StandardOutput.ReadLine()
  if (!$env:WEBDESK_TEST_PORT) { throw 'Server did not start' }
  # Exercise the scheduled action without installing a task or modifying the
  # user's login. The target here is an isolated asInvoker client.
  $login = Start-Process -FilePath $loginExe -ArgumentList '--startup-tray' -WorkingDirectory $stage -WindowStyle Hidden -PassThru
  $null = $login.Handle
  $until = [DateTime]::UtcNow.AddSeconds(10)
  while ([IdleTray]::Owner('Login') -ne $login.Id) {
    if ($login.HasExited -or [DateTime]::UtcNow -ge $until) {
      throw "Login tray missing, expected $($login.Id), found $([IdleTray]::Owner('Login')), host $([IdleTray]::Owner('Tray')), exit $($login.ExitCode)"
    }
    Start-Sleep -Milliseconds 100
  }
  Start-Sleep -Milliseconds 800
  $login.Refresh()
  if ($login.HasExited -or $login.MainWindowHandle -ne 0 -or @(Get-ClientProcesses).Count -ne 0 -or
      $login.Modules.ModuleName -match '^(flutter_windows|libwebrtc|flutter_webrtc_plugin)\.dll$') {
    throw 'Login tray must start without Flutter, credentials or a visible window'
  }
  Write-Host "Login tray only: $([Math]::Round($login.WorkingSet64 / 1MB, 2)) MiB"
  $duplicate = Start-Process -FilePath $loginExe -ArgumentList '--startup-tray' -WorkingDirectory $stage -WindowStyle Hidden -PassThru
  if (!$duplicate.WaitForExit(5000) -or $login.HasExited) { throw 'Duplicate login tray' }
  [IdleTray]::OpenSettings($login.Id)
  if (!$login.WaitForExit(15000)) { throw 'Main client failed to take over tray' }
  $tray = Get-Process -Id ([IdleTray]::Owner('Tray'))
  if ($tray.Path -ne $exe) { $tray = $null; throw 'Unexpected test tray owner' }
  $null = $tray.Handle
  Wait-Client 3 1
  Invoke-Fixture 'online'
  Start-Sleep -Milliseconds 500
  if (!(Test-Path -LiteralPath (Join-Path $bundle 'settings-opened'))) { throw 'Tray did not open settings' }
  Hide-Client
  Measure-Standby 'listening'
  Invoke-Fixture 'reject'
  Wait-Client 2 0
  Invoke-Fixture 'connect'
  Wait-Client 3 0
  [IdleTray]::Send($tray.Id, 0x8002, 0)
  Wait-Client 3 1
  Hide-Client
  Start-Sleep -Seconds 3
  Wait-Client 3 0
  Invoke-Fixture 'end'
  Measure-Standby 'disconnected'
  # Deliver suspend/resume only to our tray, never suspend the test machine.
  [IdleTray]::Send($tray.Id, 0x0218, 4)
  Invoke-Fixture 'offline'
  [IdleTray]::Send($tray.Id, 0x0218, 18)
  Invoke-Fixture 'online'
  Wait-Client 2 0
  Invoke-Fixture 'drop'
  Invoke-Fixture 'kick'
  Invoke-Fixture 'cancel'
  Invoke-Fixture 'connect'
  Invoke-Fixture 'end'
  Wait-Client 2 0
  $second = Start-Process -FilePath $exe -WorkingDirectory $stage -WindowStyle Hidden -PassThru
  if (!$second.WaitForExit(5000)) { throw 'Duplicate instance' }
  Wait-Client 3 1
  Hide-Client
  Wait-Client 2 0
  [IdleTray]::Send($tray.Id, 0x0010, 0)
  if (!$tray.WaitForExit(15000) -or $tray.ExitCode -ne 0) { throw 'Tray did not exit cleanly' }
  Write-Host 'Idle regression passed'
} finally {
  if ($login -and !$login.HasExited) { $login.Kill(); $login.WaitForExit() }
  if ($tray -and !$tray.HasExited) { $tray.Kill(); $tray.WaitForExit() }
  $server.StandardInput.Close()
  $null = $server.WaitForExit(3000)
}
