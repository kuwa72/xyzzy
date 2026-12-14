# Helper console application for misc/cockpit-probe.l.
# Reads one line at a time and emits markers the probe can scrape from the
# terminal emulator.  Keep it small and deterministic: this is measurement
# equipment, not part of the product.
param([string]$Mode = "")

if ($Mode -eq 'output') {
    Write-Output 'CPATTACH'
    Start-Sleep -Seconds 4
    exit
}

try { [Console]::InputEncoding = [System.Text.Encoding]::UTF8 } catch {}
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# DECCKM is forwarded through ConPTY only for children using VT input.
# Native TUI agents do that; enable the same mode in this helper.
$cpConsoleSig = @'
using System;
using System.Runtime.InteropServices;
public static class CPConsoleNative {
    [DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr GetStdHandle(int nStdHandle);
    [DllImport("kernel32.dll", SetLastError=true)] public static extern bool GetConsoleMode(IntPtr h, out uint mode);
    [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetConsoleMode(IntPtr h, uint mode);
}
'@
try {
    Add-Type -TypeDefinition $cpConsoleSig -ErrorAction Stop
    $in = [CPConsoleNative]::GetStdHandle(-10)
    $out = [CPConsoleNative]::GetStdHandle(-11)
    $mode = [uint32]0
    if ([CPConsoleNative]::GetConsoleMode($in, [ref]$mode)) {
        [CPConsoleNative]::SetConsoleMode($in, ($mode -bor 0x0200)) | Out-Null
    }
    if ([CPConsoleNative]::GetConsoleMode($out, [ref]$mode)) {
        [CPConsoleNative]::SetConsoleMode($out, ($mode -bor 0x0004)) | Out-Null
    }
} catch {}

while ($null -ne ($line = [Console]::In.ReadLine())) {
    $line = $line -replace "`r$", ""
    if ($line -eq 'SIZE') {
        try {
            $s = $Host.UI.RawUI.WindowSize
            Write-Output ("SIZE:" + $s.Height + "x" + $s.Width)
        } catch {
            Write-Output "SIZE:unknown"
        }
    } elseif ($line -eq 'ANSI') {
        $e = [char]27
        # Put XY at row 2, column 5, then turn application cursor keys on.
        [Console]::Out.Write($e + '[2;5HXY' + $e + '[?1h')
    } elseif ($line -eq 'UNICODE') {
        Write-Output '日本語😀'
    } else {
        Write-Output ("ECHO:" + $line)
    }
}
