param([switch]$Baseline)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$out = Join-Path $root 'test-results\tray-menu'
New-Item -ItemType Directory -Force $out | Out-Null
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'MSVC C++ tools are required' }
Import-Module (Join-Path $vs 'Common7\Tools\Microsoft.VisualStudio.DevShell.dll')
Enter-VsDevShell -VsInstallPath $vs -SkipAutomaticLocation -DevCmdArguments '-arch=x64 -host_arch=x64'
Push-Location $out
try {
  & cl.exe /nologo /EHsc /std:c++17 /W4 /WX /DUNICODE /D_UNICODE "/I$root\desktop\flutter\windows\runner" "$root\tests\tray-menu.cpp" /Fe:tray-menu-test.exe /link user32.lib
  if ($LASTEXITCODE -ne 0) { throw 'Tray regression build failed' }
  $options = @{
    FilePath = Join-Path $out 'tray-menu-test.exe'
    WindowStyle = 'Hidden'
    PassThru = $true
    RedirectStandardOutput = Join-Path $out 'result.txt'
    RedirectStandardError = Join-Path $out 'error.txt'
  }
  if ($Baseline) { $options.ArgumentList = 'baseline' }
  # A background build has no notification-area click to grant foreground
  # activation. On an interactive workstation, the Windows SDK debugger can
  # supply this precondition without injecting input or changing system policy.
  $debugTest = $env:WEBDESK_TRAY_TEST_CDB -eq '1'
  if ($debugTest) {
    $options.FilePath = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Debuggers\x64\cdb.exe'
    $options.ArgumentList = @('-y', '.', '-g', '-G', '.\tray-menu-test.exe')
    if ($Baseline) { $options.ArgumentList += 'baseline' }
  }
  $process = Start-Process @options
  try {
    $null = $process.Handle
    if (-not $process.WaitForExit(10000)) {
      $process.Kill()
      $process.WaitForExit()
      throw 'Tray menu tracking did not return'
    }
    $result = Get-Content -LiteralPath $options.RedirectStandardOutput
    $result | Where-Object { $_ -match '^(iteration=|Baseline bug|Tray menu)' }
    Get-Content -LiteralPath $options.RedirectStandardError
    # A debugger's exit code alone does not establish that the test passed.
    $expected = if ($Baseline) { 'Baseline bug reproduced' } else { 'Tray menu regression passed' }
    if ($process.ExitCode -ne 0 -or $result -notcontains $expected) {
      throw "Tray regression failed (exit $($process.ExitCode)). See $out\result.txt"
    }
  } finally { $process.Dispose() }
} finally { Pop-Location }
