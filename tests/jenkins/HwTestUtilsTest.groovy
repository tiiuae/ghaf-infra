// SPDX-FileCopyrightText: 2026 TII (SSRC) and the Ghaf contributors
// SPDX-License-Identifier: Apache-2.0

import groovy.json.JsonOutput
import groovy.json.JsonSlurper

def repoRoot = new File(getClass().protectionDomain.codeSource.location.toURI()).parentFile.parentFile.parentFile
def classLoader = new GroovyClassLoader()
classLoader.parseClass('@interface NonCPS {}')
def hwTestUtils = new GroovyShell(classLoader).parse(
  new File(repoRoot, 'modules/jenkins/pipeline-library/vars/hwTestUtils.groovy')
)

def agx64Target = 'nvidia-jetson-orin-agx64-debug'
assert hwTestUtils.extra_tag_suffix(agx64Target, 'orin-agx-64') == 'NOTsecboot-only'
assert hwTestUtils.extra_tag_suffix(agx64Target, 'agx-64-sec-boot') == 'NOTexcl-secboot'

[
  [target: 'nvidia-jetson-orin-agx-debug', base: 'orin-agx', secure: 'agx-sec-boot'],
  [target: 'nvidia-jetson-orin-nx-debug', base: 'orin-nx', secure: 'nx-sec-boot'],
].each { device ->
  assert hwTestUtils.extra_tag_suffix(device.target, device.base) == 'NOTsecboot-only'
  assert hwTestUtils.extra_tag_suffix(device.target, device.secure) == 'NOTexcl-secboot'
}

def inNode = false
def env = [BUILD_URL: 'https://ci.example.invalid/job/build/1/', JOB_NAME: 'build', BUILD_ID: '1']
hwTestUtils.binding = new Binding([
  env: env,
  pipelineModel: new GroovyShell().parse(
    new File(repoRoot, 'modules/jenkins/pipeline-library/vars/pipelineModel.groovy')
  ),
  node: { String label, Closure body ->
    assert label == 'built-in'
    inNode = true
    env.JENKINS_HW_TEST_JOB = 'custom-hw-test'
    try {
      body()
    } finally {
      env.remove('JENKINS_HW_TEST_JOB')
      inNode = false
    }
  },
  string: { Map args -> args },
  booleanParam: { Map args -> args },
  build: { Map args ->
    assert !inNode : 'The downstream wait must release the controller executor'
    assert args.job == 'custom-hw-test'
    assert args.wait && !args.propagate
    assert args.parameters.find { it.name == 'OCI_IMAGE_REF' }.value == 'registry.example.invalid/image:tag'
    [absoluteUrl: 'https://ci.example.invalid/job/custom-hw-test/42/', number: 42, result: 'SUCCESS']
  },
])

def job = hwTestUtils.run_hw_test(
  'build', agx64Target, 'test-identity', '_relayboot_', 'dev',
  [primary: [reference: 'registry.example.invalid/image:tag']], false, 'dev'
)
assert job == [
  name: 'custom-hw-test',
  url: 'https://ci.example.invalid/job/custom-hw-test/42/',
  number: 42,
  result: 'SUCCESS',
]

def copyArgs = null
hwTestUtils.binding = new Binding([
  artifactSupport: new Expando(shell_quote: { String value -> "'${value}'" }),
  sh: { String script -> },
  specific: { String number -> number },
  copyArtifacts: { Map args -> copyArgs = args },
])
hwTestUtils.collect_hw_test_result('example', 'example', false, 'output', job)
assert copyArgs.target == 'output/test-results/example'
assert copyArgs.excludes == 'result.json'

