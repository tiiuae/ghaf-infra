<!--
SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
SPDX-License-Identifier: CC-BY-SA-4.0
-->

# Standalone Jenkins consumers

Import `nixosModules.jenkins` and `nixosModules.testagent` into your own host
configurations. Keep hardware, disks, users, secret provisioning and trust
policy in the consumer. These modules do not require importing a production host
or the Ghaf host inventory.

Hetzner consumers can import `nixosModules.hetzner-cloud` or
`nixosModules.hetzner-robot` directly without a `machines` argument, SOPS or the
monitoring module. The monitoring module uses the private Loki endpoint for
inventory hosts with an internal IP and the public endpoint for other hosts.
Standalone users set `services.monitoring.logs.lokiAddress` explicitly. For the
public Ghaf endpoint, a declared SOPS `loki_password` secret supplies the
default password file; hosts own its declaration and permissions.
`nixosModules.azure` provides the guest profile, EFI tooling, a redistributable
firmware default, Azure agent, cloud-init, networking and Hyper-V drivers. It
requires neither inventory nor monitoring; consumers do not need an additional
`qemu-guest.nix` import or `efibootmgr` package declaration. Disk layout and
bootloader selection remain host configuration, as do Nix tuning and sudo policy.

Scheduled deployment is separate. Neither role module imports it or
baseline-reset. To use it, explicitly import `nixosModules.scheduled-deployment`
and enable `services.scheduled-deployment` in the host. The role modules then
activate their drain and post-deployment checks. Downstream hosts must also set
its `repository` to their own infrastructure repository.

## Shared Nix settings

Import `ghaf-infra.nixosModules.nix-settings` for shared Nix defaults, including
the `nix.caches` option:

```nix
{
  imports = [ ghaf-infra.nixosModules.nix-settings ];

  nix.caches = [ "nixos-org" "ghaf-dev" ];
  nix.gc = {
    # Opt in to scheduled collection.
    automatic = true;
    dates = "daily";
    keepSystemGenerations = 3;
  };
  nix.settings = {
    min-free = 10 * 1024 * 1024 * 1024;
    max-free = 40 * 1024 * 1024 * 1024;
  };
}
```

The module enables flakes and the Nix command, lets remote builders use
substitutes, and supplies overridable daemon scheduling and OOM-score defaults.
It trusts `root` and `@wheel`; service modules can add their own trusted users.
Use `nix.settings.trusted-users = lib.mkForce [ "root" ];` for a restricted list.

Disk-pressure GC defaults apply independently of scheduled garbage collection:
when free space drops below `nix.settings.min-free`, Nix collects garbage until
`nix.settings.max-free` is available or there is no more garbage. The default
thresholds are 20 GiB and 200 GiB, checked every 5 seconds; choose values
appropriate to the host's disk.

The module prunes system profiles daily at 03:00 through the separate
`trim-profiles` service, keeping `nix.gc.keepSystemGenerations` generations
(default 3). This timer runs even when scheduled GC is disabled, so old
generations stop rooting store paths without collecting reusable build outputs
until disk space is needed.

`nix.gc.automatic` opts into scheduled garbage collection and GC retries on
failure. It defaults to `false`, including for hosts importing `common`, so
builders retain reusable build outputs until disk space is needed.
`nix.gc.dates`, `options`, `randomizedDelaySec`, and `persistent` retain their
native NixOS meanings. Age-based deletion in `options` may remove additional
generations.

`nix.caches` defaults to `[ "nixos-org" ]`. Available names are `nixos-org`,
`ghaf-dev`, `ghaf-dbg`, and `ghaf-release`. An empty list adds no named caches;
normal NixOS cache defaults still apply. Add custom caches through native
`nix.settings.substituters` and `nix.settings.trusted-public-keys`.

This module needs no `self`, `inputs`, or inventory arguments and imports no
monitoring or secret provisioning. Hosts own unfree-package policy,
boot configuration and deployment policy. Set `system.configurationRevision`,
`nix.registry`, and `nix.nixPath` explicitly using the consumer's own flake when
needed. The existing `common` module imports `nix-settings` and retains Ghaf's
cache selection and other site policy.

