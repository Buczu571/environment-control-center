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

$accountId = aws sts get-caller-identity --profile $Profile --region $Region --query Account --output text
  if ($LASTEXITCODE -ne 0) { throw "Could not get the AWS account ID for profile $Profile." }

$originalCredentials = @{
  AWS_ACCESS_KEY_ID     = $env:AWS_ACCESS_KEY_ID
  AWS_SECRET_ACCESS_KEY = $env:AWS_SECRET_ACCESS_KEY
  AWS_SESSION_TOKEN     = $env:AWS_SESSION_TOKEN
  AWS_PROFILE           = $env:AWS_PROFILE
}

try {
  foreach ($environment in $environments) {
    $roleArn = "arn:aws:iam::${accountId}:role/environment-control-${environment}-role"
    $session = "isolation-check-$environment-$(Get-Random)"
    $credentialsJson = aws sts assume-role --profile $Profile --region $Region --role-arn $roleArn --role-session-name $session --output json
    if ($LASTEXITCODE -ne 0) { throw "Could not assume role $roleArn. Check the trust policy and sts:AssumeRole permission." }
    $credentials = ($credentialsJson | ConvertFrom-Json).Credentials

    $env:AWS_ACCESS_KEY_ID = $credentials.AccessKeyId
    $env:AWS_SECRET_ACCESS_KEY = $credentials.SecretAccessKey
    $env:AWS_SESSION_TOKEN = $credentials.SessionToken
    Remove-Item Env:AWS_PROFILE -ErrorAction SilentlyContinue

    Write-Host "`nRole $environment - expected access to its own bucket only:"
    foreach ($target in $environments) {
      $bucket = "environment-control-${target}-t5-15-5712"
      $probe = Invoke-AwsProbe @("s3api", "head-bucket", "--region", $Region, "--bucket", $bucket)
      $response = $probe.Output
      $exitCode = $probe.ExitCode
      $allowed = ($exitCode -eq 0)
      $expected = ($target -eq $environment)
      $isAccessDenied = ($response -match "AccessDenied|Forbidden|\b403\b")
      $result = if ($exitCode -eq 0 -and $expected) {
        "OK"
      } elseif ($exitCode -ne 0 -and -not $expected -and $isAccessDenied) {
        "OK"
      } elseif ($exitCode -ne 0 -and -not $isAccessDenied) {
        "TEST ERROR: $($response.Trim())"
      } else {
        "UNEXPECTED RESULT"
      }
      $access = if ($allowed) { "ALLOWED" } elseif ($isAccessDenied) { "DENIED" } else { "ERROR" }
      $color = if ($result -eq "OK") { "Green" } else { "Red" }
      Write-Host ("  {0,-6} {1,-12} {2}" -f $target, $access, $result) -ForegroundColor $color
    }

    $ownBucket = "environment-control-${environment}-t5-15-5712"
    $keyProbe = Invoke-AwsProbe @(
      "s3api", "list-objects-v2", "--region", $Region, "--bucket", $ownBucket,
      "--prefix", "releases/", "--query", "Contents[0].Key", "--output", "text"
    )
    $objectKey = $keyProbe.Output.Trim()

    if ($keyProbe.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($objectKey) -or $objectKey -eq "None") {
      Write-Host "  Object checks SKIPPED: no release artifact found in the role's own bucket." -ForegroundColor Yellow
      continue
    }

    Write-Host "  Role $environment - expected object access to the same release key only:"
    foreach ($target in $environments) {
      $bucket = "environment-control-${target}-t5-15-5712"
      $probe = Invoke-AwsProbe @(
        "s3api", "head-object", "--region", $Region, "--bucket", $bucket, "--key", $objectKey
      )
      $response = $probe.Output
      $exitCode = $probe.ExitCode
      $allowed = ($exitCode -eq 0)
      $expected = ($target -eq $environment)
      $isAccessDenied = ($response -match "AccessDenied|Forbidden|\b403\b")
      $result = if ($exitCode -eq 0 -and $expected) {
        "OK"
      } elseif ($exitCode -ne 0 -and -not $expected -and $isAccessDenied) {
        "OK"
      } elseif ($exitCode -ne 0 -and -not $isAccessDenied) {
        "TEST ERROR: $($response.Trim())"
      } else {
        "UNEXPECTED RESULT"
      }
      $access = if ($allowed) { "ALLOWED" } elseif ($isAccessDenied) { "DENIED" } else { "ERROR" }
      $color = if ($result -eq "OK") { "Green" } else { "Red" }
      Write-Host ("  {0,-6} {1,-12} {2}" -f $target, $access, $result) -ForegroundColor $color
    }
  }
}
finally {
  foreach ($name in $originalCredentials.Keys) {
    $value = $originalCredentials[$name]
    if ($null -eq $value) { Remove-Item "Env:$name" -ErrorAction SilentlyContinue }
    else { Set-Item "Env:$name" $value }
  }
}
