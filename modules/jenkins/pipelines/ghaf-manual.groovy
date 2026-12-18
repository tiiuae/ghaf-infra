#!/usr/bin/env groovy

@Library('ghafInfra') _

def DEFAULT_REPO_URL = 'https://github.com/tiiuae/ghaf/'
def PIPELINE = [:]

def pipelineParameters(List agentHosts, String defaultRepoUrl) {
  def hosts = [''] + agentHosts
  if (hosts.contains(env.CI_ENV)) {
    hosts = [env.CI_ENV] + (hosts - [env.CI_ENV])
  }
  return [
    booleanParam(name: 'UEFISIGN', defaultValue: false, description: 'Enable secure boot signing (for supported targets)'),
    booleanParam(name: 'SECUREBOOT', defaultValue: false, description: 'Run tests also on secureboot enabled hardware, if available'),
    booleanParam(name: 'SBOM', defaultValue: false, description: 'Generate SBOMs for all selected build targets'),
    string(name: 'REPO_URL', defaultValue: defaultRepoUrl, description: 'Git repository URL'),
    string(name: 'GITREF', defaultValue: 'main', description: 'Ghaf git reference (Commit/Branch/Tag)'),
    string(name: 'TESTSET', defaultValue: null, description: 'By default tests are skipped. To run hw-tests, define the target testset here; e.g.: _relayboot_, _relayboot_bat_, _relayboot_pre-merge_, etc.)'),
    string(
      name: 'CUSTOM_CLOSURE_TARGET',
      defaultValue: '',
      description: 'Custom Orin flash closure target ending with -closure. Publishes the complete output to OCI when enabled. UEFI signing, TESTSET, and flash execution do not apply.'
    ),
    string(
      name: 'CUSTOM_ORIN_FLASH_SCRIPT',
      defaultValue: '',
      description: 'Custom Orin AGX or NX flash script target ending with -flash-script or -flash-qspi. TESTSET is not supported for custom targets.'
    ),
    string(
      name: 'CUSTOM_GHAF_TARGET',
      defaultValue: '',
      description: 'Custom ghaf image target. Required for -flash-script and secure-boot flashes. TESTSET is not supported for custom targets.'
    ),
    booleanParam(
      name: 'EXECUTE_ORIN_FLASH',
      defaultValue: false,
      description: 'Execute the selected custom Orin AGX, AGX64, or NX flash script after Build. The target must identify its Orin device.'
    ),
    choice(
      name: 'TESTAGENT_HOST',
      choices: hosts,
      description: 'Select the test agent host for Orin flashing. Defaults to the host corresponding to this Jenkins controller.'
    ),
    booleanParam(name: 'doc', defaultValue: false, description: 'Build target packages.x86_64-linux.doc'),
    booleanParam(name: 'nvidia_jetson_orin_agx_debug_from_x86_64', defaultValue: false, description: 'Build target packages.x86_64-linux.nvidia-jetson-orin-agx-debug-from-x86_64'),
    booleanParam(name: 'nvidia_jetson_orin_agx_accelerated_guivm_debug_from_x86_64', defaultValue: false, description: 'Build target packages.x86_64-linux.nvidia-jetson-orin-agx-accelerated-guivm-debug-from-x86_64'),
    booleanParam(name: 'nvidia_jetson_orin_nx_debug_from_x86_64', defaultValue: false, description: 'Build target packages.x86_64-linux.nvidia-jetson-orin-nx-debug-from-x86_64'),
    booleanParam(name: 'nvidia_jetson_orin_agx_debug', defaultValue: false, description: 'Build target packages.aarch64-linux.nvidia-jetson-orin-agx-debug'),
    booleanParam(name: 'nvidia_jetson_orin_nx_debug', defaultValue: false, description: 'Build target packages.aarch64-linux.nvidia-jetson-orin-nx-debug'),
    booleanParam(name: 'intel_laptop_debug', defaultValue: false, description: 'Build target packages.x86_64-linux.intel-laptop-debug (generic Intel laptop image replacing Lenovo X1 and Darter Pro debug targets)'),
    booleanParam(name: 'intel_laptop_debug_installer', defaultValue: false, description: 'Build target packages.x86_64-linux.intel-laptop-debug-installer (generic Intel laptop installer replacing Lenovo X1 and Darter Pro installer targets)'),
    booleanParam(name: 'intel_laptop_debug_secure_ab', defaultValue: false, description: 'Build packages.x86_64-linux.intel-laptop-debug-secure-ab (requires UEFISIGN)'),
    booleanParam(name: 'intel_laptop_debug_secure_ab_sysupdate', defaultValue: false, description: 'Build target packages.x86_64-linux.intel-laptop-debug-secure-ab-sysupdate (requires UEFISIGN)'),
    booleanParam(name: 'intel_laptop_storeDisk_debug', defaultValue: false, description: 'Build target packages.x86_64-linux.intel-laptop-storeDisk-debug (generic Intel laptop storeDisk image replacing the Darter Pro storeDisk debug target)'),
    booleanParam(name: 'intel_laptop_storeDisk_debug_installer', defaultValue: false, description: 'Build target packages.x86_64-linux.intel-laptop-storeDisk-debug-installer (generic Intel laptop storeDisk installer replacing the Darter Pro storeDisk installer target)'),
    booleanParam(name: 'intel_laptop_low_mem_debug', defaultValue: false, description: 'Build target packages.x86_64-linux.intel-laptop-low-mem-debug (generic Intel laptop low-memory image replacing the Dell Latitude 7330 debug target)'),
    booleanParam(name: 'intel_laptop_low_mem_debug_installer', defaultValue: false, description: 'Build target packages.x86_64-linux.intel-laptop-low-mem-debug-installer'),
  ]
}
pipeline {
  agent none
  options {
    buildDiscarder(logRotator(numToKeepStr: '30'))
  }
  stages {
    stage('Set properties') {
      agent { label 'built-in' }
      steps {
        script {
          def agentChoices = readJSON(file: '/etc/jenkins/test-agent-choices.json', returnPojo: true)
          properties([
            githubProjectProperty(displayName: ''),
            parameters(pipelineParameters(agentChoices.hosts, DEFAULT_REPO_URL)),
          ])
        }
      }
    }
    stage('Reload only') {
      agent { label 'built-in' }
      when { expression { params && params.RELOAD_ONLY } }
      steps {
        script {
          currentBuild.result = 'ABORTED'
          currentBuild.displayName = "Reloaded pipeline"
          error('Reloading pipeline - aborting other stages')
        }
      }
    }
    stage('Checkout') {
      agent { label 'built-in' }
      steps {
        dir(artifactSupport.controller_workdir()) {
          script {
            checkoutUtils.checkout_remote_ref(params.REPO_URL, params.GITREF)
          }
        }
      }
    }
    stage('Setup') {
      agent { label 'built-in' }
      steps {
        dir(artifactSupport.controller_workdir()) {
          script {
            def TARGETS = []
            def normalizedTestset = params.TESTSET?.trim()
            if (normalizedTestset?.isEmpty()) {
              normalizedTestset = null
            }
            def addExplicitTests = { Map targetConfig, List testMappings ->
              if (!normalizedTestset) {
                return targetConfig
              }
              targetConfig.tests = testMappings.collect { testMapping ->
                def explicitTest = [
                  testset: normalizedTestset,
                ]
                if (testMapping.containsKey('test_target')) {
                  explicitTest.test_target = testMapping.test_target
                }
                if (testMapping.containsKey('device_tag')) {
                  explicitTest.device_tag = testMapping.device_tag
                }
                if (testMapping.containsKey('variant')) {
                  explicitTest.variant = testMapping.variant
                }
                if (testMapping.containsKey('test_secboot')) {
                  explicitTest.test_secboot = testMapping.test_secboot
                }
                return explicitTest
              }
              return targetConfig
            }
            if (params.doc) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.doc", no_image: true, testset: null ])
            }
            if (params.nvidia_jetson_orin_agx_debug_from_x86_64) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.nvidia-jetson-orin-agx-debug-from-x86_64", uefisign: params.UEFISIGN, testset: params.TESTSET ])
            }
            if (params.nvidia_jetson_orin_agx_accelerated_guivm_debug_from_x86_64) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.nvidia-jetson-orin-agx-accelerated-guivm-debug-from-x86_64",
                  no_image: true, testset: null, provenance: false ])
            }
            if (params.nvidia_jetson_orin_nx_debug_from_x86_64) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.nvidia-jetson-orin-nx-debug-from-x86_64", uefisign: params.UEFISIGN, testset: params.TESTSET ])
            }
            if (params.nvidia_jetson_orin_agx_debug) {
              TARGETS.push(
                [ target: "packages.aarch64-linux.nvidia-jetson-orin-agx-debug", uefisign: params.UEFISIGN, testset: params.TESTSET ])
            }
            if (params.nvidia_jetson_orin_nx_debug) {
              TARGETS.push(
                [ target: "packages.aarch64-linux.nvidia-jetson-orin-nx-debug", uefisign: params.UEFISIGN, testset: params.TESTSET ])
            }
            if (params.intel_laptop_debug) {
              TARGETS.push(addExplicitTests(
                [ target: "packages.x86_64-linux.intel-laptop-debug", uefisign: params.UEFISIGN ],
                [
                  [
                    device_tag: 'lenovo-x1',
                    variant: 'debug',
                    test_secboot: params.SECUREBOOT,
                  ],
                  [
                    device_tag: 'darter-pro',
                    variant: 'debug',
                    test_secboot: params.SECUREBOOT,
                  ],
                ],
              ))
            }
            if (params.intel_laptop_debug_installer) {
              TARGETS.push(addExplicitTests(
                [ target: "packages.x86_64-linux.intel-laptop-debug-installer", uefisigniso: params.UEFISIGN ],
                [
                  [
                    device_tag: 'lenovo-x1',
                    variant: 'debug-installer',
                  ],
                  [
                    device_tag: 'darter-pro',
                    variant: 'debug-installer',
                  ],
                ],
              ))
            }
            if (params.intel_laptop_debug_secure_ab) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.intel-laptop-debug-secure-ab", secure_ab: true, secure_ab_initial: true, uefisign: params.UEFISIGN, testset: null ])
            }
            if (params.intel_laptop_debug_secure_ab_sysupdate) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.intel-laptop-debug-secure-ab-sysupdate", secure_ab: true, sysupdate: true, uefisign: params.UEFISIGN, testset: null ])
            }
            if (params.intel_laptop_storeDisk_debug) {
              TARGETS.push(addExplicitTests(
                [ target: "packages.x86_64-linux.intel-laptop-storeDisk-debug", uefisign: params.UEFISIGN ],
                [[
                  device_tag: 'darter-pro',
                  variant: 'storeDisk-debug',
                ]],
              ))
            }
            if (params.intel_laptop_storeDisk_debug_installer) {
              TARGETS.push(addExplicitTests(
                [ target: "packages.x86_64-linux.intel-laptop-storeDisk-debug-installer", uefisigniso: params.UEFISIGN ],
                [[
                  device_tag: 'darter-pro',
                  variant: 'storeDisk-debug-installer',
                ]],
              ))
            }
            if (params.intel_laptop_low_mem_debug) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.intel-laptop-low-mem-debug", uefisign: params.UEFISIGN, testset: null ])
            }
            if (params.intel_laptop_low_mem_debug_installer) {
              TARGETS.push(
                [ target: "packages.x86_64-linux.intel-laptop-low-mem-debug-installer", uefisigniso: params.UEFISIGN, testset: null ])
            }
            [
              CUSTOM_CLOSURE_TARGET: params.CUSTOM_CLOSURE_TARGET,
              CUSTOM_ORIN_FLASH_SCRIPT: params.CUSTOM_ORIN_FLASH_SCRIPT,
              CUSTOM_GHAF_TARGET: params.CUSTOM_GHAF_TARGET,
            ].each { parameter, target ->
              if (target && !(target ==~ /[A-Za-z0-9._-]+/)) {
                error("${parameter} may contain only letters, digits, dots, underscores, and hyphens")
              }
            }
            def customOrinFlashScript = params.CUSTOM_ORIN_FLASH_SCRIPT
            def customGhafTarget = params.CUSTOM_GHAF_TARGET
            if (customOrinFlashScript) {
              if (!(customOrinFlashScript.endsWith('-flash-script') || customOrinFlashScript.endsWith('-flash-qspi'))) {
                error("CUSTOM_ORIN_FLASH_SCRIPT must end with '-flash-script' or '-flash-qspi'")
              }
              TARGETS.push([ target: customOrinFlashScript, no_image: true, testset: null, provenance: false ])
            }
            if (customGhafTarget) {
              TARGETS.push([
                target: customGhafTarget,
                uefisign: params.UEFISIGN,
                testset: null,
              ])
            }
            if (params.CUSTOM_CLOSURE_TARGET) {
              if (!params.CUSTOM_CLOSURE_TARGET.endsWith('-closure')) {
                error("CUSTOM_CLOSURE_TARGET must end with '-closure'")
              }
              TARGETS.push([
                target: params.CUSTOM_CLOSURE_TARGET,
                no_image: true,
                publish_oci: true,
                testset: null,
                provenance: false,
              ])
            }

            TARGETS.each { it.sbom = params.SBOM }
            PIPELINE = pipelineExecution.create_pipeline(TARGETS)
          }
        }
      }
    }
    stage('Build') {
      steps {
        script {
          parallel PIPELINE
        }
      }
    }
    stage('Execute Orin flash') {
      agent none
      when { expression { params && params.EXECUTE_ORIN_FLASH } }
      steps {
        script {
          def flashTarget = params.CUSTOM_ORIN_FLASH_SCRIPT
          if (!(flashTarget?.endsWith('-flash-script') || flashTarget?.endsWith('-flash-qspi'))) {
            error("Orin flash execution requires CUSTOM_ORIN_FLASH_SCRIPT to end with '-flash-script' or '-flash-qspi'")
          }
          def customGhafTarget = params.CUSTOM_GHAF_TARGET
          def needsGhafImage = flashTarget.endsWith('-flash-script') || params.UEFISIGN
          if (needsGhafImage && !customGhafTarget) {
            error("CUSTOM_GHAF_TARGET is required to execute '${flashTarget}'${params.UEFISIGN ? ' with secure boot' : ''}")
          }
          def flashScriptPath
          def customGhafPath = ''
          def ciEnv
          artifactSupport.with_controller_workspace(artifactSupport.controller_workdir()) {
            ciEnv = env.CI_ENV
            flashScriptPath = artifactSupport.run_cmd("nix path-info .#${flashTarget}")
            if (customGhafTarget) {
              customGhafPath = artifactSupport.run_cmd("nix path-info .#${customGhafTarget}")
            }
          }
          def secureBootFlash = customGhafPath && params.UEFISIGN
          def testAgentStorePaths = customGhafPath ? "${flashScriptPath} ${customGhafPath}" : flashScriptPath
          def deviceInfo = pipelineModel.device_info(flashTarget, false)
          if (!deviceInfo || !['orin-agx', 'orin-agx-64', 'orin-nx'].contains(deviceInfo.tag)) {
            error("Unable to identify a supported Orin device from custom flash target '${flashTarget}'")
          }
          def secureBootDeviceTag = "${deviceInfo.tag - 'orin-'}-sec-boot"
          // Dev Orin devices support both secure-boot and non-secure-boot flash modes; other hosts require the label to match the mode.
          def testAgentHost = params.TESTAGENT_HOST?.trim() ?: ciEnv
          echo("Orin flash selection TESTAGENT_HOST='${testAgentHost}' (CI_ENV='${ciEnv}')")
          def deviceTags = testAgentHost == 'dev' ?
            (secureBootFlash ? [secureBootDeviceTag, deviceInfo.tag] : [deviceInfo.tag, secureBootDeviceTag]) :
            [secureBootFlash ? secureBootDeviceTag : deviceInfo.tag]
          def availableDeviceTag = deviceTags.find { deviceTag ->
            try {
              !nodesByLabel(label: "${testAgentHost}-${deviceTag}", offline: false).isEmpty()
            } catch (Exception e) {
              if (e.message?.contains("Could not find any nodes with '${testAgentHost}-${deviceTag}' label")) {
                return false
              }
              throw e
            }
          }
          if (availableDeviceTag == null) {
            error("No online test agent found with any of these labels: ${deviceTags.collect { "${testAgentHost}-${it}" }.join(', ')}")
          }
          def selectedDeviceInfo = pipelineModel.device_info(flashTarget, false, availableDeviceTag)
          lock(resource: "orin-flash-${testAgentHost}") {
            node("${testAgentHost}-${availableDeviceTag}") {
              env.ORIN_FLASH_SCRIPT_PATH = flashScriptPath
              env.ORIN_FLASH_GHAF_IMAGE_PATH = customGhafPath
              env.ORIN_FLASH_SECURE_BOOT = secureBootFlash.toString()
              def flashGcRootTag = (env.BUILD_TAG ?: "build-${env.BUILD_NUMBER}")
                .replaceAll(/[^A-Za-z0-9_.-]/, '_')
              env.ORIN_FLASH_GCROOT = "/var/lib/jenkins/gcroots/orin-agx-flash-script-${flashGcRootTag}"
              env.ORIN_FLASH_GHAF_IMAGE_GCROOT = "/var/lib/jenkins/gcroots/orin-agx-ghaf-image-${flashGcRootTag}"
              env.ORIN_POWER_RELAY_NAME = "relay-${selectedDeviceInfo.name}"
              if (deviceInfo.tag == 'orin-nx') {
                def recoveryRelayNumber = sh(
                  script: "jq -r '.addresses[\"${selectedDeviceInfo.name}\"].recovery_relay_number // \"NONE\"' /etc/jenkins/test_config.json",
                  returnStdout: true
                ).trim()
                if (!(recoveryRelayNumber ==~ /[1-4]/)) {
                  error("Invalid or missing recovery_relay_number for ${selectedDeviceInfo.name}: '${recoveryRelayNumber}'. Configure a relay channel from 1 to 4 on the test agent.")
                }
                env.ORIN_RECOVERY_RELAY_NUMBER = recoveryRelayNumber
              }
              def testAgentSshUser = sh(
                script: 'IFS= read -r host < /proc/sys/kernel/hostname; printf %s "$host"',
                returnStdout: true
              ).trim()
              try {
                sh """
                  set -eu
                  . /var/lib/jenkins/jenkins.env
                  controller_url="\${CONTROLLER:-}"
                  controller_host="\${controller_url#*://}"
                  controller_host="\${controller_host%%/*}"
                  if [ -z "\$controller_host" ]; then
                    echo "Unable to derive Jenkins controller host from CONTROLLER='\$controller_url'"
                    exit 1
                  fi
                  mkdir -p /var/lib/jenkins/gcroots
                  find /var/lib/jenkins/gcroots \\
                    -maxdepth 1 \\
                    -type l \\
                    -name 'orin-agx-flash-script-*' \\
                    -mtime +7 \\
                    -delete
                  NIX_SSHOPTS="-i /run/secrets/ssh_host_ed25519_key -o StrictHostKeyChecking=no" \\
                    nix copy \\
                      --from ssh://${testAgentSshUser}@\$controller_host \\
                      --no-check-sigs \\
                      ${testAgentStorePaths}
                  nix-store --add-root "\$ORIN_FLASH_GCROOT" \\
                    --realise "\$ORIN_FLASH_SCRIPT_PATH"
                  if [ -n "\${ORIN_FLASH_GHAF_IMAGE_PATH:-}" ]; then
                    nix-store --add-root "\$ORIN_FLASH_GHAF_IMAGE_GCROOT" \\
                      --realise "\$ORIN_FLASH_GHAF_IMAGE_PATH"
                  fi
                """
                if (deviceInfo.tag == 'orin-nx') {
                  sh '''
                    set -eu
                    curl --fail-with-body --silent --show-error --request POST \
                      --form "relay=$ORIN_POWER_RELAY_NAME" --form "state=OFF" \
                      http://127.0.0.1:8000/api/set_state
                    sleep 3
                    curl --fail-with-body --silent --show-error --request POST \
                      --form "relay=relay-$ORIN_RECOVERY_RELAY_NUMBER" --form "state=ON" \
                      http://127.0.0.1:8000/api/set_state
                    sleep 1
                    curl --fail-with-body --silent --show-error --request POST \
                      --form "relay=$ORIN_POWER_RELAY_NAME" --form "state=ON" \
                      http://127.0.0.1:8000/api/set_state
                    set +x
                    for attempt in $(seq 1 30); do
                      recovery_device_found=false
                      for usb_device in /sys/bus/usb/devices/*; do
                        [ -r "$usb_device/idVendor" ] || continue
                        [ "$(cat "$usb_device/idVendor")" = '0955' ] || continue
                        product_id="$(cat "$usb_device/idProduct" 2>/dev/null || true)"
                        case "$product_id" in
                          7323|7423) recovery_device_found=true; break ;;
                        esac
                      done
                      if [ "$recovery_device_found" = true ]; then
                        echo "Orin NX detected in recovery mode."
                        break
                      fi
                      if [ "$attempt" -eq 30 ]; then
                        echo "Orin NX recovery USB IDs 0955:7323 or 0955:7423 were not found."
                        exit 1
                      fi
                      sleep 2
                    done
                    set -x
                  '''
                } else {
                  sh """
                    set -eu
                    curl --fail-with-body --silent --show-error \
                      --request POST \
                      --form "relay=\$ORIN_POWER_RELAY_NAME" \
                      --form "state=ON" \
                      http://127.0.0.1:8000/api/set_state
                    sleep 5
                    """
                }
                if (deviceInfo.tag != 'orin-nx') {
                  def boardctlOutput = sh(
                    script: '''
                      set +e
                      /run/wrappers/bin/sudo boardctl -t topo recovery 2>&1
                      echo "BOARDCTL_RC=$?"
                    ''',
                    returnStdout: true
                  ).trim()
                  println(boardctlOutput)
                  def boardctlRcLine = boardctlOutput.readLines().find { it.startsWith('BOARDCTL_RC=') }
                  if (boardctlRcLine == null) {
                    error('Unable to read boardctl return code')
                  }
                  def boardctlRc = boardctlRcLine - 'BOARDCTL_RC='
                  if (boardctlRc != '0') {
                    error("boardctl failed with return code ${boardctlRc}")
                  }
                  if (!boardctlOutput.contains('Recovery mode done.')) {
                    error("boardctl output did not contain 'Recovery mode done.'")
                  }
                }
                timeout(time: 60, unit: 'MINUTES') {
                  sh '''
                    set -eu
                    flash_scripts="$(find "${ORIN_FLASH_SCRIPT_PATH}/bin" -maxdepth 1 -type f -executable)"
                    flash_script_count="$(printf '%s\n' "$flash_scripts" | sed '/^$/d' | wc -l)"
                    if [ "$flash_script_count" -ne 1 ]; then
                      echo "Expected exactly one executable in ${ORIN_FLASH_SCRIPT_PATH}/bin"
                      printf '%s\n' "$flash_scripts"
                      exit 1
                    fi
                    flash_script="$(printf '%s\n' "$flash_scripts")"
                    flash_args=""
                    if [ -n "${ORIN_FLASH_GHAF_IMAGE_PATH:-}" ]; then
                      flash_args="-s ${ORIN_FLASH_GHAF_IMAGE_PATH}"
                      if [ "${ORIN_FLASH_SECURE_BOOT}" = "true" ]; then
                        flash_args="--secure-boot $flash_args"
                      fi
                    fi
                    /run/wrappers/bin/sudo "$flash_script" $flash_args
                  '''
                }
              } finally {
                sh '''
                  if [ -n "${ORIN_RECOVERY_RELAY_NUMBER:-}" ]; then
                    curl --fail --silent --show-error --request POST \
                      --form "relay=relay-$ORIN_RECOVERY_RELAY_NUMBER" --form "state=OFF" \
                      http://127.0.0.1:8000/api/set_state || true
                  fi
                  curl --fail-with-body --silent --show-error \
                    --request POST \
                    --form "relay=$ORIN_POWER_RELAY_NAME" \
                    --form "state=OFF" \
                    http://127.0.0.1:8000/api/set_state || \
                    echo "Warning: failed to turn off relay $ORIN_POWER_RELAY_NAME"
                  rm -f "$ORIN_FLASH_GCROOT" || true
                  rm -f "$ORIN_FLASH_GHAF_IMAGE_GCROOT" || true
                '''
              }
            }
          }
        }
      }
    }
  }
  post {
    always {
      script {
        artifactSupport.clean_controller_workdir()
      }
    }
  }
}