## Controller jobs and agent registrations

```nix
services.ghaf-jenkins = {
  enable = true;
  envType = "dev";
  url = "https://jenkins.example.org";
  provenanceTrustPolicyFile = ./provenance.yaml;
  releasePolicyFile = ./release.yaml;

  jobs.build = {
    scriptFile = ./build.groovy;
    description = "Build local targets through the ghafInfra library";
  };
  jobs.ghaf-hw-test = { };
  agents.lab = {
    hostName = "lab-agent";
    publicKey = "ssh-ed25519 ...";
    variant = "dev";
    devices = [ "lenovo-x1" ];
  };
};
```

All pipelines are declared through `jobs`. `scriptFile` defaults to the bundled
`pipelines/<attribute-key>.groovy`; set it explicitly for a consumer-owned script.
For example, `jobs.ghaf-hw-test = { };` loads the bundled hardware test
pipeline. The script is copied unchanged and loaded as a sandboxed Pipeline
definition. Dollar signs and Groovy interpolation need no extra escaping. Job
names must be flat names containing letters, digits, underscores, dots or
hyphens.

Set `name` to rename any job while retaining its bundled pipeline:

```nix
services.ghaf-jenkins.jobs = {
  ghaf-main.name = "custom-main";
  ghaf-hw-test.name = "custom-hw-test";
};
```

The attribute key selects the script; `name` defaults to that key and controls
the Jenkins job name, startup reloads, artifact paths, and publishing identity.
Names must be unique. Hardware-test triggers, result collection, nightly
poweroff, and release publishing follow the configured names of `ghaf-hw-test`,
`ghaf-hw-test-manual`, and `ghaf-release-candidate` respectively.

Each completed hardware job gets a `test-results/<test-path-key>/result.json`
in the parent build's artifacts, also included in the OCI test-results archive.
Its optional `stages` list records Graph View statuses (`success`, `failure`,
`unstable`, `skipped`, `aborted`), stage IDs, parent IDs, start times and durations
in milliseconds, plus recorded errors and warnings. The overall `status` remains
the downstream job result. A `reason` summarizes the first stage with an error
and a status of `failure`, `aborted`, or `unstable`, including failures before
Robot starts. These fields are also included in the target's aggregate
`test-results.json`.

The collector uses controller-local read-only Jenkins API access as
`pipeline-diagnostics`. It exports short error and warning summaries with
credential-pattern redaction. Console output and stack traces stay in Jenkins.
For failed Robot invocations, the error uses the first nonempty failed test
status message or falls back to a failed suite status message. The error's
`output_xml` points to the archived XML relative to the hardware job's artifact
root. The XML is also copied into the parent result directory. When a Robot
message is unavailable, the error keeps the short Jenkins exception message.
When the exception message is unavailable, the error uses a fixed fallback.
A failed step lookup records a gap in `stage_results_error` and collection
continues for later steps. Existing artifacts without stage information remain
valid.

Bundled hardware-test jobs accept `parameterDefaults` for `CI_TEST_REPO_URL`,
`CI_TEST_REPO_BRANCH`, `DEVICE_TAG`, and `TESTAGENT_HOST`. For example, reuse the
manual pipeline under a consumer's job name without copying it:

```nix
services.ghaf-jenkins.jobs.ghaf-hw-test-manual = {
  name = "robots-hw-test-manual";
  parameterDefaults = {
    CI_TEST_REPO_URL = "https://github.com/tiiuae/ghaf-robots-test-automation.git";
    CI_TEST_REPO_BRANCH = "main";
    DEVICE_TAG = "orin-nx";
    TESTAGENT_HOST = "prod";
  };
};
```

These are form defaults; explicit build parameters take precedence. Without
overrides, the test repository remains `tiiuae/ci-test-automation` on `main`.
The manual job's device and host choices come from enabled `agents` registrations,
including offline agents. A configured device or host default is selected first
only if it is registered. Both choices retain a blank option for automatic device
selection and any available host. With no registered agents, only the blank
options remain. Nightly poweroff always selects `dev` hardware, regardless of the
manual job's configured host default. Signing and secure-boot options remain
always visible.

