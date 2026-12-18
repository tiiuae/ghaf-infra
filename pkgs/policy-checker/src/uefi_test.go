// SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
// SPDX-License-Identifier: Apache-2.0
package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"math/big"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestUEFIProvenance(t *testing.T) {
	policyPath := os.Getenv("PROVENANCE_POLICY_FILE")
	if policyPath == "" {
		policyPath = "../../../slsa/provenance-trust-policy.yaml"
	}
	policy, err := readPolicy(policyPath)
	if err != nil {
		t.Fatal(err)
	}
	policy.UEFICriteria = append(policy.UEFICriteria, Criteria{
		Id: "finished", Cel: "timestamp(predicate.runDetails.metadata.finishedOn) <= now", Required: true,
	})
	releasePolicyPath := os.Getenv("RELEASE_POLICY_FILE")
	if releasePolicyPath == "" {
		releasePolicyPath = "../../../slsa/release-policy.yaml"
	}
	releasePolicy, err := readPolicy(releasePolicyPath)
	if err != nil {
		t.Fatal(err)
	}
	scriptPath := os.Getenv("VERIFY_SIGNATURE_SCRIPT")
	if scriptPath == "" {
		scriptPath = "../../../scripts/verify-signature.sh"
	}
	script, err := os.ReadFile(scriptPath)
	if err != nil {
		t.Fatal(err)
	}
	bash, err := exec.LookPath("bash")
	if err != nil {
		t.Fatal(err)
	}
	write := func(t *testing.T, path string, contents []byte, mode os.FileMode) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, contents, mode); err != nil {
			t.Fatal(err)
		}
	}
	digest := func(t *testing.T, path string) string {
		t.Helper()
		value, err := fileSHA256(path)
		if err != nil {
			t.Fatal(err)
		}
		return value
	}
	trust := t.TempDir()
	write(t, filepath.Join(trust, "verify-signature"), append([]byte("#!"+bash+"\n"), script...), 0o755)
	t.Setenv("PATH", trust+":"+os.Getenv("PATH"))
	t.Setenv("SIGNATURE_CERTIFICATE_DIRECTORIES_FILE", filepath.Join(trust, "certificates.json"))

	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	key := &x509.Certificate{SerialNumber: big.NewInt(1)}
	certificate, err := x509.CreateCertificate(rand.Reader, key, key, public, private)
	if err != nil {
		t.Fatal(err)
	}
	certPath := filepath.Join(trust, "uae", "uefi-ghaf-db.pem")
	certPEM := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: certificate})
	write(t, certPath, certPEM, 0o644)
	otherCertPath := filepath.Join(trust, "tampere", "uefi-ghaf-db.pem")
	key.SerialNumber = big.NewInt(2)
	otherCert, err := x509.CreateCertificate(rand.Reader, key, key, public, private)
	if err != nil {
		t.Fatal(err)
	}
	write(t, otherCertPath, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: otherCert}), 0o644)
	certificateDirectories, err := json.Marshal(map[string][]string{
		"NetHSM":  {trust},
		"YubiHSM": {filepath.Dir(otherCertPath), filepath.Dir(certPath)},
	})
	if err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(trust, "certificates.json"), certificateDirectories, 0o644)
	for _, env := range []string{"release", "prod", "dev"} {
		write(t, filepath.Join(trust, "GhafInfraSignProv-"+env+".pem"), certPEM, 0o644)
	}
	const laptop = "packages.x86_64-linux.intel-laptop-debug"
	for _, build := range []struct {
		name, target, env, repository, signer, signerInput, artifact string
	}{
		{"release laptop", laptop, "release", "tiiuae/ghaf/", "uefisign", "disk.img.zst", "signed_disk.img.zst"},
		{"cache-warming laptop", laptop, "release", "tiiuae/ghaf/", "", "", "disk.img.zst"},
		{"manual Orin fork", "packages.aarch64-linux.nvidia-jetson-orin-agx-debug", "dev", "contributor/ghaf.git", "uefisign-orin", ".", "disk.img"},
		{"initial Secure A/B", "packages.x86_64-linux.intel-laptop-debug-secure-ab", "prod", "tiiuae/ghaf/", "uefi-sign-x86-ab", ".", "ghaf-image.raw.zst"},
		{"custom sysupdate", laptop + "-update-bundle", "prod", "tiiuae/ghaf/", "uefi-sign-sysupdate", "update.manifest", "update.manifest"},
	} {
		t.Run(build.name, func(t *testing.T) {
			dir := t.TempDir()
			requested := build.signer != ""
			sysupdate := build.signer == "uefi-sign-sysupdate"
			signingKey := "pkcs11:token=NetHSM;object=GhafInfraSignProv-" + build.env
			builder := "https://ci-" + build.env + ".vedenemo.dev/"
			if sysupdate {
				builder = "https://ci-prod.uaenorth.cloudapp.azure.com/"
			}
			invocation := builder + "job/" + strings.ReplaceAll(build.name, " ", "-") + "/123/"
			finishedOn := time.Now().UTC()
			if !requested {
				finishedOn = finishedOn.Add(-7 * time.Hour)
			}
			entries := map[string]any{}
			attest := func(role string, buildDefinition map[string]any, subjects []any) map[string]any {
				t.Helper()
				statement := map[string]any{
					"_type": "https://in-toto.io/Statement/v1", "predicateType": "https://slsa.dev/provenance/v1",
					"subject": subjects,
					"predicate": map[string]any{
						"buildDefinition": buildDefinition,
						"runDetails": map[string]any{
							"builder":  map[string]any{"id": builder},
							"metadata": map[string]any{"invocationId": invocation, "finishedOn": finishedOn.Format(time.RFC3339)},
						},
					},
				}
				name := "attestations/" + strings.ReplaceAll(role, "_", "-") + ".json"
				path := filepath.Join(dir, name)
				data, err := json.Marshal(statement)
				if err != nil {
					t.Fatal(err)
				}
				write(t, path, data, 0o644)
				write(t, path+".sig", ed25519.Sign(private, data), 0o644)
				entry := map[string]any{
					"path": name, "digest": map[string]any{"sha256": digest(t, path)},
					"signature": map[string]any{"path": name + ".sig", "signing_key": signingKey},
				}
				entries[role] = entry
				return entry
			}

			const revision = "f1095c18b7e8016aad85a54fbc9fd1dc063b3be5"
			artifact := "output/" + build.artifact
			write(t, filepath.Join(dir, artifact), []byte("build output"), 0o644)
			write(t, filepath.Join(dir, artifact+".sig"), []byte("detached artifact signature"), 0o644)
			artifactDigest := map[string]any{"sha256": digest(t, filepath.Join(dir, artifact))}
			nixOutput := map[string]any{
				"uri": "/nix/store/build-output", "digest": map[string]any{"sha256": strings.Repeat("a", 64)},
			}
			nixTarget := map[string]any{
				"name": build.target, "ref": revision, "repository": "https://github.com/" + build.repository,
				"uefi_sign_requested": requested, "sysupdate": sysupdate,
			}
			if build.signer == "uefi-sign-x86-ab" {
				nixTarget["secure_ab_initial"] = true
			}
			if build.env == "dev" {
				// Exercise an existing non-sysupdate bundle without the signed flag.
				delete(nixTarget, "sysupdate")
			}
			nixBuild := map[string]any{
				"buildType":          "https://github.com/tiiuae/ghaf-infra/blob/ea938e90/slsa/v1.0/L1/buildtype.md",
				"externalParameters": map[string]any{"target": nixTarget},
			}
			if !requested {
				nixBuild["internalParameters"] = map[string]any{
					"flash_image": map[string]any{"path": build.artifact, "digest": artifactDigest},
				}
			}
			nixEntry := attest("provenance", nixBuild, []any{nixOutput})

			manifest := map[string]any{
				"target": build.target, "source": map[string]any{"revision": revision}, "schema_version": float64(2),
				"uefi_sign_requested": requested, "attestations": entries,
			}
			role := "image"
			if sysupdate {
				role = "sysupdate"
			}
			manifest[role] = map[string]any{"path": artifact, "signature": map[string]any{"path": artifact + ".sig"}}
			if requested {
				signerPath := "/nix/store/" + strings.Repeat("a", 32) + "-" + build.signer + "/bin/" + build.signer
				signerDependency := map[string]any{"uri": signerPath, "digest": map[string]any{"sha256": strings.Repeat("b", 64)}}
				signedCertPath := otherCertPath
				if sysupdate {
					signedCertPath = certPath
				}
				certDigest := digest(t, signedCertPath)
				certDependency := map[string]any{
					"uri": "/etc/jenkins/DB.pem", "digest": map[string]any{"sha256": certDigest},
				}
				uefiBuild := map[string]any{
					"buildType":          "https://github.com/tiiuae/ghaf-infra/blob/main/slsa/v1.0/L1/uefi-buildtype.md",
					"internalParameters": map[string]any{"signer": build.signer, "signing_key": "pkcs11:token=YubiHSM;object=uefi-ghaf-db"},
					"externalParameters": map[string]any{"input": build.signerInput},
					"resolvedDependencies": []any{
						nixOutput,
						map[string]any{"uri": nixEntry["path"], "digest": nixEntry["digest"]},
						signerDependency,
						certDependency,
					},
				}
				uefiSubjects := []any{map[string]any{"name": build.artifact, "digest": artifactDigest}}
				certDependency["digest"] = map[string]any{"sha256": strings.Repeat("c", 64)}
				attest("uefi_provenance", uefiBuild, uefiSubjects)
				err := verifyBundleProvenance(dir, manifest, policy, bundleVerification{})
				if err == nil || !strings.Contains(err.Error(), "No trusted certificate matches the digest") {
					t.Fatalf("expected untrusted UEFI certificate to be rejected, got %v", err)
				}
				certDependency["digest"] = map[string]any{"sha256": certDigest}
				attest("uefi_provenance", uefiBuild, uefiSubjects)
				if build.signer == "uefi-sign-x86-ab" {
					uefiBuild["externalParameters"] = map[string]any{"input": build.artifact}
					attest("uefi_provenance", uefiBuild, uefiSubjects)
					err := verifyBundleProvenance(dir, manifest, policy, bundleVerification{})
					if err == nil || !strings.Contains(err.Error(), "UEFI provenance trust policy failed") {
						t.Fatalf("expected initial image filename to be rejected, got %v", err)
					}
					uefiBuild["externalParameters"] = map[string]any{"input": build.signerInput}
					attest("uefi_provenance", uefiBuild, uefiSubjects)
				}
				if sysupdate {
					for _, test := range []struct {
						field, errorText string
						value            any
					}{
						{"uri", "invalid UEFI signer dependency path", strings.Replace(signerPath, "/bin/"+build.signer, "/bin/other", 1)},
						{"digest", "UEFI signer dependency must record a SHA-256 digest", map[string]any{"sha256": "abc"}},
					} {
						original := signerDependency[test.field]
						signerDependency[test.field] = test.value
						attest("uefi_provenance", uefiBuild, uefiSubjects)
						err := verifyBundleProvenance(dir, manifest, policy, bundleVerification{})
						if err == nil || !strings.Contains(err.Error(), test.errorText) {
							t.Fatalf("invalid signer dependency %s: got %v, want %s", test.field, err, test.errorText)
						}
						signerDependency[test.field] = original
					}
					attest("uefi_provenance", uefiBuild, uefiSubjects)
				}
			}

			if build.env == "release" {
				if err := verifyReleaseProvenance(dir, build.target, manifest, releasePolicy, policyPath, false); err != nil {
					t.Fatal(err)
				}
			} else if err := verifyBundleProvenance(dir, manifest, policy, bundleVerification{requireUEFI: requested, fresh: true}); err != nil {
				t.Fatal(err)
			}
			if build.env == "dev" {
				err := verifyReleaseProvenance(dir, build.target, manifest, releasePolicy, policyPath, false)
				if err == nil || !strings.Contains(err.Error(), "unauthorized release signing key") {
					t.Fatalf("release check should reject dev provenance, got %v", err)
				}
			}
			if sysupdate {
				return
			}
			flash := bundleVerification{file: artifact, requireUEFI: requested, fresh: requested}
			if err := verifyBundleProvenance(dir, manifest, policy, flash); err != nil {
				t.Fatal(err)
			}
			if build.target != laptop {
				return
			}
			if !requested {
				err := verifyBundleProvenance(dir, manifest, policy, bundleVerification{file: artifact, fresh: true})
				if err == nil || !strings.Contains(err.Error(), "Nix provenance trust policy failed") {
					t.Fatalf("freshness check should reject historical provenance, got %v", err)
				}
				err = verifyBundleProvenance(dir, manifest, policy, bundleVerification{file: artifact, requireUEFI: true})
				if err == nil || !strings.Contains(err.Error(), "authenticated UEFI signing request is required") {
					t.Fatalf("Secure Boot check should require UEFI provenance, got %v", err)
				}

				otherPath := "output/other.img"
				write(t, filepath.Join(dir, otherPath), []byte("build output"), 0o644)
				image := manifest["image"].(map[string]any)
				image["path"] = otherPath
				err = verifyReleaseProvenance(dir, build.target, manifest, releasePolicy, policyPath, false)
				if err == nil || !strings.Contains(err.Error(), "signed Nix provenance does not identify flash image") {
					t.Fatalf("release check should require the signed image path, got %v", err)
				}
				image["path"] = artifact
			}
			write(t, filepath.Join(dir, artifact), []byte("image from another build"), 0o644)
			err := verifyBundleProvenance(dir, manifest, policy, flash)
			if err == nil || !strings.Contains(err.Error(), "SHA-256 mismatch") {
				t.Fatalf("flash check should reject an image from another build, got %v", err)
			}
			if !requested {
				err := verifyReleaseProvenance(dir, build.target, manifest, releasePolicy, policyPath, false)
				if err == nil || !strings.Contains(err.Error(), "Nix provenance image SHA-256 mismatch") {
					t.Fatalf("release check should reject an image from another build, got %v", err)
				}

				storeFile, err := filepath.EvalSymlinks(bash)
				if err != nil {
					t.Fatal(err)
				}
				if !strings.HasPrefix(storeFile, "/nix/store/") {
					return
				}
				artifactDigest["sha256"] = digest(t, storeFile)
				attest("provenance", nixBuild, []any{nixOutput})
				if err := os.Remove(filepath.Join(dir, artifact)); err != nil {
					t.Fatal(err)
				}
				if err := os.Symlink(storeFile, filepath.Join(dir, artifact)); err != nil {
					t.Fatal(err)
				}
				if err := verifyReleaseProvenance(dir, build.target, manifest, releasePolicy, policyPath, true); err != nil {
					t.Fatalf("local release check should accept a matching Nix store link: %v", err)
				}
				err = verifyReleaseProvenance(dir, build.target, manifest, releasePolicy, policyPath, false)
				if err == nil || !strings.Contains(err.Error(), "artifact must be a file within the bundle") {
					t.Fatalf("archive check should require an image inside the bundle, got %v", err)
				}
			}
		})
	}
}
