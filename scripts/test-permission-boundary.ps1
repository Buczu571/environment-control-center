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

function Invoke-IamJson([string[]]$Arguments) {
  $probe = Invoke-AwsProbe $Arguments
  if ($probe.ExitCode -ne 0) {
    throw "AWS CLI request failed. $($probe.Output.Trim())"
  }

  return ($probe.Output | ConvertFrom-Json)
}

$account = Invoke-IamJson @(
  "sts", "get-caller-identity", "--profile", $Profile, "--region", $Region,
  "--query", "Account", "--output", "json"
)
$accountId = [string]$account
$tempFile = [System.IO.Path]::GetTempFileName()
$utf8NoBom = New-Object System.Text.UTF8Encoding $false

try {
  foreach ($environment in $environments) {
    $roleName = "environment-control-${environment}-role"
    $bucket = "environment-control-${environment}-t5-15-5712"
    $objectArn = "arn:aws:s3:::${bucket}/permission-boundary-test-object"

    $role = Invoke-IamJson @(
      "iam", "get-role", "--role-name", $roleName, "--profile", $Profile, "--region", $Region,
      "--output", "json"
    )
    $boundaryArn = [string]$role.Role.PermissionsBoundary.PermissionsBoundaryArn
    if ([string]::IsNullOrWhiteSpace($boundaryArn)) {
      throw "Role $roleName has no attached permissions boundary."
    }

    $boundaryMetadata = Invoke-IamJson @(
      "iam", "get-policy", "--policy-arn", $boundaryArn, "--profile", $Profile, "--region", $Region,
      "--query", "Policy.DefaultVersionId", "--output", "json"
    )
    $boundaryVersion = [string]$boundaryMetadata
    $boundaryResponse = Invoke-IamJson @(
      "iam", "get-policy-version", "--policy-arn", $boundaryArn, "--version-id", $boundaryVersion,
      "--profile", $Profile, "--region", $Region, "--query", "PolicyVersion.Document", "--output", "json"
    )
    $boundaryDocument = $boundaryResponse
    if ($boundaryResponse -is [string]) {
      $boundaryDocument = $boundaryResponse | ConvertFrom-Json
    }
    $boundaryPolicyJson = $boundaryDocument | ConvertTo-Json -Depth 20 -Compress

    # This simulated identity policy grants DeleteObject only for the matching
    # environment. It is never attached to the real role.
    $simulatedIdentityPolicy = [ordered]@{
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
      PolicyInputList = @($simulatedIdentityPolicy)
      ActionNames     = @("s3:DeleteObject")
      ResourceArns    = @($objectArn)
    }

    $simulationJson = $simulationRequest | ConvertTo-Json -Depth 8 -Compress
    [System.IO.File]::WriteAllText($tempFile, $simulationJson, $utf8NoBom)
    $withoutBoundary = Invoke-IamJson @(
      "iam", "simulate-custom-policy", "--profile", $Profile, "--region", $Region,
      "--cli-input-json", "file://$tempFile", "--output", "json"
    )
    $unboundedResult = $withoutBoundary.EvaluationResults[0]

    $simulationRequest.PermissionsBoundaryPolicyInputList = @($boundaryPolicyJson)
    $simulationJson = $simulationRequest | ConvertTo-Json -Depth 20 -Compress
    [System.IO.File]::WriteAllText($tempFile, $simulationJson, $utf8NoBom)
    $withBoundary = Invoke-IamJson @(
      "iam", "simulate-custom-policy", "--profile", $Profile, "--region", $Region,
      "--cli-input-json", "file://$tempFile", "--output", "json"
    )
    $boundedResult = $withBoundary.EvaluationResults[0]
    $boundaryAllows = $boundedResult.PermissionsBoundaryDecisionDetail.AllowedByPermissionsBoundary
    $passed = $unboundedResult.EvalDecision -eq "allowed" -and
      $boundedResult.EvalDecision -ne "allowed" -and
      $null -ne $boundaryAllows -and $boundaryAllows -eq $false

    $status = if ($passed) { "OK" } else { "FAIL" }
    $color = if ($passed) { "Green" } else { "Red" }
    Write-Host ("{0,-6} simulated policy: {1,-12} with live boundary: {2,-14} boundary allows: {3} [{4}]" -f `
      $environment, $unboundedResult.EvalDecision, $boundedResult.EvalDecision, $boundaryAllows, $status) -ForegroundColor $color
  }
}
finally {
  Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
}
