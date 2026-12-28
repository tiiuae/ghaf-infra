# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
{ inputs, self, ... }:
{
  imports = with inputs; [
    git-hooks-nix.flakeModule
  ];
  perSystem =
    {
      pkgs,
      ...
    }:
    let
      # Stubbed Jenkins specific classes so they don't prevent groovy from compiling
      # Add more classes here if they block compilation
      jenkins-groovy-stubs = pkgs.symlinkJoin {
        name = "jenkins-groovy-stubs-src";
        paths = [
          (pkgs.writeTextDir "NonCPS.groovy" ''
            @interface NonCPS {}
          '')
          (pkgs.writeTextDir "Library.groovy" ''
            @interface Library { String[] value() }
          '')
          (pkgs.writeTextDir "org/jenkinsci/plugins/pipeline/modeldefinition/Utils.groovy" ''
            package org.jenkinsci.plugins.pipeline.modeldefinition

            class Utils {
              static void markStageSkippedForConditional(String stageName) {}
            }
          '')
        ];
      };

      jenkins-groovy =
        pkgs.runCommand "jenkins-groovy-stubs"
          {
            nativeBuildInputs = [
              pkgs.groovy
            ];
          }
          ''
            mkdir -p "$out"
            groovyc -d "$out" $(find ${jenkins-groovy-stubs} -name '*.groovy' -print)
          '';

      groovyc-check = pkgs.writeShellApplication {
        name = "groovyc-check";
        runtimeInputs = [
          pkgs.groovy
        ];
        text = ''
          tmpdir="$(mktemp -d)"
          trap 'rm -rf "$tmpdir"' EXIT
          exec groovyc --classpath "${jenkins-groovy}" -d "$tmpdir" "$@"
        '';
      };

      groovy-jenkins-tests = pkgs.writeShellApplication {
        name = "groovy-jenkins-tests";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.findutils
          pkgs.gawk
          pkgs.groovy
        ];
        text = ''
          mapfile -t test_files < <(
            find tests/jenkins -type f -name '*Test.groovy' -print | sort
          )

          if [ "''${#test_files[@]}" -eq 0 ]; then
            echo "groovy-jenkins-tests: skipped (no tests found)"
            exit 0
          fi

          for test_file in "''${test_files[@]}"; do
            echo "groovy-jenkins-tests: running ''${test_file}"
            groovy "''${test_file}"
          done
        '';
      };

      artifact-tests = pkgs.writeShellApplication {
        name = "artifact-tests";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.findutils
          pkgs.gnutar
          pkgs.oras
          pkgs.jq
        ];
        text = ''
          exec ${pkgs.lib.getExe' python-env "pytest"} -q tests/test_artifacts.py
        '';
      };

      sops-ciphertext-check = pkgs.writeShellApplication {
        name = "sops-ciphertext-check";
        runtimeInputs = [
          pkgs.gawk
          pkgs.git
        ];
        text = ''
          # Pre-commit stashes unstaged edits during commits. nix fmt checks the worktree.
          # Git writes a NUL after each path and a newline after each match.
          # An exit status of 1 from git grep means there were no matches.
          {
            git grep --no-color --no-line-number --no-column -IzoE \
              'ENC\[AES256_GCM,data:[^]]+\]' -- '*.yaml' '*.crypt' || test "$?" -eq 1
          } | awk '
            BEGIN { RS = "\0" }
            NR == 1 { path = $0; next }
            {
              newline = index($0, "\n")
              ciphertext = substr($0, 1, newline - 1)
              paths[ciphertext][path] = 1
              path = substr($0, newline + 1)
            }
            END {
              PROCINFO["sorted_in"] = "@ind_str_asc"
              for (ciphertext in paths) {
                if (length(paths[ciphertext]) < 2) continue
                file_set = ""
                for (path in paths[ciphertext]) file_set = file_set path "\0"
                duplicate_counts[file_set]++
              }
              for (file_set in duplicate_counts) {
                count = duplicate_counts[file_set]
                printf "%d duplicate SOPS ciphertext%s in\n", count, (count == 1 ? "" : "s")
                fields = split(file_set, files, "\0")
                for (i = 1; i < fields; i++) print "  " files[i]
              }
              exit (length(duplicate_counts) > 0)
            }'
        '';
      };

      python-env = pkgs.python3.withPackages (
        pp: with pp; [
          aiohttp
          cryptography
          deploykit
          invoke
          loguru
          prometheus-client
          pycodestyle
          pytest
          pylint
          pyyaml
          requests
          tabulate
          urllib3
        ]
      );
    in
    {
      # See https://flake.parts/options/pre-commit-hooks-nix
      # for all the available hooks and options
      pre-commit = {
        settings.hooks = {
          # lint commit messages
          gitlint = {
            enable = true;
            # nixpkgs builds gitlint from its gitlint-core subproject, whose
            # metadata name is gitlint-core. Keep the hook executable name,
            # but make the Python metadata check use the project name.
            package = pkgs.gitlint.overridePythonAttrs (_: {
              pname = "gitlint-core";
            });
          };
          # fix end-of-files
          end-of-file-fixer.enable = true;
          # trim trailing whitespaces
          trim-trailing-whitespace.enable = true;
          # spell check
          typos = {
            enable = true;
            excludes = [
              "^LICENSES/.*"
              ".*\\.yaml"
              ".*\\.crypt"
              ".*/plugins\\.json"
            ];
            settings = {
              configPath = "${self.outPath}/.typos.toml";
            };
          };
          # check reuse compliance
          reuse = {
            enable = true;
            package = pkgs.reuse;
          };
          sops-ciphertext-check = {
            enable = true;
            name = "sops-ciphertext-check";
            entry = pkgs.lib.getExe sops-ciphertext-check;
            files = "\\.(yaml|crypt)$";
            pass_filenames = false;
          };
          # nix formatter
          nixfmt.enable = true;
          # removes dead nix code
          deadnix.enable = true;
          # prevents use of nix anti-patterns
          statix = {
            enable = true;
            args = [
              "fix"
            ];
          };
          # bash linter
          shellcheck.enable = true;
          # bash formatter
          shfmt = {
            enable = true;
            args = [
              "--indent"
              "2"
            ];
          };
          # python formatter
          ruff-format.enable = true;
          pytest-tasks = {
            enable = true;
            name = "pytest-tasks";
            entry = "${pkgs.lib.getExe' python-env "pytest"} -q tests/test_tasks.py";
            files = "^(tasks\\.py|tests/test_tasks\\.py)$";
            pass_filenames = false;
          };
          pytest-artifacts = {
            enable = true;
            name = "pytest-artifacts";
            entry = "${pkgs.lib.getExe artifact-tests}";
            files = "^(pkgs/oci-publish/.*|scripts/archive-ghaf-release\\.sh|tests/test_artifacts\\.py)$";
            pass_filenames = false;
          };
          # github actions linter
          actionlint.enable = true;
          # python linter
          pylint = {
            enable = true;
            args = [
              "--init-hook=import sys; sys.path.insert(0, \".\")"
              "--jobs=0"
              "--enable=useless-suppression"
              "--fail-on=useless-suppression"
            ];
            package = python-env;
          };
          groovyc = {
            enable = true;
            name = "groovyc";
            entry = "${pkgs.lib.getExe groovyc-check}";
            files = "^modules/jenkins/(pipelines|pipeline-library)/.*\\.groovy$";
          };
          groovy-jenkins-tests = {
            enable = true;
            name = "groovy-jenkins-tests";
            entry = "${pkgs.lib.getExe groovy-jenkins-tests}";
            files = "^(modules/jenkins/(pipelines|pipeline-library)/.*\\.groovy|tests/jenkins/.*\\.groovy)$";
            pass_filenames = false;
          };
        };
      };
    };
}
