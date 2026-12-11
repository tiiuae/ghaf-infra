// SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
// SPDX-License-Identifier: Apache-2.0
package main

import (
	"context"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"strings"
	"time"

	"github.com/google/cel-go/cel"
	"github.com/urfave/cli/v3"
)

var (
	signerStorePath = regexp.MustCompile(`^/nix/store/[0-9abcdfghijklmnpqrsvwxyz]{32}-([^/]+)/bin/([^/]+)$`)
	sha256Hex       = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

func validRelativePath(path string) bool {
	return path != "." && fs.ValidPath(path)
}

func bundleFile(dir, path string, allowNixStore bool) (string, error) {
	root, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return "", err
	}
	resolved, err := filepath.EvalSymlinks(filepath.Join(root, path))
	if err != nil {
		return "", err
	}
	relative, err := filepath.Rel(root, resolved)
	inNixStore := allowNixStore && strings.HasPrefix(resolved, "/nix/store/")
	info, statErr := os.Stat(resolved)
	if (!inNixStore && (err != nil || !filepath.IsLocal(relative))) || statErr != nil || !info.Mode().IsRegular() {
		return "", fmt.Errorf("artifact must be a file within the bundle: %q", path)
	}
	return resolved, nil
}

func verifiedAttestationDigest(dir string, attestation any) (string, error) {
	path := stringAt(attestation, "path")
	if !validRelativePath(path) || !strings.HasPrefix(path, "attestations/") {
		return "", fmt.Errorf("invalid attestation path %q", path)
	}
	file, err := bundleFile(dir, path, false)
	if err != nil {
		return "", err
	}
	digest, err := fileSHA256(file)
	if err != nil {
		return "", err
	}
	if digest != stringAt(attestation, "digest", "sha256") {
		return "", fmt.Errorf("attestation SHA-256 mismatch for %q", path)
	}
	return digest, nil
}

func verifiedStatement(dir, role string, attestation any, policy TrustPolicy) (map[string]any, string, error) {
	digest, err := verifiedAttestationDigest(dir, attestation)
	if err != nil {
		return nil, "", fmt.Errorf("%s: %w", role, err)
	}
	path := stringAt(attestation, "path")
	signature := stringAt(attestation, "signature", "path")
	if signature != path+".sig" {
		return nil, "", fmt.Errorf("invalid %s signature path %q", role, signature)
	}
	key := stringAt(attestation, "signature", "signing_key")
	signatureFile, err := bundleFile(dir, signature, false)
	if err != nil {
		return nil, "", err
	}
	if err := verifySignature("provenance", filepath.Join(dir, path), signatureFile, key); err != nil {
		return nil, "", fmt.Errorf("%s: %w", role, err)
	}
	statement, err := readJSON(filepath.Join(dir, path))
	if err != nil {
		return nil, "", err
	}
	if statement == nil {
		return nil, "", fmt.Errorf("%s must be a JSON statement", role)
	}
	if err := authorizeProvenanceKey(statement, key, policy); err != nil {
		return nil, "", fmt.Errorf("%s: %w", role, err)
	}
	return statement, digest, nil
}

type bundleVerification struct {
	file         string
	requireUEFI  bool
	fresh        bool
	localRelease bool
}