Each `agents` entry declares its device nodes and SSH account. Set
`enable = false` for an unprovisioned registration. Enabled entries require a
public key. Node names default to `<variant>-<device>`. When two agents share a
variant and device label, give each a unique `nodeNamePrefix` if they need to
connect to the same controller simultaneously. Configure the same prefix in its
`services.testagent`. Interchangeable agents may share identical node
definitions; those are registered once. Conflicting definitions with the same
name are rejected. Nodes retain device and `<variant>-<device>` labels for
pipeline selection.

Jobs default to `reloadOnStartup = true`, invoking them with `RELOAD_ONLY=true`
after Jenkins starts. Disable this for a job that should not run at startup:

```nix
services.ghaf-jenkins.jobs.build.reloadOnStartup = false;
```

The script must handle that parameter by refreshing its parameters and returning
without building. Only jobs with startup reload enabled are scheduled; arbitrary
Jenkins jobs are never discovered and scheduled. Existing controllers retain
their startup reloads through this per-job setting. On every boot, Jenkins
configuration is reset before Configuration as Code recreates it. Cleanup
deletes root XML files, node definitions and top-level job config files. Declare
configuration in Nix and Configuration as Code; changes made only through the
Jenkins UI do not persist across boots.

## Signature verification

Build one verification toolset per platform and use it on both controllers
and test agents. The factory accepts certificate directories keyed by the
PKCS#11 token name. For `pkcs11:token=NetHSM;object=provenance-release`,
configure `certificateDirectories.NetHSM` and name the certificate
`provenance-release.pem`. Replace `NetHSM` with your token's name if different.

```nix
{ pkgs, inputs, ... }:
let
  verificationTools = inputs.ghaf-infra.lib.mkVerificationTools {
    inherit pkgs;
    certificateDirectories.NetHSM = [
      ./certificates/primary
      ./certificates/backup
    ];
  };
in
{
  services.ghaf-jenkins.verificationTools = verificationTools;
  services.testagent.verificationTools = verificationTools;
}
```

Set the relevant option on each host; the example shows both assignments.
For example, both directories can contain `provenance-release.pem` with
different regional certificates. Verification tries matching files until one
succeeds, skipping absent files. Unknown tokens and signatures that match no
trusted certificate fail. Gateway names, addresses, and availability do not
affect verification.

The factory returns `verify-signature`, `policy-checker`,
`archive-ghaf-release`, and its `ghaf-fetch` dependency. For standalone use,
install packages from the same toolset. `policy-checker` and archiving select
that toolset's verifier even when another verifier is on `PATH`. Configuration
is embedded in the packages; environment variables do not override it.

The defaults use both Ghaf NetHSM certificate directories. Supplying a custom
toolset replaces those defaults completely. The release policy lists permitted
signing keys by purpose:

```yaml
signing_keys:
  image: ["pkcs11:token=NetHSM;object=GhafInfraSignECP256-release"]
  provenance: ["pkcs11:token=NetHSM;object=GhafInfraSignProv-release"]
  release: ["pkcs11:token=NetHSM;object=GhafInfraSignReleasePolicy"]
```

Release CEL criteria use these lists to authorize image and provenance signers.
Archiving checks all three purposes against the same lists in the trusted local
policy selected by `RELEASE_POLICY_FILE` (default:
`/etc/jenkins/release-policy.yaml`), independently of downloaded artifacts.
Configure the release-attestation signing URI under `signing.keys.release`;
attestations must record that signer as `predicate.signing_key` before signing.
Certificate changes require rolling out the updated toolset to every verifier.
The default verifier uses the Ghaf UEFI DB certificate. For a custom signing
installation, pass `uefiCertificate` to `mkVerificationTools` and configure the
provenance policy's UEFI signing key and signer rules. A Jenkins
controller uses its configured signing certificate for its own verification.
Standalone invocations can set `JENKINS_UEFI_CERTIFICATE_FILE` or pass
`--certificate` to `policy-checker`.
UEFI and OTA boot trust remain configured separately under `signing.certificates`.

