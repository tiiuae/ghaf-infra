// SPDX-FileCopyrightText: 2022-2026 TII (SSRC) and the Ghaf contributors
// SPDX-License-Identifier: Apache-2.0

// XmlSlurper is in groovy.util on Jenkins and groovy.xml in newer Groovy.
import groovy.xml.*

private def get_test_conf_property(String file_path, String device, String property) {
  def device_data = readJSON file: file_path
  def property_data = "${device_data['addresses'][device][property]}"
  println "Got device '${device}' property '${property}' value: '${property_data}'"
  return property_data
}

def extra_tag_suffix(String target, String deviceTag) {
  def filters = []
  if (target.contains("lenovo-x1") || target.contains("darp11-b")) {
    filters.add(target.contains("storeDisk") ? 'NOTexcl-storeDisk' : 'NOTstoreDisk-only')
    filters.add(target.contains("installer") ? 'NOTexcl-installer' : 'NOTinstaller-only')
  }
  if (target.contains("lenovo-x1")) {
    filters.add(deviceTag == 'x1-sec-boot' ? 'NOTexcl-secboot' : 'NOTsecboot-only')
  }
  if (target.contains("darp11-b")) {
    filters.add(deviceTag == 'darter-sec-boot' ? 'NOTexcl-secboot' : 'NOTsecboot-only')
  }
  if (target.contains("nvidia-jetson-orin-")) {
    filters.add(deviceTag in ['agx-64-sec-boot', 'agx-sec-boot', 'nx-sec-boot'] ?
      'NOTexcl-secboot' : 'NOTsecboot-only')
  }
  return filters.unique().join('')
}

private def wrapped_usb_switch(String command) {
  return "(${command}; rc=\$?; /run/wrappers/bin/sudo udevadm settle --timeout=10 || true; sleep 2; exit \$rc)"
}

def acroname_commands(String conf_file_path, String device_name) {
  def serial = get_test_conf_property(conf_file_path, device_name, 'usbhub_serial')
  return [
    acroname_reset_cmd: "/run/wrappers/bin/sudo AcronameHubCLI -r -s ${serial} && sleep 5",
    mount_cmd: wrapped_usb_switch("/run/wrappers/bin/sudo AcronameHubCLI -u 0 -s ${serial}"),
    unmount_cmd: wrapped_usb_switch("/run/wrappers/bin/sudo AcronameHubCLI -u 1 -s ${serial}"),
  ]
}

def resolve_flash_target(String conf_file_path, String device_name, String mount_cmd, String unmount_cmd) {
  def dev = get_test_conf_property(conf_file_path, device_name, 'ext_drive_by-id')
  println "Checking that flash target '${dev}' is connected..."
  def status = sh(returnStatus: true, script: """
    if /run/wrappers/bin/sudo test -f ${dev}; then
      echo "dev ${dev} found as regular file, removing the file and trying re-mount"
      /run/wrappers/bin/sudo rm ${dev}
    fi

    for attempt in \$(seq 1 3); do
      echo "Connecting target USB disk to test agent, attempt \${attempt}/3..."
      if ${mount_cmd}; then
        for wait_round in \$(seq 1 45); do
          /run/wrappers/bin/sudo udevadm settle --timeout=2 || true
          if /run/wrappers/bin/sudo test -L ${dev}; then
            echo "Symlink ${dev} found."
            exit 0
          fi
          sleep 2
        done

        echo "Symlink ${dev} not found after attempt \${attempt}."
      else
        mount_status=\$?
        echo "Connecting target USB disk command failed with exit status \${mount_status}."
      fi

      if [ "\${attempt}" -lt 3 ]; then
        echo "Toggling USB hub back to target before retry."
        if ! ${unmount_cmd}; then
          echo "Failed to toggle USB hub back to target; continuing to next connect attempt."
        fi
      fi
    done

    echo "Symlink ${dev} not found. Failed to connect target USB disk to test agent."
    echo "Check USB cables. Maybe need to reboot test agent or Acroname USB hub."
    echo "Block devices visible on test agent:"
    lsblk -S -o NAME,TRAN,SERIAL,MODEL,SIZE,STATE || true
    echo "Recent USB/storage kernel messages:"
    /run/wrappers/bin/sudo dmesg -T | tail -n 80 | sed 's/^/  /' || true
    echo "Aborting flashing ${device_name}"
    exit 1
  """)
  if (status != 0) error('Failed to connect target USB disk')
  return dev
}

