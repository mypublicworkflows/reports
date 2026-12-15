#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$ConfigPath = (Join-Path $env:LOCALAPPDATA 'MirrorRemote\profiles.json')
)

$ErrorActionPreference = 'Stop'

function Read-RepositoryUrl([string]$Prompt) {
    while ($true) {
        $value = (Read-Host $Prompt).Trim()
        $uri = $null
        if ([uri]::TryCreate($value, [UriKind]::Absolute, [ref]$uri) -and
            $uri.Scheme -eq 'https' -and $uri.Host -and $uri.AbsolutePath -ne '/' -and
            !$uri.UserInfo -and !$uri.Query -and !$uri.Fragment) {
            return $value
        }
        Write-Warning 'Enter a full HTTPS repository URL without credentials, a query, or a fragment.'
    }
}

$ConfigPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
$profiles = @()
if (Test-Path -LiteralPath $ConfigPath) {
    $raw = Get-Content -Raw -LiteralPath $ConfigPath
    if (!$raw -or !$raw.TrimStart().StartsWith('[')) { throw 'The existing config must be a JSON array.' }
    $profiles = @((ConvertFrom-Json -InputObject $raw))
}

while ($true) {
    $name = (Read-Host 'Profile name (Enter to finish)').Trim()
    if (!$name) { break }
    if ($name -in $profiles.name) {
        Write-Warning 'That name already exists. Existing profiles are kept unchanged.'
        continue
    }
    $profiles += [ordered]@{
        name = $name
        source = Read-RepositoryUrl 'GitHub HTTPS clone URL'
        destination = Read-RepositoryUrl 'GitLab HTTPS clone URL'
    }
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($ConfigPath)) | Out-Null
    ConvertTo-Json -InputObject $profiles -Depth 10 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8
    Write-Host "Profile saved to $ConfigPath"
}
