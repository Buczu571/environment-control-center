param(
  [string]$Profile = "dev-profile",
  [string]$Region = "eu-north-1"
)

$ErrorActionPreference = "Stop"
$environments = @("dev", "stage", "prod")

function Invoke-AwsProbe([string[]]$Arguments) {
  $awsPath = (Get-Command aws -ErrorAction Stop).Source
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

  [PSCustomObject]@{
    ExitCode = $process.ExitCode
    Output   = $stdoutTask.Result + $stderrTask.Result
  }
}

$accountProbe = Invoke-AwsProbe @(
  "sts", "get-caller-identity", "--profile", $Profile, "--region", $Region,
  "--query", "Account", "--output", "text"
)
if ($accountProbe.ExitCode -ne 0) {
  throw "Could not get the AWS account ID for profile $Profile. $($accountProbe.Output.Trim())"
}
$accountId = $accountProbe.Output.Trim()

$tempFile = [System.IO.Path]::GetTempFileName()
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
try {
  foreach ($environment in $environments) {
    $roleArn = "arn:aws:iam::${accountId}:role/environment-control-${environment}-role"
    $bucket = "environment-control-${environment}-t5-15-5712"
    $objectArn = "arn:aws:s3:::${bucket}/permission-boundary-test-object"

    # Simulate an extra identity policy that grants DeleteObject. The custom
    # simulation must allow it; the real role simulation must still deny it
    # because the attached permission boundary does not allow DeleteObject.
    $simulatedPolicy = [ordered]@{
      Version   = "2012-10-17"
      Statement = @(
        [ordered]@{
          Effect   = "Allow"
          Action   = @("s3:DeleteObject")
          Resource = "arn:aws:s3:::${bucket}/*"
        }
      )
    } | ConvertTo-Json -Depth 8 -Compress

    $simulationRequest = [ordered]@{
      PolicyInputList = @($simulatedPolicy)
      ActionNames     = @("s3:DeleteObject")
      ResourceArns    = @($objectArn)
    }

    $simulationJson = $simulationRequest | ConvertTo-Json -Depth 8 -Compress
    [System.IO.File]::WriteAllText($tempFile, $simulationJson, $utf8NoBom)
    $customProbe = Invoke-AwsProbe @(
      "iam", "simulate-custom-policy", "--profile", $Profile, "--region", $Region,
      "--cli-input-json", "file://$tempFile", "--output", "json"
    )
    if ($customProbe.ExitCode -ne 0) {
      throw "Custom policy simulation failed for $environment. $($customProbe.Output.Trim())"
    }
    $customResult = ($customProbe.Output | ConvertFrom-Json).EvaluationResults[0]

    $simulationRequest.PolicySourceArn = $roleArn
    $simulationJson = $simulationRequest | ConvertTo-Json -Depth 8 -Compress
    [System.IO.File]::WriteAllText($tempFile, $simulationJson, $utf8NoBom)
    $principalProbe = Invoke-AwsProbe @(
      "iam", "simulate-principal-policy", "--profile", $Profile, "--region", $Region,
      "--cli-input-json", "file://$tempFile", "--output", "json"
    )
    if ($principalProbe.ExitCode -ne 0) {
      throw "Principal policy simulation failed for $environment. $($principalProbe.Output.Trim())"
    }
    $principalResult = ($principalProbe.Output | ConvertFrom-Json).EvaluationResults[0]
    $boundaryDenied = $null -ne $principalResult.PermissionsBoundaryDecisionDetail -and
      $principalResult.PermissionsBoundaryDecisionDetail.AllowedByPermissionsBoundary -eq $false
    $passed = $customResult.EvalDecision -eq "allowed" -and
      $principalResult.EvalDecision -ne "allowed" -and $boundaryDenied

    $status = if ($passed) { "OK" } else { "FAIL" }
    $color = if ($passed) { "Green" } else { "Red" }
    Write-Host ("{0,-6} simulated extra policy: {1,-12} role with boundary: {2,-14} boundary allows: {3} [{4}]" -f `
      $environment, $customResult.EvalDecision, $principalResult.EvalDecision,
      $principalResult.PermissionsBoundaryDecisionDetail.AllowedByPermissionsBoundary, $status) -ForegroundColor $color
  }
}
finally {
  Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
}
