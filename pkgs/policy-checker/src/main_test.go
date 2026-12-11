// SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
// SPDX-License-Identifier: Apache-2.0
package main

import (
	"os"
	"testing"
)

func TestAuthorizeProvenanceKey(t *testing.T) {
	const builder = "https://ci.example.org/"
	const key = "pkcs11:token=NetHSM;object=provenance"
	statement := map[string]any{"predicate": map[string]any{
		"runDetails": map[string]any{"builder": map[string]any{"id": builder}},
	}}
	for _, test := range []struct {
		name        string
		keys        any
		wantFailure bool
	}{
		{"allowed", map[string][]string{builder: {key}}, false},
		{"unlisted key", map[string][]string{builder: {"another key"}}, true},
		{"unlisted builder", map[string][]string{"https://other.example.org/": {key}}, true},
		{"purpose-only key", []string{key}, true},
		{"no allowlist", nil, true},
	} {
		t.Run(test.name, func(t *testing.T) {
			err := authorizeProvenanceKey(statement, key, TrustPolicy{SigningKeys: signingKeys{"provenance": test.keys}})
			if (err != nil) != test.wantFailure {
				t.Fatalf("authorization error = %v, want failure = %v", err, test.wantFailure)
			}
		})
	}
}

func TestReleaseImagePolicyCompatibility(t *testing.T) {
	policyPath := os.Getenv("RELEASE_POLICY_FILE")
	if policyPath == "" {
		policyPath = "../../../slsa/release-policy.yaml"
	}
	policy, err := readPolicy(policyPath)
	if err != nil {
		t.Fatal(err)
	}
	var criteria []Criteria
	for _, criterion := range policy.Criteria {
		if criterion.Id == "image-signature" {
			criteria = append(criteria, criterion)
		}
	}
	if len(criteria) != 1 {
		t.Fatal("missing image-signature criterion")
	}
	imageKeys := policy.SigningKeys["image"].([]string)
	image := map[string]any{"signature": map[string]any{"signing_key": imageKeys[0]}}
	for _, test := range []struct {
		name        string
		manifest    map[string]any
		wantFailure bool
	}{
		{"v2", map[string]any{"image": image}, false},
		{"v1", map[string]any{"images": []any{image, image}}, false},
		{"v1-unauthorized-second-key", map[string]any{"images": []any{image,
			map[string]any{"signature": map[string]any{"signing_key": "unauthorized"}},
		}}, true},
	} {
		t.Run(test.name, func(t *testing.T) {
			input := map[string]any{
				"manifest":     test.manifest,
				"signing_keys": policy.SigningKeys,
				"files":        map[string]any{"image": true, "image_signature": true},
				"signatures":   map[string]any{"image": map[string]any{"verified": true}},
			}
			_, failures, err := evaluateCriteria(input, criteria, releaseVariables()...)
			if err != nil {
				t.Fatal(err)
			}
			if failures != test.wantFailure {
				t.Fatalf("policy failures = %v, want %v", failures, test.wantFailure)
			}
		})
	}
}

func TestReleaseRepositoryPolicy(t *testing.T) {
	policyPath := os.Getenv("RELEASE_POLICY_FILE")
	if policyPath == "" {
		policyPath = "../../../slsa/release-policy.yaml"
	}
	policy, err := readPolicy(policyPath)
	if err != nil {
		t.Fatal(err)
	}
	var criteria []Criteria
	for _, criterion := range policy.Criteria {
		if criterion.Id == "target-repo-ghaf" {
			criteria = append(criteria, criterion)
		}
	}
	if len(criteria) != 1 {
		t.Fatal("missing target-repo-ghaf criterion")
	}
	for _, test := range []struct {
		repository  string
		wantFailure bool
	}{
		{"https://github.com/tiiuae/ghaf/", false},
		{"https://github.com/contributor/ghaf.git", true},
	} {
		t.Run(test.repository, func(t *testing.T) {
			input := map[string]any{
				"files": map[string]any{"provenance": true},
				"provenance": map[string]any{"predicate": map[string]any{
					"buildDefinition": map[string]any{"externalParameters": map[string]any{
						"target": map[string]any{"repository": test.repository},
					}},
				}},
			}
			_, failures, err := evaluateCriteria(input, criteria, releaseVariables()...)
			if err != nil {
				t.Fatal(err)
			}
			if failures != test.wantFailure {
				t.Fatalf("policy failures = %v, want %v", failures, test.wantFailure)
			}
		})
	}
}