## Publishing and target selection

Each target has a version 2 `manifest.json` describing how to use its output:

```json
{
  "schema_version": 2,
  "target": "packages.aarch64-linux.nvidia-jetson-orin-nx-debug",
  "source": {
    "repository": "https://github.com/tiiuae/ghaf",
    "revision": "<commit>",
    "flake_ref": "git+https://github.com/tiiuae/ghaf?rev=<commit>"
  },
  "output": { "path": "output" },
  "image": {
    "path": "output/signed_system.img.zst",
    "signature": {
      "path": "output/signed_system.img.zst.sig",
      "signing_key": "pkcs11:token=NetHSM;object=GhafInfraSignECP256"
    }
  },
  "attestations": {
    "provenance": {
      "path": "attestations/provenance.json",
      "signature": {
        "path": "attestations/provenance.json.sig",
        "signing_key": "pkcs11:token=NetHSM;object=GhafInfraSignProv"
      }
    },
    "uefi_provenance": {
      "path": "attestations/uefi-provenance.json",
      "signature": {
        "path": "attestations/uefi-provenance.json.sig",
        "signing_key": "pkcs11:token=NetHSM;object=GhafInfraSignProv"
      }
    }
  }
}
```

All paths are relative to `manifest.json`. The complete `output.path` directory
is retained, published as individual files, and archived, including files not
named in the manifest. Unsigned outputs use a writable directory of symlinks to
the original Nix output; signed outputs preserve everything returned by the
signer, with no renaming. Downloads and release archives contain the file
contents rather than links to the builder's Nix store.

`image` points to the main flashable image in the final output. It is required
unless `no_image` or `sysupdate` is enabled.
Selection considers `.img`, `.raw`, `.iso`, and their `.zst` variants, preferring
the files nearest the output directory root. A unique image there is selected;
for example, a top-level disk image takes precedence over `recovery/boot.img`.
Set `image_path: 'relative/path.img.zst'` in a pipeline target config to select an
explicit path within the final output. For UEFI signing, use the unsigned input
path; collection prefers `signed_<input-basename>` when present in the signed
output, falling back to the configured path.
Only this main image gets a detached CI signature, alongside the image.
An image target that requests UEFI signing requires signed provenance from both
the Nix build and the signing step. Jenkins records the request in the manifest
and in the signed Nix statement, and records the SHA-256 of each build
attestation in the manifest. The build verifies the UEFI chain before publishing
or starting hardware tests.

Sysupdate targets use an optional `sysupdate` entry with `path` and `signature`
fields pointing to the finalized OTA manifest and its signature. Its payloads
are described by that OTA manifest, without repeating them in the CI manifest.
Sysupdate publishing retains the OTA layout: the OTA manifest is the OCI config,
and its signature and payloads are layers. The CI manifest is not published there.
The `no_image: true` target option disables image selection, UEFI signing,
image signatures, and hardware tests. It cannot be combined with `image_path`.
The output is still collected. Sysupdate targets cannot set `image_path` or tests.

The independent `publish_oci` target option defaults to `!no_image`, preserving
publishing for image and sysupdate targets and opting other packages out by
default. Set `no_image: true, publish_oci: true` to publish a package without an
image, or `publish_oci: false` to disable publishing for an image target. The
global registry setting must also be enabled. Test-result referrers and release
attestations are only published when the target is published. Existing release
policy checks still exclude `no_image` targets.

The release candidate pipeline's `All targets` set includes the AGX and NX
`debug-from-x86_64-flash-script-closure` packages. Their complete outputs are
published to OCI with signed Nix build provenance. They skip image signing and
hardware tests. The release archiver requires signed images and release policy
attestations, so these closure packages are not included in the permanent release
archives.

