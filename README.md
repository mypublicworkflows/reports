# reports

## Run Mirror Remote locally

With Git for Windows installed, run the setup helper from the repository root:

```powershell
.\scripts\setup-mirror-profiles.ps1
```

Enter each profile name and its two HTTPS clone URLs, then press Enter at the
profile-name prompt to finish. The helper adds new profiles and leaves existing
ones unchanged. It does not ask for tokens or require the VPN.

The helper writes `%LOCALAPPDATA%\MirrorRemote\profiles.json` outside this
checkout. To configure profiles by hand, use this format:

```json
[
  {
    "name": "example",
    "source": "https://github.com/example/source.git",
    "destination": "https://gitlab.example.com/team/destination.git"
  }
]
```

Add one entry per pair. Use full HTTPS URLs without tokens. Git uses your
configured credential helper or prompts for credentials if needed. The GitHub
credential needs read access to the source and the GitLab credential needs write
access to the destination. No GitHub Actions secrets are read or changed.

Connect to the corporate VPN, then run from the repository root in PowerShell:

```powershell
.\scripts\mirror-remote.ps1 -Profile example
.\scripts\mirror-remote.ps1 -All
```

By default, the source's default branch is pushed to the same branch name on the
destination. Set optional `sourceBranch` and/or `destinationBranch` fields to
override those defaults. The script never force-pushes, pushes tags, or deletes
branches. With `-All`, it tries every profile and returns a nonzero exit code
if any profile fails.

### Optional: run without credential prompts

Create a dedicated `%LOCALAPPDATA%\MirrorRemote\.env` next to
`profiles.json`, **not** in the repo. For a profile named `My Project-Sync`,
use these keys:

```dotenv
MIRROR_MY_PROJECT_SYNC_GITHUB_USERNAME=your-github-username
MIRROR_MY_PROJECT_SYNC_GITHUB_PAT=your-github-read-token
MIRROR_MY_PROJECT_SYNC_GITLAB_PAT=your-gitlab-write-token
```

Repeat these entries for each profile. The prefix is `MIRROR_` plus the
profile name uppercased, with runs of non-alphanumeric characters replaced by
`_` and leading/trailing underscores removed from the name. Use plain
`KEY=value` lines without quotes. If the file exists, every selected profile
needs these three entries. The GitLab username defaults to `mirror` if
`MIRROR_MY_PROJECT_SYNC_GITLAB_USERNAME` is absent or blank. If the file is
absent, Git uses its normal credential helper. `-EnvPath` can point to a
different dedicated credentials file.

This file stores PATs in plaintext. Keep it outside the checkout, restrict
access to your Windows account, and don't include it in synced folders or
shared backups. Git Credential Manager is the safer option. The script does
not write these credentials to Git config or embed them in repository URLs.
