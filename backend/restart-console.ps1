# 重启控制台后端（:9200）：先杀掉旧的 console.py，再拉起 start-console.ps1
# 用法：powershell -NoProfile -ExecutionPolicy Bypass -File C:\matrix-ai\tools\restart-console.ps1
$ErrorActionPreference = 'Stop'
$root = 'C:\matrix-ai'

$old = Get-CimInstance Win32_Process -Filter "Name='python.exe'" |
    Where-Object { $_.CommandLine -match 'console\.py' -and $_.CommandLine -notmatch 'console_server' }
foreach ($p in $old) {
    Write-Output ("kill " + $p.ProcessId)
    Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
}

Start-Sleep -Seconds 2
Start-Process -FilePath 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' `
    -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "$root\start-console.ps1") `
    -WindowStyle Hidden

for ($i = 0; $i -lt 20; $i++) {
    Start-Sleep -Milliseconds 700
    try {
        $r = Invoke-WebRequest -UseBasicParsing 'http://127.0.0.1:9200/api/ping' -TimeoutSec 3
        if ($r.StatusCode -eq 200) {
            Write-Output ("up after " + ($i + 1) + " tries")
            Write-Output $r.Content
            exit 0
        }
    } catch {
        # 还没起来，继续等
    }
}
Write-Output 'FAILED: console.py 没起来，看 C:\matrix-ai\logs\console.log'
exit 1