def assert_flash_target_unmounted(String dev) {
  println "Checking that flash target '${dev}' is disconnected from the test agent..."
  def status = sh(returnStatus: true, script: """
    for wait_round in \$(seq 1 45); do
      /run/wrappers/bin/sudo udevadm settle --timeout=2 || true
      if ! /run/wrappers/bin/sudo test -L ${dev}; then
        echo "Symlink ${dev} removed."
        exit 0
      fi
      sleep 2
    done

    echo "Symlink ${dev} was found. Failed to unmount target USB disk from test agent."
    echo "Resolved target: \$(/run/wrappers/bin/sudo readlink -f ${dev} || true)"
    exit 1
  """)
  if (status != 0) error('Target USB disk did not disconnect')
}

def run_hw_test(
  String buildShortname,
  String testTargetName,
  String testIdentity,
  String testset,
  String testagent_host,
  Map oci_result,
  boolean secureboot,
  String ci_env,
  String deviceTag = null,
  boolean sendResultsToZephyr = false,
  Map extraParams = [:]) {
  def jobName = null
  node('built-in') {
    jobName = env.JENKINS_HW_TEST_JOB
  }
  // Keep the blocking downstream wait outside node('built-in') so the hardware job
  // can acquire a controller executor for its own initialization stages.
  def build_href = "<a href=\"${pipelineModel.html_escape(env.BUILD_URL)}\">" +
    "${pipelineModel.html_escape("${env.JOB_NAME}#${env.BUILD_ID}")}</a>"
  def normalizedTestTarget = testTargetName?.trim()
  def normalizedTestIdentity = testIdentity?.trim()
  def normalizedDeviceTag = deviceTag?.trim()
  def desc = normalizedTestIdentity ?
    "Triggered by ${build_href}<br>(${pipelineModel.html_escape(normalizedTestIdentity)})" :
    "Triggered by ${build_href}<br>(${pipelineModel.html_escape(buildShortname)})"
  def test_params = [
    string(name: "TESTSET", value: testset),
    string(name: "DESC", value: desc),
    string(name: "TESTAGENT_HOST", value: testagent_host ?: ''),
    booleanParam(name: "USE_FLAKE_PINNED_CI_TEST", value: ci_env == "release"),
    booleanParam(name: "RELOAD_ONLY", value: false),
    booleanParam(name: "SECUREBOOT", value: secureboot),
    booleanParam(name: "SEND_RESULTS_TO_ZEPHYR", value: sendResultsToZephyr),
  ]
  if (oci_result == null) {
    error("Missing OCI publish result for ${buildShortname}; cannot trigger ${jobName}")
  }
  test_params << string(name: "OCI_IMAGE_REF", value: oci_result.primary.reference)
  if (normalizedTestTarget) {
    test_params << string(name: "TEST_TARGET", value: normalizedTestTarget)
  }
  if (normalizedDeviceTag) {
    test_params << string(name: "DEVICE_TAG", value: normalizedDeviceTag)
  }
  extraParams.each { name, value ->
    if (value?.toString()?.trim()) {
      test_params << string(name: name, value: value.toString().trim())
    }
  }
  def job = build(job: jobName, propagate: false, wait: true,
    parameters: test_params
  )
  return [
    name: jobName,
    url: job.absoluteUrl,
    number: job.number,
    result: job.result,
  ]
}

private def jenkins_api(String path) {
  // Match the controller-local access used by scheduled deployment. These
  // headers identify a read-only group; they never pass through the public proxy.
  return sh(
    script: "curl --silent --show-error --fail --connect-timeout 5 --max-time 30 " +
      "-H 'X-Forwarded-User: pipeline-diagnostics' " +
      "-H 'X-Forwarded-Groups: pipeline-diagnostics' " +
      artifactSupport.shell_quote("http://localhost:8081${path}"),
    returnStdout: true
  ).trim()
}

@NonCPS
private def public_step_message(String message) {
  def redacted = (message ?: '').trim()
    .replaceAll(/(?s)-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----.*?(?:-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----|$)/, '[REDACTED]')
    .replaceAll(/\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{30,})\b/, '[REDACTED]')
    .replaceAll(/(?i)(\b[a-z][a-z0-9+.-]*:\/\/)[^\s\/@:]+:[^\s\/@]+@/, '$1[REDACTED]@')
    .replaceAll(/(?i)(\b(?:Bearer|Basic)\s+)[A-Za-z0-9_.\/+=:-]+/, '$1[REDACTED]')
    .replaceAll(/(?i)((?:password|passwd|client[_-]secret|access[_-]token|refresh[_-]token|api[_-]key|secret[_-]key|[?&]token|--token)["']?\s*[:= ]\s*)(?:"(?:\\.|[^"\\])*+"|'(?:\\.|[^'\\])*+'|[^\s"'<>;&,}\]]+)/, '$1[REDACTED]')
  // Graph View prefixes unexpected exceptions and prints frames without an "at " prefix.
  def body = redacted.replaceFirst(/^Found unhandled \S+ exception:(?:\R|$)/, '')
  def summary = body.trim().replaceFirst(/(?s)\R.*/, '').trim()
  if (body != redacted && summary ==~ /(?:.+\/)?\S+\.\S+\([^()]*\)/) return ''
  return summary.take(512)
}