func verifyBundleProvenance(dir string, manifest map[string]any, policy TrustPolicy, certificate string, options bundleVerification) error {
	attestations, _ := manifest["attestations"].(map[string]any)
	nixEntry := attestations["provenance"]
	nix, nixDigest, err := verifiedStatement(dir, "Nix provenance", nixEntry, policy)
	if err != nil {
		return err
	}
	if _, failed, err := provenanceCheck(nix, stringAt(nixEntry, "signature", "signing_key"), policy, options.fresh); err != nil {
		return err
	} else if failed {
		return errors.New("Nix provenance trust policy failed")
	}

	predicate, _ := nix["predicate"].(map[string]any)
	build, _ := predicate["buildDefinition"].(map[string]any)
	parameters, _ := build["externalParameters"].(map[string]any)
	target, _ := parameters["target"].(map[string]any)
	requested, ok := target["uefi_sign_requested"].(bool)
	manifestRequest, manifestOK := manifest["uefi_sign_requested"].(bool)
	if !ok || !manifestOK || requested != manifestRequest {
		return errors.New("manifest and signed Nix provenance must agree on uefi_sign_requested")
	}
	if stringAt(manifest, "target") == "" || target["name"] != manifest["target"] ||
		stringAt(manifest, "source", "revision") == "" || target["ref"] != stringAt(manifest, "source", "revision") {
		return errors.New("signed Nix provenance does not match the manifest target and source revision")
	}
	uefiEntry, hasUEFI := attestations["uefi_provenance"]
	file := options.file
	if !requested {
		if options.requireUEFI || hasUEFI {
			return errors.New("an authenticated UEFI signing request is required")
		}
		if file == "" {
			images := manifestImages(manifest)
			if len(images) != 1 {
				return errors.New("manifest must identify exactly one image for Nix provenance verification")
			}
			file = stringAt(images[0], "path")
		}
		image, ok := strings.CutPrefix(file, "output/")
		if !ok || !validRelativePath(image) || image != stringAt(build, "internalParameters", "flash_image", "path") {
			return fmt.Errorf("signed Nix provenance does not identify flash image %q", file)
		}
		// Jenkins links unsigned images to the Nix store in its release workspace.
		path, err := bundleFile(dir, file, options.localRelease)
		if err != nil {
			return err
		}
		digest, err := fileSHA256(path)
		if err != nil {
			return err
		}
		if digest != stringAt(build, "internalParameters", "flash_image", "digest", "sha256") {
			return fmt.Errorf("Nix provenance image SHA-256 mismatch for %q", file)
		}
		return nil
	}

	uefi, _, err := verifiedStatement(dir, "UEFI provenance", uefiEntry, policy)
	if err != nil {
		return err
	}
	builder := stringAt(nix, "predicate", "runDetails", "builder", "id")
	invocation := stringAt(nix, "predicate", "runDetails", "metadata", "invocationId")
	if builder == "" || invocation == "" ||
		builder != stringAt(uefi, "predicate", "runDetails", "builder", "id") ||
		invocation != stringAt(uefi, "predicate", "runDetails", "metadata", "invocationId") {
		return errors.New("Nix and UEFI provenance identify different builders or build invocations")
	}
	if len(policy.UEFICriteria) == 0 {
		return errors.New("trust policy must define UEFI provenance criteria")
	}
	uefi["nix_target"] = target
	uefi["now"] = time.Now()
	uefi["signing_keys"] = policy.SigningKeys
	uefi["provenance_signing_key"] = stringAt(uefiEntry, "signature", "signing_key")
	if _, failed, err := evaluateCriteria(uefi, policy.UEFICriteria, append(provenanceVariables(), cel.Variable("nix_target", cel.DynType))...); err != nil {
		return err
	} else if failed {
		return errors.New("UEFI provenance trust policy failed")
	}
	input := stringAt(uefi, "predicate", "buildDefinition", "externalParameters", "input")
	if input != "." && !validRelativePath(input) {
		return fmt.Errorf("invalid UEFI signer input %q", input)
	}

	uefiPredicate, _ := uefi["predicate"].(map[string]any)
	uefiBuild, _ := uefiPredicate["buildDefinition"].(map[string]any)
	dependencies, _ := uefiBuild["resolvedDependencies"].([]any)
	if len(dependencies) != 4 {
		return errors.New("UEFI provenance must record the Nix output, Nix provenance, signer and certificate dependencies")
	}
	unsigned, nixDependency, signerDependency, certDependency := dependencies[0], dependencies[1], dependencies[2], dependencies[3]
	if stringAt(nixDependency, "uri") != stringAt(nixEntry, "path") ||
		stringAt(nixDependency, "digest", "sha256") != nixDigest {
		return errors.New("UEFI dependency does not match the exact verified Nix provenance")
	}
	unsignedURI := stringAt(unsigned, "uri")
	unsignedDescriptor, _ := unsigned.(map[string]any)
	unsignedDigest, _ := unsignedDescriptor["digest"].(map[string]any)
	nixSubjects, _ := nix["subject"].([]any)
	if len(unsignedDigest) == 0 || filepath.Dir(unsignedURI) != "/nix/store" || filepath.Clean(unsignedURI) != unsignedURI ||
		!slices.ContainsFunc(nixSubjects, func(resource any) bool {
			subject, _ := resource.(map[string]any)
			return unsignedURI == stringAt(subject, "uri") && reflect.DeepEqual(unsignedDigest, subject["digest"])
		}) {
		return errors.New("UEFI unsigned-output dependency does not match a Nix store subject")
	}
	signer := stringAt(uefiBuild, "internalParameters", "signer")
	signerPath := stringAt(signerDependency, "uri")
	match := signerStorePath.FindStringSubmatch(signerPath)
	if len(match) == 0 || match[1] != signer || match[2] != signer || filepath.Clean(signerPath) != signerPath {
		return fmt.Errorf("invalid UEFI signer dependency path %q for %q", signerPath, signer)
	}
	if !sha256Hex.MatchString(stringAt(signerDependency, "digest", "sha256")) {
		return errors.New("UEFI signer dependency must record a SHA-256 digest")
	}
	if certificate == "" {
		return errors.New("no local UEFI certificate configured")
	}
	certDigest, err := fileSHA256(certificate)
	if err != nil {
		return fmt.Errorf("reading local UEFI certificate: %w", err)
	}
	if stringAt(certDependency, "uri") == "" || stringAt(certDependency, "digest", "sha256") != certDigest {
		return errors.New("UEFI certificate dependency does not match the local certificate")
	}

	signedSubjects, _ := uefi["subject"].([]any)
	subjects := make(map[string]string, len(signedSubjects))
	for _, subject := range signedSubjects {
		name, digest := stringAt(subject, "name"), stringAt(subject, "digest", "sha256")
		if !validRelativePath(name) || subjects[name] != "" || digest == "" {
			return fmt.Errorf("invalid or duplicate UEFI subject %q", name)
		}
		subjects[name] = digest
	}
	if len(subjects) == 0 {
		return errors.New("UEFI provenance has no output subjects")
	}
	verifyFile := func(path string) error {
		name, ok := strings.CutPrefix(path, "output/")
		if !ok || !validRelativePath(name) || subjects[name] == "" {
			return fmt.Errorf("no UEFI subject for output file %q", path)
		}
		file, err := bundleFile(dir, path, false)
		if err != nil {
			return err
		}
		digest, err := fileSHA256(file)
		if err != nil {
			return err
		}
		if digest != subjects[name] {
			return fmt.Errorf("UEFI subject SHA-256 mismatch for %q", path)
		}
		delete(subjects, name)
		return nil
	}
	if file != "" {
		return verifyFile(file)
	}

	// Jenkins adds detached signatures after the signer output is inventoried.
	detached := make(map[string]bool)
	artifacts := manifestImages(manifest)
	if sysupdate, ok := manifest["sysupdate"]; ok {
		artifacts = append(artifacts, sysupdate)
	}
	for _, artifact := range artifacts {
		path := stringAt(artifact, "path")
		name, ok := strings.CutPrefix(path, "output/")
		if !ok || subjects[name] == "" {
			return fmt.Errorf("no UEFI subject for output file %q", path)
		}
		if signature := stringAt(artifact, "signature", "path"); signature == path+".sig" {
			detached[signature] = true
		}
	}
	if err := fs.WalkDir(os.DirFS(dir), "output", func(path string, entry fs.DirEntry, err error) error {
		if err != nil || entry.IsDir() {
			return err
		}
		if !entry.Type().IsRegular() {
			return fmt.Errorf("UEFI output must be a regular file: %q", path)
		}
		if detached[path] && subjects[strings.TrimPrefix(path, "output/")] == "" {
			return nil
		}
		return verifyFile(path)
	}); err != nil {
		return err
	}
	if len(subjects) != 0 {
		return fmt.Errorf("missing UEFI output files for subjects %v", slices.Sorted(maps.Keys(subjects)))
	}
	return nil
}

