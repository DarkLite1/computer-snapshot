powercfg -change -monitor-timeout-ac 0
if ($LASTEXITCODE -ne 0) {
    throw "powercfg could not turn off the display timeout (exit code $LASTEXITCODE)"
}
Write-Output 'Turn off display: Never'

powercfg -change -standby-timeout-ac 0
if ($LASTEXITCODE -ne 0) {
    throw "powercfg could not turn off the sleep timeout (exit code $LASTEXITCODE)"
}
Write-Output 'Put computer to sleep: Never'