@NonCPS
private def robot_failure_message(String xml) {
  def suiteMessage = ''
  for (node in new XmlSlurper().parseText(xml).depthFirst()) {
    if (node.name() == 'status' && node.attributes().get('status') == 'FAIL') {
      def message = node.text().trim()
      def parent = node.parent().name()
      if (message && parent == 'test') return message
      if (message && parent == 'suite' && !suiteMessage) suiteMessage = message
    }
  }
  return suiteMessage
}

private def stage_entries(List nodes, String parentId = null) {
  return nodes.collectMany { node ->
    def entry = [
      id: node.id,
      name: node.name,
      status: node.state,
      start_time_ms: node.startTimeMillis,
      duration_ms: node.totalDurationMillis,
    ]
    if (parentId != null) entry.parent_id = parentId
    return [entry] + stage_entries(node.children ?: [], node.id)
  }
}

def collect_hw_test_stages(Map job) {
  def result = [:]
  def incomplete = false
  try {
    // Managed job names are restricted to flat, URL-safe names by the module.
    def buildPath = "/job/${job.name}/${job.number}"
    def graph = readJSON(text: jenkins_api("${buildPath}/stages/tree"), returnPojo: true)
    if (graph.status != 'ok' || graph.data?.complete != true || !(graph.data.stages instanceof List)) {
      error('Completed hardware job stage graph is unavailable')
    }
    result.stages = stage_entries(graph.data.stages)
    def stagesById = result.stages.collectEntries { [(it.id): it] }
    def steps = readJSON(text: jenkins_api("${buildPath}/stages/allSteps"), returnPojo: true)
    if (steps.status != 'ok' || steps.data?.runIsComplete != true || !(steps.data.steps instanceof List)) {
      error('Completed hardware job steps are unavailable')
    }
    def robotArtifacts = null
    steps.data.steps.each { step ->
      def stage = stagesById[step.stageId]
      if (stage != null && step.state in ['failure', 'aborted']) {
        if (stage.errors == null) stage.errors = []
        def failure = [node_id: step.id]
        stage.errors << failure
        try {
          def message = jenkins_api("${buildPath}/stages/exceptionText?nodeId=${step.id}")
          failure.message = public_step_message(message)
          // Repeated Robot names overwrite their output directory. Only the
          // last invocation can own the archived XML.
          if (message ==~ /script returned exit code -?\d+/ && step.name?.startsWith('Robot: ') &&
            !steps.data.steps.any { it.name == step.name && it.id.toLong() > step.id.toLong() }) {
            if (robotArtifacts == null) {
              // If the lookup fails, keep an empty list for the remaining steps.
              robotArtifacts = []
              def artifacts = readJSON(
                text: jenkins_api("${buildPath}/api/json?tree=artifacts%5BrelativePath%5D"), returnPojo: true
              )
              if (!(artifacts.artifacts instanceof List)) error('Hardware job artifact list is unavailable')
              robotArtifacts = artifacts.artifacts
            }
            def outputXml = "Robot-Framework/test-suites/${step.name.substring(7)}/output.xml".toString()
            if (robotArtifacts.any { it.relativePath == outputXml }) {
              failure.output_xml = outputXml
              def robotMessage = robot_failure_message(readFile(
                file: "/var/lib/jenkins/jobs/${job.name}/builds/${job.number}/archive/${outputXml}"
              ))
              failure.message = public_step_message(robotMessage) ?: failure.message
            }
          }
        } catch (InterruptedException e) {
          throw e
        } catch (Exception e) {
          incomplete = true
        }
        failure.message = failure.message ?: 'Hardware job step failed'
      } else if (stage != null && step.state == 'unstable') {
        if (stage.warnings == null) stage.warnings = []
        stage.warnings << [
          node_id: step.id,
          message: public_step_message(step.name) ?: 'Hardware job step marked unstable',
        ]
      }
    }
  } catch (InterruptedException e) {
    throw e
  } catch (Exception e) {
    // Keep any stages already collected, without turning a diagnostics outage
    // into a test failure or preventing the existing results from publishing.
    incomplete = true
  }
  if (incomplete) {
    result.stage_results_error = 'Unable to collect complete hardware job stage results'
    echo("${result.stage_results_error}: ${job.name} #${job.number}")
  }
  if (job.result != 'SUCCESS') {
    def stages = result.stages ?: []
    def failedStage = stages.find { it.status in ['failure', 'aborted', 'unstable'] && it.errors }
    def warningStage = stages.find { it.warnings }
    if (failedStage) {
      def failure = failedStage.errors.last()
      result.reason = "${failedStage.name}: ${failure.message}".toString()
    } else if (warningStage) {
      result.reason = "${warningStage.name}: ${warningStage.warnings.last().message}".toString()
    }
  }
  return result
}

