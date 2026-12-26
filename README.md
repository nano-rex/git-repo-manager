# git-repo-manager

`git-repo-manager` is a set of small Bash utilities for managing hosted Git repositories from a local folder: create, link, rename, list, verify, delete, clone, pull, and browse branches/tags/commits/releases.

## Scripts

There is one script per hosting provider, named `<provider>-manager.sh`:

| Script | Provider | Status |
|---|---|---|
| `github-manager.sh` | GitHub | available |
| `gitlab-manager.sh` | GitLab.com or self-managed GitLab | available |
| `gitea-manager.sh` | Gitea.com or self-hosted Gitea | available |
| `bitbucket-manager.sh` | Bitbucket | available |
| `gogs-manager.sh` | Gogs | available |
| `codeberg-manager.sh` | Codeberg | available |
| `forgejo-manager.sh` | Forgejo | available |
| `beanstalk-manager.sh` | Beanstalk | available |
| `codebase-manager.sh` | Codebase | available |
| `sourceforge-manager.sh` | SourceForge | available |
| `launchpad-manager.sh` | Launchpad | available |
| `aws-codecommit-manager.sh` | AWS CodeCommit | available |
| `azure-devops-manager.sh` | Azure DevOps | available |

`github-manager.sh` expects a GitHub personal access token with repo permissions and uses the GitHub REST API plus local `git`.

Each provider keeps its own config file in one shared folder:

```
~/.config/git-repo-manager/
├── github-config.env
├── gitlab-config.env
└── gitea-config.env
```

Set `GITHUB_REPO_CONFIG=/path/to/file` to use a different GitHub config file.
The old `~/.config/github-repo-manager/config.env` is still read (with a note)
until it is moved.

## Requirements

- `bash`
- `git`
- `curl`
- `python3`

## Setup

1. Create the config file:

```bash
./github-manager.sh init-config
```

2. Edit `~/.config/git-repo-manager/github-config.env` and set:

- `GITHUB_TOKEN`
- `GITHUB_OWNER`
- `GITHUB_OWNER_TYPE` (`user` or `org`)
- `DEFAULT_VISIBILITY`
- `DEFAULT_BRANCH`

Instead of storing the token in the config, set `GITHUB_TOKEN_FILE` to a
readable token file. The token is used for API and Git authentication but is
never written into the remote URL.