func verifyReleaseProvenance(dir, target string, manifest map[string]any, releasePolicy TrustPolicy, policyPath, certificate string, localBuild bool) error {
	_, requestRecorded := manifest["uefi_sign_requested"]
	attestations, _ := manifest["attestations"].(map[string]any)
	_, hasUEFI := attestations["uefi_provenance"]
	schema := manifest["schema_version"]
	if (schema == nil || schema == float64(1)) && manifest["output"] == nil && !requestRecorded && !hasUEFI {
		// Legacy releases use the existing signature checks.
		return nil
	}
	if target == "" || stringAt(manifest, "target") != target {
		return fmt.Errorf("release manifest does not identify the expected target %q", target)
	}
	policy, err := readPolicy(policyPath)
	if err != nil {
		return err
	}
	releaseKeys, _ := releasePolicy.SigningKeys["provenance"].([]string)
	for role, entry := range attestations {
		if role == "provenance" || role == "uefi_provenance" {
			key := stringAt(entry, "signature", "signing_key")
			if !slices.Contains(releaseKeys, key) {
				return fmt.Errorf("unauthorized release signing key %q for %s", key, role)
			}
		} else if _, err := verifiedAttestationDigest(dir, entry); err != nil {
			return fmt.Errorf("%s: %w", role, err)
		}
	}
	return verifyBundleProvenance(dir, manifest, policy, certificate, bundleVerification{localRelease: localBuild})
}

