param(
  [string]$Profile = "dev-profile",
  [string]$Region = "eu-north-1",
  [int]$ObserveSeconds = 60,
  [switch]$Run
)

$ErrorActionPreference = "Stop"
$namespace = "EnvironmentControlCenter/Security"
$environments = @("dev", "stage", "prod")
$signals = @(
  @{ Metric = "ResourceSecurityChanges"; Alarm = "resource-security-change" },
  @{ Metric = "AccessDeniedAttempts"; Alarm = "resource-access-denied" },
  @{ Metric = "IamSecurityChanges"; Alarm = "iam-security-change" },
  @{ Metric = "IamAccessDeniedAttempts"; Alarm = "iam-access-denied" }
)

$tests = foreach ($environment in $environments) {
  foreach ($signal in $signals) {
    [PSCustomObject]@{
      Environment = $environment
      MetricName  = "$($signal.Metric)-$environment"
      AlarmName   = "environment-control-$environment-$($signal.Alarm)"
    }
  }
}

if (-not $Run) {
  Write-Host "DRY RUN: no AWS calls or changes were made."
  Write-Host "This test publishes synthetic CloudWatch metric points that exercise all 12 alarms."
  Write-Host "The script then publishes zeros to return alarms to OK; the historical graph spike remains visible."
  Write-Host "To execute: .\scripts\test-monitoring.ps1 -Run"
  Write-Host "Open dashboards in eu-north-1 while the script waits:"
  foreach ($environment in $environments) {
    Write-Host "  https://eu-north-1.console.aws.amazon.com/cloudwatch/home?region=eu-north-1#dashboards:name=environment-control-center-$environment"
  }
  exit 0
}

if ($ObserveSeconds -lt 0 -or $ObserveSeconds -gt 600) {
  throw "ObserveSeconds must be between 0 and 600."
}

$awsPath = (Get-Command aws -ErrorAction Stop).Source

function Invoke-Aws([string[]]$Arguments) {
  $quotedArguments = foreach ($argument in $Arguments) {
    '"' + $argument.Replace('"', '\"') + '"'
  }

  $startInfo = New-Object System.Diagnostics.ProcessStartInfo
  $startInfo.FileName = $awsPath
  $startInfo.Arguments = $quotedArguments -join ' '
  $startInfo.UseShellExecute = $false
  $startInfo.CreateNoWindow = $true
  $startInfo.RedirectStandardOutput = $true
  $startInfo.RedirectStandardError = $true

  $process = New-Object System.Diagnostics.Process
  $process.StartInfo = $startInfo
  [void]$process.Start()
  $stdoutTask = $process.StandardOutput.ReadToEndAsync()
  $stderrTask = $process.StandardError.ReadToEndAsync()
  $process.WaitForExit()

  $result = [PSCustomObject]@{
    ExitCode = $process.ExitCode
    Output   = $stdoutTask.Result
    Error    = $stderrTask.Result
  }
  if ($result.ExitCode -ne 0) {
    throw "AWS CLI failed: $($result.Error) $($result.Output)"
  }
  return $result.Output
}

function Publish-Metrics([double]$Value) {
  $timestamp = [DateTime]::UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ")
  $metricData = @(
    foreach ($test in $tests) {
      @{
        MetricName = $test.MetricName
        Value      = $Value
        Timestamp  = $timestamp
        Unit       = "Count"
      }
    }
  )
  $payload = @{
    Namespace  = $namespace
    MetricData = $metricData
  } | ConvertTo-Json -Depth 6

  $tempFile = [System.IO.Path]::GetTempFileName()
  try {
    [System.IO.File]::WriteAllText($tempFile, $payload, [System.Text.Encoding]::ASCII)
    $inputFile = "file://$tempFile"
    Invoke-Aws @("cloudwatch", "put-metric-data", "--cli-input-json", $inputFile, "--profile", $Profile, "--region", $Region) | Out-Null
  }
  finally {
    Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
  }
}

function Get-AlarmStates {
  $alarmNames = @($tests | ForEach-Object { $_.AlarmName })
  $arguments = @("cloudwatch", "describe-alarms", "--alarm-names") + $alarmNames + @(
    "--query", "MetricAlarms[].{Name:AlarmName,State:StateValue}",
    "--output", "json", "--profile", $Profile, "--region", $Region
  )
  $json = Invoke-Aws $arguments
  return @($json | ConvertFrom-Json)
}

function Wait-ForAlarmState([string]$ExpectedState, [int]$TimeoutSeconds) {
  $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
  do {
    $states = Get-AlarmStates
    $matching = @($states | Where-Object { $_.State -eq $ExpectedState })
    Write-Host ("Alarm state {0}: {1}/{2}" -f $ExpectedState, $matching.Count, $tests.Count)
    if ($matching.Count -eq $tests.Count) { return $true }
    Start-Sleep -Seconds 15
  } while ([DateTime]::UtcNow -lt $deadline)

  $states | Sort-Object Name | Format-Table -AutoSize | Out-Host
  return $false
}

Write-Host "Publishing synthetic value 1 to all 12 dashboard metrics..."
 $triggerAttempted = $false
 $allAlarmsTriggered = $false
 $allAlarmsReset = $false
 try {
  $triggerAttempted = $true
  Publish-Metrics 1

  $allAlarmsTriggered = Wait-ForAlarmState "ALARM" 240
  if (-not $allAlarmsTriggered) {
    throw "Not all alarms entered ALARM. Check CloudWatch alarm history and metric namespace $namespace."
  }

  Write-Host "All 12 alarms entered ALARM. Check the three dashboards now."
  if ($ObserveSeconds -gt 0) {
    Write-Host "Holding the test datapoints for $ObserveSeconds seconds before reset."
    Start-Sleep -Seconds $ObserveSeconds
  }
}
finally {
  if ($triggerAttempted) {
    # A zero in the same 60-second period would not clear a Sum alarm. Wait for
    # the next period so the test datapoint and reset datapoint are evaluated apart.
    $secondsToNextMinute = 60 - [DateTime]::UtcNow.Second + 5
    Write-Host "Waiting $secondsToNextMinute seconds for the next alarm period before reset..."
    Start-Sleep -Seconds $secondsToNextMinute
    Write-Host "Publishing synthetic value 0 to return the alarms to OK..."
    Publish-Metrics 0
    $allAlarmsReset = Wait-ForAlarmState "OK" 240
  }
}

if (-not $allAlarmsReset) {
  throw "The synthetic metrics were published, but not all alarms returned to OK. Check CloudWatch alarm history."
}

Write-Host "Monitoring test passed: all alarms triggered and returned to OK."
Write-Host "The synthetic spike remains in dashboard history; CloudWatch metric datapoints cannot be deleted."