In `ghaf-manual`, use `CUSTOM_CLOSURE_TARGET` for Orin flash closure packages.
The target must end with `-closure`, for example
`packages.x86_64-linux.nvidia-jetson-orin-nx-debug-from-x86_64-flash-qspi-closure`.
This sets `no_image: true, publish_oci: true, provenance: false` and skips hardware
tests and UEFI signing for that target. The complete output, including
`flash-closure.tar.gz` and `launcher.sh`, is published together. Download it with
`nix run .#ghaf-fetch -- --primary <OCI-reference>`, run it with
`bash output/launcher.sh` (launcher.sh loses its executable bit in publishing).
Use `CUSTOM_GHAF_TARGET` for images and `CUSTOM_ORIN_FLASH_SCRIPT` for scripts used
by Orin flash execution.

Output links must resolve within the Nix store or the target's staging directory.
Dangling links, cycles, and special files fail validation before collection or
signing. The publisher checks upload paths again.

Version 2 release archives require `archive-ghaf-release.sh -o <tag>` so the full
output is retrieved by OCI digest and bound to the signed release attestation.
Local `-a` input does not authenticate additional output files.

Both hardware-test jobs resolve OCI tags to a digest before reading the build
metadata. They pull the Nix provenance and, when requested, the distinct UEFI
provenance referrer by the hashes in the embedded manifest. The exact file
selected for flashing must match the signed provenance and have a valid
detached image signature. For builds without UEFI signing, Nix provenance
records the flash image path relative to `output/` and its SHA-256 in
`predicate.buildDefinition.internalParameters.flash_image`. Rebuild older
non-UEFI images that lack this binding before flashing them through these jobs.
Flashing a Secure Boot device requires an authenticated UEFI request, including
when the device is selected by tag. The automated job requires a build finished
within six hours. The manual job can flash older verified images and accepts an
empty `OCI_IMAGE_REF` to test the image already on the device.

The pipeline decides which targets request UEFI signing. Release evaluation
and archival verify the bound statements and each file returned by the signer
when UEFI signing was requested. Bundle verification checks signatures against
the configured certificates and requires custom provenance policies to list
the allowed key URIs for each signed `builder.id` under `signing_keys.provenance`.
Release evaluation also requires the release provenance keys and the upstream
Ghaf repository.
Archival applies the trusted local provenance policy from
`PROVENANCE_POLICY_FILE`, defaulting to `/etc/jenkins/provenance-trust-policy.yaml`.
It verifies historical statements without the automated job's freshness window.
Version 2 releases and OCI flashing require build manifests with attestation
hashes and an explicit signing decision. Legacy v1 releases retain their image
layout and signature checks.

Consumer-facing changes from v1 are `images/` to `output/`, manifest schema v2,
and OCI artifact type `application/vnd.ghaf.image.v1` to
`application/vnd.ghaf.output.v1`. Sysupdate keeps its OTA manifest config and
payload media types, but no longer publishes detached per-payload `.sig` layers;
the finalized OTA manifest and its signature authenticate the payload digests.

`services.ghaf-jenkins.registry.namespace` defaults to `"ghaf"`. OCI outputs use
`<namespace>/<job-name>/<target>`, keeping the job name unchanged and removing
the target's `packages.` prefix. Job names must be valid lowercase OCI
repository components when publishing.

`services.ghaf-jenkins.registry.username` defaults to `"jenkins"` and sets
`OCI_USERNAME` for OCI publishing and Cosign. Set it to the project's upload
account, such as `"robots-jenkins"`, and point `registry.passwordFile` to a file
containing the matching plaintext password.

Set `services.ghaf-jenkins.provenanceRepository` to the consumer's
infrastructure repository. It defaults to `https://github.com/tiiuae/ghaf-infra`
and changes `externalParameters.workflow.repository` in provenance. The build
target's repository and the provenance build-type URI keep their own identities.

Consumer pipelines can select a device directly in a target map:

```groovy
def targets = [
  [
    target: 'packages.aarch64-linux.delivery-orinnx-lab',
    device_tag: 'orin-nx',
    test_tags: [
      'orin-nxANDrelayboot',
      'orin-nxANDark',
    ],
    sbom: true,
  ],
]

pipelineExecution.create_pipeline(targets)
```