func uefiCertificateFlag() cli.Flag {
	return &cli.StringFlag{
		Name:    "certificate",
		Usage:   "Locally trusted UEFI signing certificate `FILE`.",
		Sources: cli.EnvVars("JENKINS_UEFI_CERTIFICATE_FILE"),
	}
}

func uefiCommand() *cli.Command {
	return &cli.Command{
		Name:  "uefi",
		Usage: "Verify bound build provenance and the UEFI signing chain when requested",
		Flags: []cli.Flag{
			&cli.StringFlag{Name: "policy", Required: true, Usage: "Provenance trust policy `FILE`."},
			uefiCertificateFlag(),
			&cli.StringFlag{Name: "file", Usage: "Target-relative output `FILE` to verify. Defaults to all UEFI signer outputs or the manifest image for non-UEFI builds."},
			&cli.BoolFlag{Name: "require-uefi", Usage: "Require an authenticated UEFI signing request."},
			&cli.BoolFlag{Name: "fresh", Usage: "Apply the provenance freshness criteria."},
			&cli.StringFlag{Name: "release-policy", Usage: "Local release policy `FILE` for archival verification."},
			&cli.StringFlag{Name: "release-target", Usage: "Expected release `TARGET` from the archive target list."},
		},
		Arguments: []cli.Argument{&cli.StringArg{Name: "target-dir"}},
		Action: func(_ context.Context, cmd *cli.Command) error {
			dir := cmd.StringArg("target-dir")
			if dir == "" {
				return errors.New("target artifact directory must be provided")
			}
			manifest, err := readJSON(filepath.Join(dir, "manifest.json"))
			if err != nil {
				return err
			}
			if releasePolicyPath := cmd.String("release-policy"); releasePolicyPath != "" {
				if cmd.String("release-target") == "" {
					return errors.New("release target must be provided for archival verification")
				}
				policy, err := readPolicy(releasePolicyPath)
				if err != nil {
					return err
				}
				return verifyReleaseProvenance(dir, cmd.String("release-target"), manifest, policy, cmd.String("policy"), cmd.String("certificate"), false)
			}
			policy, err := readPolicy(cmd.String("policy"))
			if err != nil {
				return err
			}
			return verifyBundleProvenance(dir, manifest, policy, cmd.String("certificate"), bundleVerification{
				file:        cmd.String("file"),
				requireUEFI: cmd.Bool("require-uefi"),
				fresh:       cmd.Bool("fresh"),
			})
		},
	}
}
