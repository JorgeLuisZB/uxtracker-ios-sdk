Pod::Spec.new do |s|
  s.name             = 'UxTrackerSDK'
  s.version          = '1.0.0-beta.2'
  s.summary          = 'UxTracker product analytics SDK for iOS.'
  s.description      = 'Native iOS SDK for UxTracker: durable event queue, batching, retries, sessions and identity, following the UxTracker ingestion protocol v1.'
  s.homepage         = 'https://github.com/JorgeLuisZB/uxtracker-ios-sdk'
  s.license          = { :type => 'Commercial', :file => 'LICENSE' }
  s.author           = { 'WZA Group' => 'jorgezb.contact@gmail.com' }
  s.source           = { :git => 'https://github.com/JorgeLuisZB/uxtracker-ios-sdk.git', :tag => s.version.to_s }

  s.ios.deployment_target = '13.0'
  s.swift_version = '5.9'

  s.source_files = 'Sources/UxTrackerSDK/**/*.swift'
  s.resource_bundles = { 'UxTrackerSDKPrivacy' => ['Sources/UxTrackerSDK/PrivacyInfo.xcprivacy'] }
  s.frameworks = 'Foundation', 'UIKit', 'Network'
  s.libraries = 'sqlite3'
end
