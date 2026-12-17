#!/usr/bin/env groovy

@Library('ghafInfra') _

def REPO_URL = 'https://github.com/tiiuae/ghaf/'
def PIPELINE = [:]

def TARGETS = [
  [ target: "packages.x86_64-linux.doc",
    no_image: true, testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug",
    uefisign: true, sbom: true,
    tests: [
      [
        device_tag: 'lenovo-x1',
        variant: 'debug',
        testset: '_relayboot_regression_',
        test_secboot: true,
      ],
      [
        device_tag: 'darter-pro',
        variant: 'debug',
        testset: '_relayboot_regression_',
        test_secboot: true,
      ],
    ],
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug-secure-ab-sysupdate",
    secure_ab: true, sysupdate: true, uefisign: true,
    testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug-secure-ab",
    secure_ab: true, secure_ab_initial: true, uefisign: true,
    testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug-installer",
    uefisigniso: true, sbom: true,
    tests: [[
      device_tag: 'lenovo-x1',
      variant: 'debug-installer',
      testset: '_relayboot_regression_',
      test_secboot: true,
    ]],
  ],
  [ target: "packages.x86_64-linux.intel-laptop-storeDisk-debug-installer",
    uefisigniso: true, sbom: true,
    tests: [[
      device_tag: 'darter-pro',
      variant: 'storeDisk-debug-installer',
      testset: '_relayboot_regression_',
      test_secboot: true,
    ]],
  ],
  [ target: "packages.x86_64-linux.intel-laptop-release",
    testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-release-installer",
    testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-low-mem-debug",
    testset: null, sbom: true,
  ],
  [ target: "packages.aarch64-linux.nvidia-jetson-orin-agx-debug",
    testset: '_relayboot_regression_', test_secboot: true, uefisign: true, sbom: true,
  ],
  [ target: "packages.aarch64-linux.nvidia-jetson-orin-agx64-debug",
    testset: '_relayboot_regression_', test_secboot: true, secureboot_only: true,
    uefisign: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-agx-debug-from-x86_64",
    testset: '_relayboot_regression_', test_secboot: true, uefisign: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-agx-accelerated-guivm-debug-from-x86_64",
    no_image: true, testset: null, provenance: false,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-agx64-debug-from-x86_64",
    testset: '_relayboot_regression_', test_secboot: true, secureboot_only: true,
    uefisign: true, sbom: true,
  ],
  [ target: "packages.aarch64-linux.nvidia-jetson-orin-nx-debug",
    testset: '_relayboot_regression_', test_secboot: true, uefisign: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-nx-debug-from-x86_64",
    testset: '_relayboot_regression_', test_secboot: true, uefisign: true, sbom: true,
  ],
  [ target: "packages.aarch64-linux.nxp-imx8mp-evk-debug",
    testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-storeDisk-debug",
    testset: null, sbom: true,
  ],
]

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
          properties([
            disableConcurrentBuilds(abortPrevious: true),
            githubProjectProperty(displayName: '', projectUrlStr: REPO_URL),
            pipelineTriggers([
              cron(env.CI_ENV == 'prod' ? '0 20 * * *' : '')
            ]),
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
            checkoutUtils.checkout_remote_ref(REPO_URL, 'main')
          }
        }
      }
    }
    stage('Setup') {
      agent { label 'built-in' }
      steps {
        dir(artifactSupport.controller_workdir()) {
          script {
            def securebootDeviceTags = [
              'lenovo-x1': 'x1-sec-boot',
              'darter-pro': 'darter-sec-boot',
            ]
            def securebootTags = [
              'x1-sec-boot',
              'darter-sec-boot',
              'agx-64-sec-boot',
              'agx-sec-boot',
              'nx-sec-boot',
            ]
            def connectedSecurebootTags = securebootTags.findAll { deviceTag ->
              !nodesByLabel(label: deviceTag, offline: false).isEmpty()
            }
            def offlineSecurebootTags = securebootTags - connectedSecurebootTags
            if (env.SECUREBOOT_TESTS_REQUIRED == 'true' && !offlineSecurebootTags.isEmpty()) {
              unstable("Secure Boot test devices offline: ${offlineSecurebootTags.join(', ')}")
            }
            TARGETS.each { targetConfig ->
              targetConfig.tests?.each { testConfig ->
                if (testConfig.test_secboot) {
                  testConfig.secureboot_available = connectedSecurebootTags.contains(
                    securebootDeviceTags[testConfig.device_tag]
                  )
                }
              }
              if (targetConfig.test_secboot) {
                def securebootDeviceTag =
                  pipelineModel.device_info(targetConfig.target, true)?.tag
                targetConfig.secureboot_available =
                  connectedSecurebootTags.contains(securebootDeviceTag)
              }
            }
            PIPELINE = pipelineExecution.create_pipeline(
              TARGETS,
              null,
              null,
              [send_results_to_zephyr: env.CI_ENV == 'prod']
            )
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
  }
  post {
    always {
      script {
        artifactSupport.clean_controller_workdir()
      }
    }
  }
}