// Collect a pre-Robot failure using ci-dev's API response shape.
def graph = [status: 'ok', data: [complete: true, stages: [
  [id: '1', name: 'Initialize', state: 'success', startTimeMillis: 1000, totalDurationMillis: 10],
  [id: '2', name: 'Run on test agent', state: 'failure', children: [
    [id: '3', name: 'Flash', state: 'failure'],
    [id: '4', name: 'Relay Boot test', state: 'skipped'],
  ]],
]]]
def steps = [status: 'ok', data: [runIsComplete: true, steps: [
  [id: '31', stageId: '3', state: 'failure', name: 'Shell Script'],
]]]
def responses = [:]
def requests = []
def warnings = []
def robotXml = [:]
def buildPath = '/job/custom-hw-test/42'
responses["${buildPath}/stages/tree".toString()] = graph
responses["${buildPath}/stages/allSteps".toString()] = steps
def exceptionPath = "${buildPath}/stages/exceptionText?nodeId=31".toString()
responses[exceptionPath] = 'Failed to connect target USB disk'
hwTestUtils.binding = new Binding([
  artifactSupport: new Expando(shell_quote: { String value -> "'${value}'" }),
  sh: { Map args ->
    def path = (args.script =~ /http:\/\/localhost:8081([^']+)/)[0][1]
    requests << path
    if (!responses.containsKey(path)) throw new IOException('API unavailable')
    def response = responses[path]
    if (response instanceof Exception) throw response
    response instanceof String ? response : JsonOutput.toJson(response)
  },
  readJSON: { Map args -> new JsonSlurper().parseText(args.text) },
  readFile: { Map args ->
    def path = args.file - '/var/lib/jenkins/jobs/custom-hw-test/builds/42/archive/'
    if (!robotXml.containsKey(path)) throw new IOException('Archive unavailable')
    robotXml[path]
  },
  error: { String message -> throw new IllegalArgumentException(message) },
  echo: { String message -> warnings << message },
])
def failedJob = [name: 'custom-hw-test', number: 42, result: 'FAILURE']
def diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.reason == 'Flash: Failed to connect target USB disk'
assert diagnostics.stages*.status == ['success', 'failure', 'failure', 'skipped']
assert diagnostics.stages[0].start_time_ms == 1000
assert diagnostics.stages[0].duration_ms == 10
assert diagnostics.stages[2].parent_id == '2'
assert diagnostics.stages[2].errors == [[
  node_id: '31', message: 'Failed to connect target USB disk',
]]
assert warnings.isEmpty()

// Shell exceptions are collected without fetching the step log.
responses[exceptionPath] = 'script returned exit code 1'
requests.clear()
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[2].errors == [[node_id: '31', message: 'script returned exit code 1']]
assert diagnostics.reason == 'Flash: script returned exit code 1'
assert !requests.any { it.endsWith('/wfapi/log') }
assert !diagnostics.stage_results_error

// Prefer this Robot invocation's XML; another invocation's XML is not enough.
steps.data.steps[0].name = 'Robot: relayboot'
def artifactsPath = "${buildPath}/api/json?tree=artifacts%5BrelativePath%5D".toString()
def outputXml = 'Robot-Framework/test-suites/relayboot/output.xml'
responses[artifactsPath] = [artifacts: [[relativePath: outputXml]]]
robotXml[outputXml] = '<robot><suite><test><status status="FAIL">No SSD found</status></test>' +
  '<status status="FAIL">Suite failed</status></suite></robot>'
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[2].errors == [[node_id: '31', message: 'No SSD found', output_xml: outputXml]]
assert diagnostics.reason == 'Flash: No SSD found'
steps.data.steps << [id: '32', stageId: '3', state: 'success', name: 'Robot: relayboot']
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[2].errors == [[node_id: '31', message: 'script returned exit code 1']]
steps.data.steps.removeLast()
steps.data.steps[0].name = 'Robot: regression'
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[2].errors == [[node_id: '31', message: 'script returned exit code 1']]
steps.data.steps[0].name = 'Shell Script'

// Filter credentials while preserving public infrastructure and PKCS#11 labels.
responses[exceptionPath] = 'https://ci.example.invalid/path pkcs11:token=NetHSM;object=public ' +
  'https://user:private-value@example.invalid/path?access_token=another-value ' +
  'Authorization: Bearer bearer-value password="password-value" ' +
  'ghp_123456789012345678901234567890123456 ' +
  '-----BEGIN OPENSSH PRIVATE KEY-----\nprivate-key-value\n-----END OPENSSH PRIVATE KEY-----'
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
def message = diagnostics.stages[2].errors[0].message
assert message.contains('https://ci.example.invalid/path pkcs11:token=NetHSM;object=public')
assert message.contains('https://[REDACTED]@example.invalid/path?access_token=[REDACTED]')
['private-value', 'another-value', 'bearer-value', 'password-value', 'ghp_', 'private-key-value'].each {
  assert !message.contains(it)
}

// Graph View supplies a header, an optional message, and stack frames.
def traceHeader = 'Found unhandled java.io.IOException exception:'
def stackFrame = 'PluginClassLoader for workflow-cps//org.example.Flash.run(Flash.java:42)'
responses[exceptionPath] = traceHeader + '\nFlash operation failed\nAdditional detail\n\t' + stackFrame
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[2].errors[0].message == 'Flash operation failed'
assert diagnostics.reason == 'Flash: Flash operation failed'
responses[exceptionPath] = traceHeader + '\n' + stackFrame
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[2].errors[0].message == 'Hardware job step failed'
assert diagnostics.reason == 'Flash: Hardware job step failed'
assert !diagnostics.stage_results_error
responses[exceptionPath] = 'x' * 600
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[2].errors[0].message == 'x' * 512

// Keep collecting after broken Robot XML and prefer the earlier stage for the summary.
graph.data.stages = [
  [id: '4', name: 'Relay Boot test', state: 'unstable'],
  [id: '5', name: 'Regression test', state: 'unstable'],
  [id: '6', name: 'Cleanup', state: 'failure'],
]
steps.data.steps = [
  [id: '41', stageId: '4', state: 'failure', name: 'Robot: relayboot'],
  [id: '51', stageId: '5', state: 'failure', name: 'Robot: regression'],
  [id: '61', stageId: '6', state: 'failure', name: 'Shell Script'],
]
def bootExceptionPath = "${buildPath}/stages/exceptionText?nodeId=41".toString()
responses[bootExceptionPath] = 'script returned exit code 1'
responses["${buildPath}/stages/exceptionText?nodeId=51".toString()] = 'script returned exit code 1'
responses["${buildPath}/stages/exceptionText?nodeId=61".toString()] = 'Cleanup failed'
def regressionXml = 'Robot-Framework/test-suites/regression/output.xml'
responses[artifactsPath].artifacts << [relativePath: regressionXml]
robotXml[outputXml] = '<robot>'
robotXml[regressionXml] = '<robot><suite><test><status status="FAIL"/></test>' +
  '<status status="FAIL">Suite teardown failed</status></suite></robot>'
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stage_results_error
assert diagnostics.stages*.errors.flatten()*.message == [
  'script returned exit code 1', 'Suite teardown failed', 'Cleanup failed',
]
assert diagnostics.reason == 'Relay Boot test: script returned exit code 1'

// Missing exception and artifact-list responses leave a fallback and preserve later failures.
def bootException = responses.remove(bootExceptionPath)
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stage_results_error
assert diagnostics.stages*.errors.flatten()*.message == [
  'Hardware job step failed', 'Suite teardown failed', 'Cleanup failed',
]
responses[bootExceptionPath] = bootException
responses.remove(artifactsPath)
requests.clear()
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stage_results_error
assert diagnostics.stages*.errors.flatten()*.message == [
  'script returned exit code 1', 'script returned exit code 1', 'Cleanup failed',
]
assert requests.count(artifactsPath) == 1

def interruption = new InterruptedException('Build interrupted')
for (path in [artifactsPath, bootExceptionPath]) {
  responses[path] = interruption
  try {
    hwTestUtils.collect_hw_test_stages(failedJob)
    assert false : 'Build interruption must propagate'
  } catch (InterruptedException e) {
    assert e.is(interruption)
  }
}
warnings.clear()

graph.data.stages = [[id: '1', name: 'Flash', state: 'success']]
steps.data.steps = []
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob + [result: 'SUCCESS'])
assert diagnostics.stages[0].status == 'success'
assert !diagnostics.containsKey('reason')

// Metadata outages preserve a partial snapshot and never fail result collection.
responses.remove("${buildPath}/stages/allSteps".toString())
diagnostics = hwTestUtils.collect_hw_test_stages(failedJob)
assert diagnostics.stages[0].status == 'success'
assert diagnostics.stage_results_error
assert warnings.size() == 1