The optional `device_tag` supplies the default device for the target's tests and
is forwarded as `DEVICE_TAG` to the hardware job. It uses the existing device
labels, such as `orin-nx`, rather than matching the build target's name. A
device explicitly selected in an individual `tests` entry takes precedence.
Omitting the field preserves the existing inference and per-test configuration.

`test_tags` is an ordered list of complete Robot include-tag expressions. The
list runs in one hardware-test job, on one allocated agent, with one Robot
invocation per expression. The example runs `orin-nxANDrelayboot` followed by
`orin-nxANDark`. Expressions are passed unchanged and quoted; device filtering
belongs in the expression, while `device_tag` selects the Jenkins agent.

Boot handling matches the manual hardware-test job. There is no implicit boot
test: include a boot expression explicitly when needed. If an expression
containing `boot` fails, subsequent expressions are marked skipped. Other
failures mark the job failed while allowing later expressions to run. Each
invocation saves its outputs in `test-1`, `test-2`, and so on, and all results
are archived together.

Use either `test_tags` or the legacy `testset` selector. An empty list schedules
no tests. Each explicit `tests` entry can also provide its own `test_tags` list.
Existing `testset` callers retain their predefined stages and boot gating. The
automatic hardware job receives the list as a JSON `TEST_TAGS` parameter, which
takes precedence over `TESTSET`; the manual job's existing free-form `TEST_TAGS`
parameter is unchanged.

The manual hardware job also quotes its free-form tag expression and saves each
invocation's outputs in a directory named after that expression, such as
`relaybootANDorin-nx` or `relay-turnoff`.

The optional `create_pipeline` options map accepts `hw_test_params`, a map of
additional string parameters forwarded to hardware jobs. For example:

```groovy
pipelineExecution.create_pipeline(targets, null, null, [
  hw_test_params: [
    GHAF_FLAKE_REF: 'github:tiiuae/ghaf/<pinned-commit>',
    CI_TEST_REPO_URL: 'https://github.com/tiiuae/ci-test-automation-ghaf-robots.git',
    CI_TEST_REPO_BRANCH: 'main',
  ],
])
```

This allows an image from a downstream repository to use a public pinned Ghaf
flash script. Test selection belongs in the target's `test_tags` or legacy
`testset` field; empty extra parameter values are omitted.

## Background Git authentication

Both role modules provide `programs.git.credentials`. Configure it on every
controller or agent that clones private repositories:

```nix
programs.git.credentials."https://github.com/tiiuae" = {
  username = "x-access-token";
  passwordFile = config.sops.secrets.github-token.path;
};

sops.secrets.github-token = {
  owner = "jenkins";
  mode = "0400";
};
```

Entries are keyed by HTTPS credential-context URLs, so credentials can be scoped
to a host or repository path. Git reads the configured runtime file through a
credential helper; tokens never enter the Nix store or checkout URLs. An
unreadable or missing file supplies no credentials. Provisioning and ownership
remain the host's responsibility.

Normal Git clone, fetch and ref-discovery commands use the helper automatically,
including Jenkins's default command-line Git backend. No per-checkout
`credentialsId` or private-repository branch workaround is required. JGit uses a
different backend; keep the default CLI implementation for this setup.
Matching host credentials take precedence over Jenkins job credentials. A host
token without access to the repository can block checkout even when the job's
own token has access. Scope the credential-context URLs narrowly or grant the
host token access to all repositories matching those URLs.
Credentials are available to any job or process that can read their runtime
file. Nix's `github:` fetcher uses its own access-token configuration; this
option configures Git HTTPS authentication.

## Agent hardware and runtime files

