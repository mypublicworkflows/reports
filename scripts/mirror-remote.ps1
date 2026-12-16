#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName = 'One')]
param(
    [Parameter(Mandatory, ParameterSetName = 'One')]
    [string]$Profile,
    [Parameter(Mandatory, ParameterSetName = 'All')]
    [switch]$All,
    [string]$ConfigPath = (Join-Path $env:LOCALAPPDATA 'MirrorRemote\profiles.json'),
    [string]$EnvPath = (Join-Path $env:LOCALAPPDATA 'MirrorRemote\.env')
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

function Invoke-Git {
    & git @args
    if ($LASTEXITCODE -ne 0) {
        throw "git failed (exit $LASTEXITCODE). Check the Git output above."
    }
}

function Invoke-MirrorGit($Credential, [string[]]$GitArguments) {
    if (!$Credential) {
        Invoke-Git @GitArguments
        return
    }
    $previousUser = $env:MIRROR_GIT_USER
    $previousPat = $env:MIRROR_GIT_PAT
    $previousPrompt = $env:GIT_TERMINAL_PROMPT
    try {
        $env:MIRROR_GIT_USER = $Credential.User
        $env:MIRROR_GIT_PAT = $Credential.Pat
        $env:GIT_TERMINAL_PROMPT = '0'
        # Only answer Git's credential lookup; never persist the supplied PAT.
        $helper = '!f() { test $1 != get || { printf username=; printenv MIRROR_GIT_USER; printf password=; printenv MIRROR_GIT_PAT; }; }; f'
        Invoke-Git -c credential.helper= -c "credential.helper=$helper" -c core.askPass= -c http.followRedirects=false @GitArguments
    } finally {
        $env:MIRROR_GIT_USER = $previousUser
        $env:MIRROR_GIT_PAT = $previousPat
        $env:GIT_TERMINAL_PROMPT = $previousPrompt
    }
}

function Get-CredentialPrefix([string]$Name) {
    return ($Name.ToUpperInvariant() -replace '[^A-Z0-9]+', '_').Trim('_')
}

function Get-MirrorCredential([string]$Prefix, [string]$DefaultUser) {
    $user = $envValues["${Prefix}_USERNAME"]
    $pat = $envValues["${Prefix}_PAT"]
    if (!$user) { $user = $DefaultUser }
    if (!$user) { throw "Missing ${Prefix}_USERNAME in the mirror .env." }
    if (!$pat) { throw "Missing ${Prefix}_PAT in the mirror .env." }
    return @{ User = $user; Pat = $pat }
}

function Assert-RepositoryUrl([string]$Value) {
    $uri = $null
    if (-not [uri]::TryCreate($Value, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -ne 'https' -or !$uri.Host -or $uri.AbsolutePath -eq '/' -or
        $uri.UserInfo -or $uri.Query -or $uri.Fragment) {
        throw 'Use a full HTTPS repository URL without credentials, a query, or a fragment.'
    }
}

if (!(Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
    throw "Profile config not found: $ConfigPath. See README.md for the format."
}
Get-Command git -CommandType Application -ErrorAction Stop | Out-Null
$profiles = @((Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json))
if (!$profiles.Count -or @($profiles | Where-Object { $_.name -isnot [string] -or !$_.name.Trim() }).Count) {
    throw 'The config must contain one or more profiles, each with a nonempty name.'
}
if (@($profiles | Group-Object -Property name | Where-Object Count -gt 1).Count) {
    throw 'Profile names must be unique.'
}
$selected = @($profiles | Where-Object { $All -or $_.name -eq $Profile })
if (!$selected.Count) { throw "Unknown mirror profile: $Profile" }

$envValues = $null
if (Test-Path -LiteralPath $EnvPath) {
    $envValues = @{}
    $lineNumber = 0
    foreach ($line in Get-Content -LiteralPath $EnvPath) {
        $lineNumber++
        if ($line -match '^\s*(#.*)?$') { continue }
        if ($line -notmatch '^\s*([A-Z][A-Z0-9_]*)=(.*)$' -or $envValues.ContainsKey($Matches[1])) {
            throw "Invalid or duplicate entry in the mirror .env at line $lineNumber."
        }
        $envValues[$Matches[1]] = $Matches[2].Trim()
    }
    $prefixes = @($profiles | ForEach-Object { Get-CredentialPrefix $_.name })
    if ('' -in $prefixes -or @($prefixes | Group-Object | Where-Object Count -gt 1).Count) {
        throw 'Profile names must produce nonempty, unique credential prefixes in the mirror .env.'
    }
}

$failed = 0
foreach ($pair in $selected) {
    $work = $null
    try {
        Write-Host "Mirroring $($pair.name)..."
        Assert-RepositoryUrl $pair.source
        Assert-RepositoryUrl $pair.destination
        $destinationUrl = $pair.destination.TrimEnd('/')
        if (!$destinationUrl.EndsWith('.git', [StringComparison]::Ordinal)) {
            $destinationUrl += '.git'
        }
        $sourceCredential = $destinationCredential = $null
        if ($null -ne $envValues) {
            $prefix = 'MIRROR_' + (Get-CredentialPrefix $pair.name)
            $sourceCredential = Get-MirrorCredential "${prefix}_GITHUB"
            $destinationCredential = Get-MirrorCredential "${prefix}_GITLAB" -DefaultUser 'mirror'
        }
        $branch = $pair.sourceBranch
        if (!$branch) {
            $head = Invoke-MirrorGit $sourceCredential @('ls-remote', '--symref', '--', $pair.source, 'HEAD')
            $branch = $head | ForEach-Object {
                if ($_ -match '^ref: refs/heads/(.+)\s+HEAD$') { $Matches[1] }
            } | Select-Object -First 1
            if (!$branch) { throw 'Could not determine the source default branch.' }
        }
        $target = if ($pair.destinationBranch) { $pair.destinationBranch } else { $branch }
        Invoke-Git check-ref-format "refs/heads/$branch"
        Invoke-Git check-ref-format "refs/heads/$target"

        $temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
        $work = New-Item -ItemType Directory -Path (Join-Path $temp "mirror-remote-$([guid]::NewGuid())")
        Invoke-Git -C $work.FullName init --bare --quiet
        Invoke-MirrorGit $sourceCredential @('-C', $work.FullName, 'fetch', '--no-tags', '--', $pair.source, "refs/heads/${branch}:refs/heads/mirror-source")
        Invoke-MirrorGit $destinationCredential @('-C', $work.FullName, '-c', 'push.followTags=false', 'push', '--', $destinationUrl, "refs/heads/mirror-source:refs/heads/$target")
        Write-Host "Mirrored $($pair.name)."
    } catch {
        $failed++
        Write-Warning "$($pair.name): $($_.Exception.Message)"
    } finally {
        # GetTempPath ends in a backslash and Parent.FullName does not: compare them without it.
        if ($work -and $work.Parent.FullName.TrimEnd('\') -eq $temp.TrimEnd('\') -and
            $work.Name -match '^mirror-remote-[0-9a-f-]{36}$') {
            Remove-Item -LiteralPath $work.FullName -Recurse -Force -ErrorAction Continue
        }
    }
}
if ($failed) { exit 1 }
