Pod::Spec.new do |s|
  s.name             = 'CluphySDK'
  s.version          = '1.0.0-beta.3'
  s.summary          = 'Cluphy product analytics SDK for iOS.'
  s.description      = 'Native iOS SDK for Cluphy: durable event queue, batching, retries, sessions and identity.'
  s.homepage         = 'https://github.com/JorgeLuisZB/cluphy-ios-sdk'
  s.license          = { :type => 'Commercial', :file => 'LICENSE' }
  s.author           = { 'WZA Group' => 'legal@wzagroup.com' }
  s.source           = { :git => 'https://github.com/JorgeLuisZB/cluphy-ios-sdk.git', :tag => s.version.to_s }

  s.ios.deployment_target = '13.0'
  s.swift_version = '5.9'

  s.source_files = 'Sources/CluphySDK/**/*.swift'
  s.resource_bundles = { 'CluphySDKPrivacy' => ['Sources/CluphySDK/PrivacyInfo.xcprivacy'] }
  s.frameworks = 'Foundation', 'UIKit', 'Network'
  s.libraries = 'sqlite3'
end
