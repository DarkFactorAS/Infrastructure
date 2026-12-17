# Infrastructure

## AI skills

`.agents/skills` is a git submodule of the [AISkills](https://github.com/DarkFactorAS/AISkills) repository, which holds the AI skills and instructions that agents use. It tracks the `main` branch.

### Initialise after cloning

Clone with submodules in one step:

```bash
git clone --recurse-submodules <repository-url>
```

Or, if you have already cloned the repository:

```bash
git submodule update --init .agents/skills
```

### Bump by hand

To update to the latest `main` of AISkills:

```bash
git submodule update --remote .agents/skills
```

Then commit the updated `.agents/skills` pointer.

### Automatic bumps

Dependabot (`.github/dependabot.yml`, `gitsubmodule` ecosystem) opens a PR with a bump daily. These commits use the prefix `chore(skills)`.

### CI

CI and deploy workflows do not check out the submodule.

## Workflows

### infrastructure-config-deploy.yml (v2.0)

#### Purpose

The reusable workflow `.github/workflows/infrastructure-config-deploy.yml` renders `appsettings.<environment>.json` from the caller's template. It then:

- always encrypts the whole file with DFCommonLib.ConfigEncryptor (`dfconfig-encrypt`),
- always sets `IsConfigEncrypted` to `true`, and
- atomically writes only the encrypted file to `vars.CONFIG_SERVER_PATH/<config_destination_path>`.

The work is split into two jobs, because .NET cannot be installed on the self-hosted runners:

1. `encrypt` runs on `ubuntu-latest`. It renders, encrypts and verifies the config, then stores it base64-encoded in the **environment** secret `ENCRYPTED_CONFIG` of the calling repository.
2. `deploy` runs on `self-hosted-<environment>`. It decodes `ENCRYPTED_CONFIG`, checks that its SHA-256 matches what `encrypt` produced, and writes it to disk. It needs neither .NET nor the clear-text secrets.

Plain-text config is never written to the server. Any failure before the atomic replacement, including encryption or verification, fails the job and leaves the existing config in place. A failure in the cleanup step (which runs with `if: always()`) can still fail the job after the new config has replaced the old one.

#### Inputs

| Input | Required | Description |
| --- | --- | --- |
| `environment` | yes | Environment to deploy to. Also selects the runner (`self-hosted-<environment>`) and the template file `appsettings.<environment>.json`. |
| `config_source_path` | yes | Directory containing the environment-specific config templates. |
| `config_destination_path` | yes | Directory where the encrypted config file is written. The workflow joins it to `vars.CONFIG_SERVER_PATH` as `<CONFIG_SERVER_PATH>/<config_destination_path>` without validating it. Keeping the path below `CONFIG_SERVER_PATH` is a convention, not an enforced rule: `..` segments (for example `../../etc`) resolve outside the root on the runner. Pass only trusted relative paths without `..`. |
| `config_settings` | no | Optional config groups: `accountserver`, `bugreportweb`. |

#### Secrets

Required:

- `CONFIG_ENCRYPTIONKEY`: key used to encrypt the config.
- `NUGET_TOKEN`: token used to install DFCommonLib.ConfigEncryptor. It needs `read:packages` on the DarkFactorAS GitHub Packages feed.
- `CONFIG_SECRET_WRITE_TOKEN`: token used to write `ENCRYPTED_CONFIG`, since `GITHUB_TOKEN` cannot write secrets. Use a fine-grained token limited to the calling repositories with the `Environments: read and write` permission, or a classic token with the `repo` scope.

Managed by the workflow:

- `ENCRYPTED_CONFIG`: created and overwritten on every run. Do not set it by hand. The base64 value is limited to 48 KB, which is about 36 KB of encrypted config.

Optional at call time, but checked at runtime:

- `DATABASE_USERNAME` and `DATABASE_PASSWORD`: always required by the job.
- `ACCOUNTSERVER_CLIENTID` and `ACCOUNTSERVER_CLIENTSECRET`: required when `config_settings` includes `accountserver`.

Use `secrets: inherit`. A caller that lists its secrets explicitly must also pass `ENCRYPTED_CONFIG: ${{ secrets.ENCRYPTED_CONFIG }}`, otherwise it is empty in the `deploy` job.

There is one `ENCRYPTED_CONFIG` per repository and environment, so do not run several config deploys for the same environment in parallel. If they collide, the checksum test fails the job instead of deploying the wrong config.

#### Variables

- `DATABASE_SERVER`
- `DATABASE_NAME`
- `DATABASE_PORT`
- `DATABASE_SSLMODE`
- `CONFIG_SERVER_PATH`
- `ACCOUNTSERVER_URL` (required when `config_settings` includes `accountserver`)
- `ACCOUNTSERVER_SCOPE` (required when `config_settings` includes `accountserver`)
- `BUGREPORTSERVER_URL` (used when `config_settings` includes `bugreportweb`)

#### Example caller

```yaml
jobs:
  deploy-config:
    uses: DarkFactorAS/<this-repo>/.github/workflows/infrastructure-config-deploy.yml@v2.0
    with:
      environment: staging
      config_source_path: config
      config_destination_path: myapp
      config_settings: accountserver,bugreportweb
    secrets: inherit
```

#### Migration from v1.x

v2.0 is a breaking change. Callers pinned to `@v1.x` keep working. To move to `@v2.0`:

1. Add the `CONFIG_ENCRYPTIONKEY`, `NUGET_TOKEN` and `CONFIG_SECRET_WRITE_TOKEN` secrets.
2. Make sure the application can decrypt a config where `IsConfigEncrypted` is `true`.

The draft's v1.10 and the `encrypt_config` input were dropped in favour of mandatory encryption.

#### Known risk

DFCommonLib.ConfigEncryptor is installed unpinned, so the latest version is used on every run. A broken release of the tool makes every config deploy fail until it is fixed. If that happens, pin `--version` in the install step.

#### Runner notes

.NET and the encryption tool are only installed on the GitHub-hosted runner. Both jobs reference the environment, so an environment with required reviewers asks for approval twice. Each job has a timeout of 10 minutes.
