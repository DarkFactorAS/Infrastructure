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

1. `encrypt` runs on `ubuntu-latest`. It renders, encrypts and verifies the config, encrypts the whole file once more with `openssl` (AES-256) and `CONFIG_TRANSFER_KEY`, and uploads it as an artifact that expires after 1 day.
2. `deploy` runs on `self-hosted-<environment>`. It downloads the artifact, removes the `openssl` layer, checks that the SHA-256 matches what `encrypt` produced, and writes the file to disk. That file is still encrypted by DFCommonLib.ConfigEncryptor. The job needs neither .NET, `CONFIG_ENCRYPTIONKEY` nor the clear-text secrets.

Keys named `Port` (any casing) must hold an integer. A string such as `"Port": "3000"` or `"Port": "DATABASE.PORT"` is rendered as a JSON number, so it is not encrypted and the application can read it as an `int`. To add more keys, extend `integer_keys` in the generate step.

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
- `CONFIG_TRANSFER_KEY`: key that protects the artifact passed between the jobs. At least 32 characters; create it with `openssl rand -base64 32`. Do not reuse `CONFIG_ENCRYPTIONKEY`.

Optional at call time, but checked at runtime:

- `DATABASE_USERNAME` and `DATABASE_PASSWORD`: always required by the job.
- `ACCOUNTSERVER_CLIENTID` and `ACCOUNTSERVER_CLIENTSECRET`: required when `config_settings` includes `accountserver`.

`secrets: inherit` is still supported.

#### Variables

- `DATABASE_SERVER`
- `DATABASE_NAME`
- `DATABASE_PORT` (must be an integer)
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

1. Add the `CONFIG_ENCRYPTIONKEY`, `NUGET_TOKEN` and `CONFIG_TRANSFER_KEY` secrets.
2. Make sure the application can decrypt a config where `IsConfigEncrypted` is `true`.

The draft's v1.10 and the `encrypt_config` input were dropped in favour of mandatory encryption.

#### Known risk

DFCommonLib.ConfigEncryptor is installed unpinned, so the latest version is used on every run. A broken release of the tool makes every config deploy fail until it is fixed. If that happens, pin `--version` in the install step.

#### Runner notes

The config file is written with owner `<runner user>`, group id `1654` and mode `640`. 1654 is the user and group the containers run as (the `app` user of the Microsoft .NET images), so only they and the runner user can read the file. The group must exist on the server and the runner user must be a member of it, otherwise the job fails:

```bash
sudo groupadd -g 1654 dotnetapp          # skip if a group with id 1654 already exists
sudo usermod -aG 1654 <runner user>
sudo systemctl restart 'actions.runner.*'
```

Every directory above the file must also be traversable by group 1654, otherwise the application cannot read the file.

.NET and the encryption tool are only installed on the GitHub-hosted runner. The self-hosted runner needs `openssl`. Both jobs reference the environment, so an environment with required reviewers asks for approval twice. Each job has a timeout of 10 minutes.