```nix
services.testagent = {
  enable = true;
  variant = "dev";
  devices = [ "lenovo-x1" ];
  controllerSshKeyFile = config.sops.secrets.agent-ssh-key.path;
  testCredentialFiles = {
    dut-pass = config.sops.secrets.dut-pass.path;
    switch-token = config.sops.secrets.switch-token.path;
    switch-secret = config.sops.secrets.switch-secret.path;
  };
  provenanceTrustPolicyFile = ./provenance.yaml;
  tooling.usbSdmux.enable = false;
};

sops.secrets = lib.genAttrs [ "agent-ssh-key" "dut-pass" "switch-token" "switch-secret" ] (_: {
  owner = "jenkins";
  mode = "0400";
  restartUnits = [ "start-agents.service" ];
});

services.testagent.testConfig = {
  addresses = {
    relay_serial_port = "NONE";
    LenovoX1-1 = {
      location = config.networking.hostName;
      device_id = "your-dut-id";
      netvm_hostname = "ghaf-your-device";
      device_ip_address = "192.0.2.10";
      ext_drive_by-id = "/dev/ssdX1";
      usbhub_serial = "YOUR_ACRONAME_HUB";
      switch_bot = "your-power-switch";
      threads = 20;
    };
  };
};
```

Use the `devices` list to select Jenkins device nodes. Keep SSD symlinks, USB
hub settings and other hardware-specific udev rules in the host configuration,
alongside its JSON. There is no separate device schema.

`testConfig` accepts arbitrary JSON content and writes it unchanged to
`/etc/jenkins/test_config.json`. No fields or defaults are added. It defaults to
`null`, which leaves the file unmanaged; existing hosts can continue defining
`environment.etc."jenkins/test_config.json"` directly.

Import sops-nix alongside the agent module and configure its encrypted secret
file and decryption identity in the host. Robot reads credentials directly from
`/run/secrets/<credential-name>`. Set `owner = "jenkins"`, `mode = "0400"`, and
`restartUnits = [ "start-agents.service" ]` on each agent secret. An SSH client
key is independent of the machine's SSH server host key and its age identity.

Only supply credentials for the peripherals in use. Robot uses names such as
`dut-pass`, `plug-login`, `plug-pass`, `switch-token`, `switch-secret`,
`wifi-ssid`, `wifi-password`, `pi-login`, `pi-pass`, `test-server-login`,
`test-server-pass`, `fleetdm_enroll_secret`, and `fleetdm_api_token`. The host
supplies the credentials needed by its Robot suites; the module does not
validate or infer them from the hardware configuration.

`testCredentialFiles` maps credential names to decrypted runtime files:

```nix
services.testagent.testCredentialFiles = {
  dut-pass = config.sops.secrets.dut-pass.path;
  fleetdm_enroll_secret = config.sops.secrets.fleetdm_enroll_secret.path;
  fleetdm_api_token = config.sops.secrets.fleetdm_api_token.path;
};
```

It defaults to an empty attribute set; configure only the credentials in use.
Hosts declare and decrypt their SOPS secrets. The module never reads their
contents during evaluation or adds secrets to SOPS itself. Standard
`/run/secrets/<name>` paths are used directly. Other paths are exposed read-only
at Robot's expected locations inside each agent service. `controllerSshKeyFile`
defaults to the separate `ssh_host_ed25519_key` secret; the policy defaults to
the repository policy. Both can be overridden by consumers.

Jetson tooling is enabled for Orin labels. BrainStem and USB SD mux tooling
remain enabled by default; KMTronic is installed with `tooling.relayboard`.
Enable the coupled tooling and exporter flag only when the test configuration
specifies a relay serial port; leave it disabled when the port is `"NONE"`.
Override these defaults with `tooling.jetson.enable`,
`tooling.brainstem.enable`, and `tooling.usbSdmux.enable`. `extraPackages` adds
tools to user sessions and agent services.

## Moving agents between controllers

The controller connection remains mutable. Run these commands on the agent:

```sh
connect https://controller-one.example.org
connect https://controller-two.example.org
disconnect
```

Enrollment removes the selected controller's saved key from the Jenkins user's
known-hosts file and connects with `StrictHostKeyChecking=no`, allowing the key
to be replaced when the controller is reinstalled. Configure other SSH behavior
through the host's normal SSH configuration.

Each controller must authorize the agent's public key and declare matching node
names. `connect` updates the runtime environment and restarts the agent
services. No NixOS rebuild or fixed controller URL is required. Network access
to the selected controller on SSH and HTTPS is required.