def collect_hw_test_result(
  String testIdentity,
  String testPathKey,
  boolean secureboot,
  String output,
  Map job) {
  def logPrefix = secureboot ? "${job.name} log SB '${testIdentity}:" : "${job.name} log '${testIdentity}:"
  println(logPrefix)
  def logPath = artifactSupport.shell_quote("/var/lib/jenkins/jobs/${job.name}/builds/${job.number}/log")
  sh "cat ${logPath} | sed 's/^/    /'"
  if (job.result != "SUCCESS") {
    unstable("FAILED: ${testIdentity}")
    currentBuild.result = "FAILURE"
    artifactSupport.append_to_build_description(
      "<a href=\"${pipelineModel.html_escape(job.url)}\">⛔ ${pipelineModel.html_escape(testIdentity)}</a>"
    )
  }
  def artifactsTarget = "${output}/test-results/${testPathKey}"
  copyArtifacts(
    projectName: job.name,
    selector: specific("${job.number}"),
    target: artifactsTarget,
    excludes: 'result.json',
    optional: true
  )
}
def download_verified_image(String reference, String outputDir, boolean secureboot, boolean fresh) {
  def manifestPath = artifactSupport.fetch_build_manifest(reference, outputDir)
  def manifest = readJSON file: manifestPath
  def image = artifactSupport.main_image(manifest)
  if (!image?.path || !image.signature?.path || !image.signature?.signing_key) {
    error('Build manifest must identify a signed main image for flashing')
  }

  def quotedReference = artifactSupport.shell_quote(reference)
  sh "oras pull --keep-old-files -o ${artifactSupport.shell_quote(outputDir)} ${quotedReference}"
  def imagePath = artifactSupport.downloaded_file(outputDir, image.path)
  def signaturePath = artifactSupport.downloaded_file(outputDir, image.signature.path)
  if (fileExists("${outputDir}/attestations")) {
    error('Unexpected attestations directory in the primary OCI artifact')
  }

  def roles = [provenance: 'application/vnd.in-toto+json']
  if (manifest.uefi_sign_requested == true) {
    roles.uefi_provenance = 'application/vnd.ghaf.uefi-provenance.v1+json'
  }
  roles.each { role, artifactType ->
    def entry = manifest.attestations?.get(role)
    if (!(entry?.digest?.sha256 ==~ /[0-9a-f]{64}/) ||
        !entry?.path?.startsWith('attestations/') || entry.signature?.path != "${entry.path}.sig") {
      error("Build manifest must bind the ${role} referrer")
    }
    def referrerDir = "${outputDir}-${role}"
    dir(referrerDir) {
      sh "ghaf-fetch --referrer ${artifactType} --layer-digest sha256:${entry.digest.sha256} ${quotedReference}"
    }
    [entry.path, entry.signature.path].each { path ->
      def source = artifactSupport.downloaded_file(referrerDir, path)
      sh "install -D -- ${artifactSupport.shell_quote(source)} ${artifactSupport.shell_quote("${outputDir}/${path}")}"
    }
  }

  sh """
    policy-checker uefi ${artifactSupport.shell_quote(outputDir)} ${fresh ? '--fresh' : ''} ${secureboot ? '--require-uefi' : ''} \
      --policy /etc/jenkins/provenance-trust-policy.yaml --file ${artifactSupport.shell_quote(image.path)}
    verify-signature image ${artifactSupport.shell_quote(imagePath)} \
      ${artifactSupport.shell_quote(signaturePath)} ${artifactSupport.shell_quote(image.signature.signing_key)}
  """
  return imagePath
}
