require 'json'

package = JSON.parse(File.read(File.join(__dir__, 'package.json')))

unless system('bash', File.join(__dir__, 'rust', 'expand-ios-xcframework.sh'))
  raise 'ReactNativeProseEditor could not expand ios/EditorCore.xcframework from its published archive'
end

Pod::Spec.new do |s|
  s.name           = 'ReactNativeProseEditor'
  # Expo autolinking imports the pod's public Swift module by pod name. Keep
  # this independent from header_dir, which only defines Fabric C++ headers.
  s.module_name    = 'ReactNativeProseEditor'
  s.version        = package['version']
  s.summary        = package['description']
  s.description    = package['description']
  s.license        = { :type => 'Apache-2.0', :file => 'LICENSE' }
  s.author         = 'Apollo HG'
  s.homepage       = 'https://github.com/apollohg/react-native-rich-text-editor'
  s.platforms      = { :ios => '16.4' }
  s.swift_version  = '5.9'
  s.source         = { git: 'https://github.com/apollohg/react-native-rich-text-editor.git' }
  # UniFFI's generated Swift bindings import a companion Clang module
  # (`editor_coreFFI`) via a custom modulemap. CocoaPods does not support
  # custom module maps on Swift static libraries, so this pod must build as
  # a framework.
  s.static_framework = false

  s.resource_bundles = { 'NativeEditorIcons' => ['android/src/main/assets/editor-icons/*.{ttf,json}'] }

  s.dependency 'ExpoModulesCore'
  s.dependency 'SVGgh', '~> 1.12.1'

  # Swift source files (including generated UniFFI bindings).
  s.source_files = ['ios/*.swift', 'ios/Fabric/*.{h,mm}', 'ios/Viewer/**/*.{swift,h,mm}', 'ios/Tables/**/*.swift', 'common/cpp/**/*.{h,cpp}']
  # These Objective-C++/C++ Fabric implementation headers import React C++
  # headers. Keeping them private prevents Swift's umbrella module from
  # importing them while preserving their availability to this pod's sources.
  s.private_header_files = [
    'ios/Fabric/NativeEditorFocusHostComponentView.h',
    'ios/Viewer/Fabric/PREPPreparedProseViewerComponentView.h',
    'common/cpp/react/renderer/components/PreparedProseViewer/**/*.h',
  ]
  s.header_dir = 'react/renderer/components/PreparedProseViewer'

  # Prebuilt Rust static library as XCFramework.
  s.vendored_frameworks = 'ios/EditorCore.xcframework'

  # The UniFFI C header and modulemap for the Rust FFI layer.
  s.preserve_paths = [
    'ios/editor_coreFFI/**/*',
    'ios/EditorCore.xcframework/**/*',
  ]

  # Dependents import this pod's Swift module, which in turn imports editor_coreFFI.
  # Publish the companion Clang module in the pod's build directory, already on
  # dependent Swift targets' include paths.
  s.script_phases = [{
    :name => 'Expose editor_coreFFI',
    :execution_position => :before_compile,
    :script => <<~SCRIPT,
      set -e
      ffi_destination="${PODS_CONFIGURATION_BUILD_DIR}/ReactNativeProseEditor"
      mkdir -p "$ffi_destination"
      cp "${PODS_TARGET_SRCROOT}/ios/editor_coreFFI/editor_coreFFI.h" "$ffi_destination/"
      cp "${PODS_TARGET_SRCROOT}/ios/editor_coreFFI/module.modulemap" "$ffi_destination/"
    SCRIPT
    :input_files => [
      '${PODS_TARGET_SRCROOT}/ios/editor_coreFFI/editor_coreFFI.h',
      '${PODS_TARGET_SRCROOT}/ios/editor_coreFFI/module.modulemap',
    ],
    :output_files => [
      '${PODS_CONFIGURATION_BUILD_DIR}/ReactNativeProseEditor/editor_coreFFI.h',
      '${PODS_CONFIGURATION_BUILD_DIR}/ReactNativeProseEditor/module.modulemap',
    ],
  }]

  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    'SWIFT_COMPILATION_MODE' => 'wholemodule',
    'SWIFT_INCLUDE_PATHS' => '$(PODS_CONFIGURATION_BUILD_DIR)/ReactNativeProseEditor',
    'HEADER_SEARCH_PATHS' => '$(PODS_CONFIGURATION_BUILD_DIR)/ReactNativeProseEditor $(PODS_TARGET_SRCROOT)/common/cpp',
  }
  s.user_target_xcconfig = {
    'SWIFT_INCLUDE_PATHS' => '$(PODS_CONFIGURATION_BUILD_DIR)/ReactNativeProseEditor',
  }

  # React Native must merge its Fabric and Yoga dependency settings after this
  # package-owned configuration. In particular, do not replace the helper's
  # generated private Yoga search path with a hand-maintained equivalent.
  install_modules_dependencies(s)
end
