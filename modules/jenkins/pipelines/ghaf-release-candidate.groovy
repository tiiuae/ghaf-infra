#!/usr/bin/env groovy

@Library('ghafInfra') _

def REPO_URL = 'https://github.com/tiiuae/ghaf/'
def PIPELINE = [:]
def PIPELINE_OPTIONS = [source_vsa_required: true]

def ALL_RELEASE_TARGETS = [
  [ target: "packages.x86_64-linux.doc",
    no_image: true, testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug",
    uefisign: true, build_otapin: true, sbom: true,
    tests: [
      [
        device_tag: 'lenovo-x1',
        variant: 'debug',
        testset: '_relayboot_bat_',
      ],
      [
        device_tag: 'darter-pro',
        variant: 'debug',
        testset: '_relayboot_bat_',
      ],
    ],
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug-installer",
    testset: null, uefisigniso: true, sbom: true,
  ],
  [ target: "packages.aarch64-linux.nvidia-jetson-orin-agx-debug",
    testset: '_relayboot_bat_', uefisign: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-agx-debug-from-x86_64",
    testset: '_relayboot_bat_', uefisign: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-agx-debug-from-x86_64-flash-script-closure",
    no_image: true, publish_oci: true, testset: null,
  ],
  [ target: "packages.aarch64-linux.nvidia-jetson-orin-nx-debug",
    testset: '_relayboot_bat_', uefisign: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-nx-debug-from-x86_64",
    testset: '_relayboot_bat_', uefisign: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.nvidia-jetson-orin-nx-debug-from-x86_64-flash-script-closure",
    no_image: true, publish_oci: true, testset: null,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-storeDisk-debug-installer",
    testset: null, uefisigniso: true, sbom: true,
  ],
]

def LAPTOP_RELEASE_TARGETS = [
  [ target: "packages.x86_64-linux.doc",
    no_image: true, testset: null, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug",
    uefisign: true, build_otapin: true, sbom: true,
    tests: [
      [
        device_tag: 'lenovo-x1',
        variant: 'debug',
        testset: '_relayboot_bat_',
      ],
      [
        device_tag: 'darter-pro',
        variant: 'debug',
        testset: '_relayboot_bat_',
      ],
    ],
  ],
  [ target: "packages.x86_64-linux.intel-laptop-debug-installer",
    testset: null, uefisigniso: true, sbom: true,
  ],
  [ target: "packages.x86_64-linux.intel-laptop-storeDisk-debug-installer",
    testset: null, uefisigniso: true, sbom: true,
  ],
]

def MINIMAL_BUILD_TARGETS = [
  [ target: "packages.x86_64-linux.intel-laptop-debug",
    sbom: true,
    tests: [
      [
        device_tag: 'lenovo-x1',
        variant: 'debug',
        testset: '_relayboot_',
      ],
    ],
  ],
  [ target: "packages.aarch64-linux.nvidia-jetson-orin-agx-debug",
    device_tag: 'orin-agx', testset: '_relayboot_', sbom: true,
  ],
]

properties([
  githubProjectProperty(displayName: '', projectUrlStr: REPO_URL),
  parameters([
    [
      $class: 'ChoiceParameter',
      name: 'RELEASE_TARGETS_SET',
      choiceType: 'PT_RADIO',
      description: '''
        Select a release target set. Build fails if unselected.'''.stripIndent(),
      script: [
        $class: 'GroovyScript',
        script: [
          classpath: [],
          sandbox: true,
          script: "return ['All targets','Only laptop targets','Minimal build targets (cache warming)']"
        ]
      ]
    ],
    string(name: 'GITREF', defaultValue: 'main', description: 'Ghaf git reference (Commit/Branch/Tag)')
  ])
])
pipeline {
  agent none
  triggers {
    githubPush()
  }
  options {
    buildDiscarder(logRotator(numToKeepStr: '30'))
  }
  stages {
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
            checkoutUtils.checkout_remote_ref(REPO_URL, params.GITREF)
          }
        }
      }
    }
    stage('Setup') {
      agent { label 'built-in' }
      steps {
        dir(artifactSupport.controller_workdir()) {
          script {
            def targets
            if (params.RELEASE_TARGETS_SET.contains('All targets')) {
              println('All release targets selected')
              targets = ALL_RELEASE_TARGETS
            } else if (params.RELEASE_TARGETS_SET.contains('Only laptop targets')){
              println('Only laptop release targets selected')
              targets = LAPTOP_RELEASE_TARGETS
            } else if (params.RELEASE_TARGETS_SET.contains('Minimal build targets')){
              println('Minimal build targets selected')
              // Boot test only devices that have a test agent online
              targets = MINIMAL_BUILD_TARGETS.collect {
                def deviceTag = it.device_tag ?: it.tests[0].device_tag
                nodesByLabel(label: deviceTag, offline: false).isEmpty() ? it + [testset: null, tests: []] : it
              }
            } else {
              error('Release targets pre-set was not selected')
            }
            // CI_ENV is available after Jenkins allocates the built-in agent.
            if (env.CI_ENV == 'vm') {
              targets = targets.collect { it + [uefisign: false, uefisigniso: false] }
            }
            PIPELINE = pipelineExecution.create_pipeline(targets, null, null, PIPELINE_OPTIONS)
          }
        }
      }
    }
    stage('Build and test') {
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