3. Optional: add more GitHub accounts as `[name]` sections in the same file (see [Multiple GitHub accounts](#multiple-github-accounts)).

4. Make sure the script is executable:

```bash
chmod +x github-manager.sh
```

## Multiple GitHub accounts

`github-manager.sh` can hold several GitHub tokens and switch between them.
All accounts live in `github-config.env`: the settings at the top are the
account named `default`, and each further account is a `[name]` section.

```bash
# Personal account (default)
GITHUB_TOKEN="github_pat_..."
GITHUB_OWNER="my-user"
GITHUB_OWNER_TYPE="user"
DEFAULT_VISIBILITY="public"
DEFAULT_BRANCH="main"

# Account used when none is given on the command line (set by account-use)
ACTIVE_ACCOUNT="work"

[work]
GITHUB_TOKEN_FILE="$HOME/work_token.txt"
GITHUB_OWNER="my-company"
GITHUB_OWNER_TYPE="org"
DEFAULT_VISIBILITY="private"

[side]
GITHUB_TOKEN="github_pat_..."
GITHUB_OWNER="my-other-user"
```

You can edit the file by hand or use the commands:

```bash
# token from a file (the path is stored, not the token)
./github-manager.sh account-add work my-company --org --token-file ~/work_token.txt
# token from stdin (hidden prompt when run in a terminal)
./github-manager.sh account-add side my-other-user < ~/side_token.txt

./github-manager.sh accounts              # list; * marks the account in use
./github-manager.sh account-use work      # switch (writes ACTIVE_ACCOUNT)
./github-manager.sh whoami                # show account, owner, and the token's login
./github-manager.sh --account side list   # use another account for one command
./github-manager.sh push ~/src/app -a side
./github-manager.sh account-use default   # back to the top settings
./github-manager.sh account-remove side --yes
```

The account is chosen in this order: `-a`/`--account <name>` (anywhere on the
command line), then the `GITHUB_ACCOUNT` environment variable, then
`ACTIVE_ACCOUNT` in the config, then `default`. Each command run with a
non-default account prints `# account <name> (<owner>)` to stderr.

A section must set its own `GITHUB_TOKEN` or `GITHUB_TOKEN_FILE` and
`GITHUB_OWNER` (`GITHUB_OWNER_TYPE` defaults to `user`); these never fall back
to the top of the file, so one account's token is never used with another
account's owner. `DEFAULT_VISIBILITY` and `DEFAULT_BRANCH` carry over from the
top unless the section sets them.

The config is read as `KEY="value"` lines rather than run as shell code:
quotes and trailing `# comments` are stripped, and `$HOME`, `${HOME}`, and a
leading `~` expand. Lines that are neither settings, comments, nor `[name]`
headers are reported by line number (their text is not printed, since it may
hold a token).

## Commands

```bash
./github-manager.sh list
./github-manager.sh create /home/user/github/myapp myapp private
./github-manager.sh push /home/user/github/myapp
./github-manager.sh --account work publish-copy /home/user/github/myapp --dry-run
./github-manager.sh rename /home/user/github/myapp myapp-new
./github-manager.sh sync-name /home/user/github/myapp
./github-manager.sh private myapp
./github-manager.sh public myapp
./github-manager.sh verify myapp
./github-manager.sh delete myapp --yes
```

Local git and browsing:

```bash
./github-manager.sh clone myapp /home/user/github/myapp
./github-manager.sh clone octocat/Hello-World ~/src/hello test
./github-manager.sh pull /home/user/github/myapp
./github-manager.sh pull /home/user/github/myapp main --rebase
./github-manager.sh fetch /home/user/github/myapp
./github-manager.sh status /home/user/github/myapp
./github-manager.sh branches /home/user/github/myapp   # local + remote-tracking refs
./github-manager.sh branches myapp                     # queried from GitHub
./github-manager.sh tags cli/cli
./github-manager.sh log myapp 10 main
./github-manager.sh releases cli/cli
```

## Behavior

- `create` ensures the repo exists and points the local directory at the GitHub remote
- `push` ensures the repo exists, sets `origin`, and pushes the current branch
- `publish-copy` pushes a cleaned copy of the history to another account (see [Cleaned copies](#cleaned-copies)) and leaves the folder and its `origin` alone
- `rename` renames the remote repo and updates local `origin`
- `sync-name` renames the remote repo to match the local folder name
- `private` / `public` change the visibility of an existing repository
- `verify` prints the repository identity, visibility, and URL
- `delete` asks for confirmation unless `--yes` is passed
- `clone` accepts a repo name (under `GITHUB_OWNER`), `owner/repo`, or any Git URL, plus an optional target dir and branch
- `pull` is fast-forward only by default; pass `--rebase` to rebase local commits instead
- `fetch` fetches `origin` with `--prune --tags`
- `status` shows origin, last commit, ahead/behind, and changed files
- `branches`, `tags`, and `log` read local refs when given a Git work tree path, otherwise they query the GitHub API (all pages)
- `releases` lists GitHub releases with draft/prerelease flags
- Every command prints the underlying `git`/`curl` call (prefixed with `$`) to stderr before running it, so piped output stays clean; the token is shown as `***` and askpass auth as `GIT_ASKPASS=<token-helper>`
- `clone`, `pull`, `fetch`, and the local forms of `branches`/`tags`/`log` work without a config file for public repos; the token is only handed to Git for `https://github.com/` remotes

## Cleaned copies

`publish-copy` keeps a second version of a repository in another account, for
example an organization, with another commit author and without some files or
names, in every version of the history:

```bash
./github-manager.sh --account work publish-copy ~/github/myapp            # the first time: writes a rules file to fill in
./github-manager.sh --account work publish-copy ~/github/myapp --dry-run  # builds and checks it, pushes nothing
./github-manager.sh --account work publish-copy ~/github/myapp            # creates the repo if needed, and pushes
```

The rules are in `~/.config/git-repo-manager/copies/<owner>/<repo>.conf`:

| Rule | Effect |
|---|---|
| `AUTHOR="name <email>"` | the commits are by this author |
| `AUTHOR_FROM="email"` | only the commits by this address change author (may repeat) |
| `DROP="path"` | the file or folder is left out of every version (may repeat); commits with nothing else in them go too |
| `REPLACE="old=>new"` | text replaced in files and commit messages, upper/lower case ignored (may repeat, in order) |
| `README_FROM="commit"` | versions before this commit show its `README.md` |

- Only commits on `DEFAULT_BRANCH` are published, not uncommitted changes, other branches, or tags.
- The result is checked before anything is pushed: a dropped path or a replaced text that is still there stops it. Renamed files are matched by the path they had in each version, so give every old path too.
- The same rules give the same commit ids, so later updates are ordinary pushes. After changing the rules or rewriting the source, `--force` is needed once. GitHub can still show the replaced commits to someone who has their ids; deleting and recreating the repository removes them.
- Never push the source branch to the copy directly: it brings everything back.

## Notes

- The tool initializes a local Git repository if the folder is not already a repo.
- `push` requires at least one commit before it can push.
- If `origin` already exists, the script tries to reuse the owner/repo name from that remote when it can parse it.

## Android Repo Repair Commands

Commands requested during the Graphene Plus/Zero source work:

```bash
cd /path/to/graphene-plus/android-source
repo init -u https://android.googlesource.com/platform/manifest -b android-12.1.0_r26
mkdir -p .repo/local_manifests
cp /path/to/graphene-plus/manifests/graphene-plus-android12.1.xml .repo/local_manifests/graphene-plus-android12.1.xml
REPO_JOBS=4 repo sync -c -j4 frameworks/base
```

Retry if the targeted sync stalls:

```bash
cd /path/to/graphene-plus/android-source
repo sync -c -j1 --force-sync --no-clone-bundle --no-tags frameworks/base
```

## Config File Example

```bash
GITHUB_TOKEN="ghp_your_token_here"
GITHUB_OWNER="your-account"
GITHUB_OWNER_TYPE="user"
DEFAULT_VISIBILITY="public"
DEFAULT_BRANCH="main"
```

### GitLab and Gitea

`gitlab-manager.sh` uses `GITLAB_REPO_CONFIG` and a GitLab personal/project
access token. Its config supports `GITLAB_URL` (default `https://gitlab.com`),
`GITLAB_OWNER`, and `GITLAB_OWNER_TYPE`.

`gitea-manager.sh` uses `GITEA_REPO_CONFIG` and a Gitea API token. Its config
supports `GITEA_URL` (default `https://gitea.com`), `GITEA_OWNER`, and
`GITEA_OWNER_TYPE` (`user` or `org`). Run each script with `init-config` to
create its provider-specific template.

Additional provider scripts are named `bitbucket-manager.sh`, `gogs-manager.sh`,
`codeberg-manager.sh`, `forgejo-manager.sh`, `beanstalk-manager.sh`,
`codebase-manager.sh`, `sourceforge-manager.sh`, `launchpad-manager.sh`,
`aws-codecommit-manager.sh`, and `azure-devops-manager.sh`. Each has its own
`<PROVIDER>_REPO_CONFIG` environment override and `init-config` command.
Provider-specific credentials and endpoint details belong in those generated
config files; credentials are not placed in Git remote URLs.
