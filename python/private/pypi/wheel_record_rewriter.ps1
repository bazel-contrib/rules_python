$ErrorActionPreference = "Stop"

$usage = (
    "Usage: wheel_record_rewriter.ps1 wheel_record_rewriter " +
    "<in_path> <out_path> <target_os> <data_dir_basename> [<rewritten_script> ...]"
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
if ($Subcommand -cne "wheel_record_rewriter") {
    [Console]::Error.WriteLine("wheel_record_rewriter: error: unknown subcommand '$Subcommand'")
    [Console]::Error.WriteLine($usage)
    exit 1
}
if ($args.Count -lt 5) {
    [Console]::Error.WriteLine($usage)
    exit 1
}
$InFile = [string]$args[1]
$OutFile = [string]$args[2]
$TargetOs = [string]$args[3]
$DataDirBasename = [string]$args[4]
$RewrittenScripts = @()
if ($args.Count -gt 5) {
    $RewrittenScripts = [string[]]$args[5..($args.Count - 1)]
}

$dataPrefix = "$DataDirBasename/"
$quotedDataPrefix = "`"$DataDirBasename/"

if ($TargetOs -eq "windows") {
    $dataRepl = "../../"
    $headersRepl = "../../Include/"
    $platlibRepl = ""
    $purelibRepl = ""
    $scriptsRepl = "../../Scripts/"
} else {
    $dataRepl = "../../../"
    $headersRepl = "../../../include/"
    $platlibRepl = ""
    $purelibRepl = ""
    $scriptsRepl = "../../../bin/"
}

$rewrittenSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
if ($RewrittenScripts) {
    foreach ($s in $RewrittenScripts) {
        $null = $rewrittenSet.Add($s)
    }
}

$lines = Get-Content -Path $InFile
$outLines = [System.Collections.Generic.List[string]]::new()
$Utf8NoBom = New-Object System.Text.UTF8Encoding $False

foreach ($line in $lines) {
    if ($line.StartsWith($quotedDataPrefix)) {
        $quote = "`""
        $rest = $line.Substring($quotedDataPrefix.Length)
    } elseif ($line.StartsWith($dataPrefix)) {
        $quote = ""
        $rest = $line.Substring($dataPrefix.Length)
    } else {
        $outLines.Add($line)
        continue
    }

    if ($rest.StartsWith("purelib/")) {
        $outLines.Add($quote + $purelibRepl + $rest.Substring(8))
    } elseif ($rest.StartsWith("platlib/")) {
        $outLines.Add($quote + $platlibRepl + $rest.Substring(8))
    } elseif ($rest.StartsWith("scripts/")) {
        $entry = $rest.Substring(8)
        if ($TargetOs -eq "windows") {
            if ($quote -eq "`"") {
                $idx = $entry.IndexOf("`"")
                $spath = $entry.Substring(0, $idx)
                $suffix = $entry.Substring($idx)
            } else {
                $idx = $entry.IndexOf(",")
                $spath = $entry.Substring(0, $idx)
                $suffix = $entry.Substring($idx)
            }
            if ($rewrittenSet.Contains($spath)) {
                $spath = "$spath.bat"
            }
            $outLines.Add($quote + $scriptsRepl + $spath + $suffix)
        } else {
            $outLines.Add($quote + $scriptsRepl + $entry)
        }
    } elseif ($rest.StartsWith("headers/")) {
        $outLines.Add($quote + $headersRepl + $rest.Substring(8))
    } elseif ($rest.StartsWith("data/")) {
        $outLines.Add($quote + $dataRepl + $rest.Substring(5))
    } else {
        $outLines.Add($line)
    }
}

[System.IO.File]::WriteAllText($OutFile, ($outLines -join "`n") + "`n", $Utf8NoBom)
