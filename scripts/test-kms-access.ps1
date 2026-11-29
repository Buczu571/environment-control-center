param(
  [string]$Profile = "dev-profile",
  [string]$Region = "eu-north-1"
)

$ErrorActionPreference = "Stop"
$environments = @("dev", "stage", "prod")

function Invoke-AwsCapture([string[]]$Arguments) {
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
    StdOut   = $stdoutTask.Result
    StdErr   = $stderrTask.Result
  }
}

$identity = aws sts get-caller-identity --profile $Profile --region $Region --output json
if ($LASTEXITCODE -ne 0) { throw "Could not get AWS identity using profile $Profile." }
$accountId = ($identity | ConvertFrom-Json).Account

foreach ($environment in $environments) {
  $bucket = "environment-control-${environment}-t5-15-5712"
  $alias = "alias/environment-control-$environment"
  $expectedKeyArn = aws kms describe-key --profile $Profile --region $Region --key-id $alias --query KeyMetadata.Arn --output text
  if ($LASTEXITCODE -ne 0) { throw "Could not describe KMS key $alias." }
  $encryptionJson = aws s3api get-bucket-encryption --profile $Profile --region $Region --bucket $bucket --output json
  if ($LASTEXITCODE -ne 0) { throw "Could not read default encryption for bucket $bucket." }
  $encryption = ($encryptionJson | ConvertFrom-Json).ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault
  if ($encryption.SSEAlgorithm -ne "aws:kms" -or $encryption.KMSMasterKeyID -ne $expectedKeyArn) {
    throw "Bucket $bucket does not use its matching KMS key for default encryption."
  }
  Write-Host "Bucket $environment - default SSE-KMS uses its matching key: OK" -ForegroundColor Green
}

$originalCredentials = @{
  AWS_ACCESS_KEY_ID     = $env:AWS_ACCESS_KEY_ID
  AWS_SECRET_ACCESS_KEY = $env:AWS_SECRET_ACCESS_KEY
  AWS_SESSION_TOKEN     = $env:AWS_SESSION_TOKEN
  AWS_PROFILE           = $env:AWS_PROFILE
}
$ciphertextFile = Join-Path $env:TEMP ("kms-probe-" + [guid]::NewGuid().ToString("N") + ".bin")

try {
  foreach ($environment in $environments) {
    $roleArn = "arn:aws:iam::${accountId}:role/environment-control-${environment}-role"
    $session = "kms-check-$environment-$(Get-Random)"
    $credentialsJson = aws sts assume-role --profile $Profile --region $Region --role-arn $roleArn --role-session-name $session --output json
    if ($LASTEXITCODE -ne 0) { throw "Could not assume role $roleArn. Check the trust policy and sts:AssumeRole permission." }
    $credentials = ($credentialsJson | ConvertFrom-Json).Credentials

    $env:AWS_ACCESS_KEY_ID = $credentials.AccessKeyId
    $env:AWS_SECRET_ACCESS_KEY = $credentials.SecretAccessKey
    $env:AWS_SESSION_TOKEN = $credentials.SessionToken
    Remove-Item Env:AWS_PROFILE -ErrorAction SilentlyContinue

    $ownAlias = "alias/environment-control-$environment"
    $context = "Environment=$environment,Project=T5-15"
    $generated = Invoke-AwsCapture @(
      "kms", "generate-data-key", "--region", $Region, "--key-id", $ownAlias,
      "--key-spec", "AES_256", "--encryption-context", $context, "--output", "json"
    )
    if ($generated.ExitCode -ne 0) {
      throw "Role $environment could not generate a data key for its own KMS key: $($generated.StdErr.Trim())"
    }

    $dataKey = $generated.StdOut | ConvertFrom-Json
    [System.IO.File]::WriteAllBytes($ciphertextFile, [Convert]::FromBase64String($dataKey.CiphertextBlob))
    $decrypted = Invoke-AwsCapture @(
      "kms", "decrypt", "--region", $Region, "--key-id", $ownAlias,
      "--ciphertext-blob", "fileb://$ciphertextFile", "--encryption-context", $context,
      "--query", "Plaintext", "--output", "text"
    )
    if ($decrypted.ExitCode -ne 0 -or $decrypted.StdOut.Trim() -ne $dataKey.Plaintext) {
      throw "Role $environment could not decrypt data encrypted with its own KMS key. $($decrypted.StdErr.Trim())"
    }
    Write-Host "Role $environment - own key GenerateDataKey + Decrypt: OK" -ForegroundColor Green

    foreach ($target in $environments | Where-Object { $_ -ne $environment }) {
      $otherAlias = "alias/environment-control-$target"
      $crossKey = Invoke-AwsCapture @(
        "kms", "generate-data-key", "--region", $Region, "--key-id", $otherAlias,
        "--key-spec", "AES_256", "--encryption-context", "Environment=$target,Project=T5-15", "--output", "json"
      )
      $denied = ($crossKey.StdErr -match "AccessDenied|AccessDeniedException|NotAuthorized")
      if ($crossKey.ExitCode -eq 0 -or -not $denied) {
        throw "Role $environment was not correctly denied access to KMS key $target. $($crossKey.StdErr.Trim())"
      }
      Write-Host "Role $environment - other key $target denied: OK" -ForegroundColor Green
    }

    $dataKey = $null
  }
}
finally {
  if (Test-Path -LiteralPath $ciphertextFile) { Remove-Item -LiteralPath $ciphertextFile -Force }
  foreach ($name in $originalCredentials.Keys) {
    $value = $originalCredentials[$name]
    if ($null -eq $value) { Remove-Item "Env:$name" -ErrorAction SilentlyContinue }
    else { Set-Item "Env:$name" $value }
  }
}
