<!--
SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
SPDX-License-Identifier: CC-BY-SA-4.0
-->

# Ghaf Infra

This repository declaratively defines the NixOS configuration for the [Ghaf](https://github.com/tiiuae/ghaf) CI/CD infrastructure. All host configurations (including secrets) are version-controlled here.

## Overview

The infrastructure includes:

- **Jenkins CI environments** (prod, dev, dbg, release) hosted at Hetzner, plus a [UAE prod environment](./docs/architecture.md#uae-site)
- **Multi-architecture remote builders** for x86_64 and aarch64
- **On-prem test agents** with connected hardware devices
- **Supporting services**: monitoring, logging, authentication, [Nebula](./docs/nebula.md) overlay network, [NetHSM](./docs/nethsm.md) hardware signing, and an OCI container registry
- **Secrets management** via [sops-nix](https://github.com/Mic92/sops-nix) (see [architecture overview](./docs/architecture.md#secrets-management))

For an interactive map of how these pieces work together, with step-by-step walk-throughs of a PR, a merge to main and a release, see the [CI map](https://tiiuae.github.io/ghaf-infra/).

## Getting Started

This document assumes you have [`nix`](https://nixos.org/download.html) with flakes support.

Clone this repository:

```bash
❯ git clone https://github.com/tiiuae/ghaf-infra.git
❯ cd ghaf-infra
```

Enter the development shell:

```bash
❯ nix develop
```

All commands referenced in the documentation are executed inside the nix-shell.

## Development

The dev shell includes pre-commit hooks that run automatically on
`git commit`. See [`nix/git-hooks.nix`](./nix/git-hooks.nix) for the
full list. To run the hooks manually:

```bash
nix fmt
```

This includes the Python tests in `tests/test_tasks.py` and the Jenkins
pipeline tests in `tests/jenkins/`. Most hooks check all files; pylint checks
only changed Python files.

To evaluate the flake without building derivations, using the same command as CI:

```bash
nix flake check --option allow-import-from-derivation false --no-build
```

To run the full check suite including builds:

```bash
nix flake check
```

NixOS VM tests are separate flake outputs under `tests`, outside the hooks and
`nix flake check`. For example, to run the
[scheduled deployment test](./tests/scheduled-deployment.nix):

```bash
nix build -L .#tests.scheduled-deployment
```

The [VM tests workflow](./.github/workflows/vm-tests.yml) runs them on every PR.

## Directory Structure

```
ghaf-infra
├── docs/               # Documentation (see Documentation section below)
├── hosts/              # NixOS host configurations
│   ├── builders/       # Remote builder machines
│   ├── hetzci/         # Jenkins CI environments (see hetzci/README.md)
│   ├── nethsm-gateway/ # Tampere signing gateways and shared configuration
│   ├── testagent/      # On-prem test agents
│   ├── uae/            # UAE CI, test agents, and signing gateway
│   ├── ghaf-*/         # Supporting services (monitoring, auth, registry, etc.)
│   └── machines.nix    # Canonical host inventory (modules, systems, deploy metadata, IPs, keys)
├── keys/               # Signing public keys and certificates
├── modules/            # Shared NixOS modules
├── nix/                # Flake plumbing (deployments, apps, git-hooks)
├── pkgs/               # Custom packages
├── scripts/            # Operational scripts
├── slsa/               # Provenance definitions and attestation policies
├── tests/              # Python and Jenkins pipeline tests
├── users/              # Admin user configurations
└── tasks.py            # Invoke tasks (see docs/tasks.md)
```

## Documentation

- [CI map](https://tiiuae.github.io/ghaf-infra/): interactive overview of the CI hosts, environments and services
- [Architecture overview](./docs/architecture.md): how all the pieces fit together
- [Adding a new host](./docs/adding-a-host.md): host configuration and first install
- [Flashing the Raspberry Pi CM4](./docs/flashing-cm4.md) to provision the power measurement host
- [Deployment tasks](./docs/tasks.md): install, reboot, and other operational tasks
- [Deploying with deploy-rs](./docs/deploy-rs.md): how to deploy configuration changes
- [Baseline reset](./docs/baseline-reset.md): disposable CI host storage and update procedure
- [Scheduled deployment](./docs/scheduled-deployment.md): weekly self-deployment, alerts and holds
- [Monitoring](./docs/monitoring.md): Grafana and Prometheus setup
- [Nebula overlay network](./docs/nebula.md): network connectivity between hosts
- [NetHSM hardware signing](./docs/nethsm.md): hardware-backed signing
- [Jenkins authentication](./docs/jenkins-authentication.md): Jenkins auth setup
- [Jenkins test agents](./docs/jenkins-testagents.md): on-prem test agents
- [Standalone Jenkins consumers](./docs/jenkins-consumers.md): controller and agent module interfaces
- [Jenkins CI development](./hosts/hetzci/README.md): developing the CI environment

## Common Tasks

- **Deploy configuration changes**: [deploy-rs](./docs/deploy-rs.md)
- **Add a new host**: [adding a host](./docs/adding-a-host.md)
- **Add a remote builder user**: add their SSH key to
  [developers.nix](./users/teams/developers.nix), then deploy
- **Onboard a new admin**: add their user to [users/](./users/),
  optionally add their age key to [.sops.yaml](.sops.yaml) and run
  [`inv update-sops-files`](./docs/tasks.md#update-sops-files), then deploy
- **Manage secrets**: [secrets management](./docs/architecture.md#secrets-management)
- **Install, reboot, and other operational tasks**: [tasks](./docs/tasks.md)

**Note**: Hosts may be reinstalled at any time. Do not store important
data outside the configurations in this repository, including in `/home`
directories on the hosts. The ci-dbg and ci-release controllers and builders
use [baseline reset](./docs/baseline-reset.md) and discard local changes on
every reboot.

## License

This project is REUSE-compliant. See [`LICENSES/`](./LICENSES/) and the SPDX headers in each file.
