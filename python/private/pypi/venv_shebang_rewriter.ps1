$ErrorActionPreference = "Stop"

$usage = (
    "Usage: venv_shebang_rewriter.ps1 venv_shebang_rewriter " +
    "<in_path> <out_path> <target_os>"
)
if ($args.Count -eq 0) {
    [Console]::Error.WriteLine($usage)
    exit 1
}
$Subcommand = [string]$args[0]
if ($Subcommand -ceq "-h" -or $Subcommand -ceq "--help" -or $Subcommand -ceq "help") {
    Write-Output $usage
    exit 0
}
if ($Subcommand -cne "venv_shebang_rewriter") {
    [Console]::Error.WriteLine("venv_shebang_rewriter: error: unknown subcommand '$Subcommand'")
    [Console]::Error.WriteLine($usage)
    exit 1
}
if ($args.Count -lt 4) {
    [Console]::Error.WriteLine($usage)
    exit 1
}
$InFile = [string]$args[1]
$OutFile = [string]$args[2]
$TargetOs = [string]$args[3]

$firstLine = Get-Content -Path $InFile -TotalCount 1 -ErrorAction SilentlyContinue
$content = Get-Content -Path $InFile | Select-Object -Skip 1

$Utf8NoBom = New-Object System.Text.UTF8Encoding $False

if ($TargetOs -eq "windows") {
    if ($firstLine -match "^#!pythonw") {
        $pythonExe = "pythonw.exe"
    } else {
        $pythonExe = "python.exe"
    }
    # A Batch-Python polyglot. Batch executes the first line and exits,
    # while Python (via -x) ignores the first line and executes the rest.
    $wrapper = "@setlocal enabledelayedexpansion & `"%~dp0$pythonExe`" -x `"%~f0`" %* & exit /b !ERRORLEVEL!"
    [System.IO.File]::WriteAllText($OutFile, $wrapper + "`r`n", $Utf8NoBom)
} else {
    # A Shell-Python polyglot. The shell executes the triple-quoted 'exec'
    # command, re-running the script with python3 from the scripts directory.
    # Python ignores the triple-quoted string and continues.
    $wrapper = @"
#!/bin/sh
'''exec' "`$(dirname "`$0")/python3" "`$0" "`$@"
' '''
"@
    [System.IO.File]::WriteAllText($OutFile, $wrapper + "`n", $Utf8NoBom)
}

if ($null -ne $content) {
    [System.IO.File]::AppendAllLines($OutFile, [string[]]$content, $Utf8NoBom)
}
