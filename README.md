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
