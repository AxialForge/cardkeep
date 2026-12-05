Pod::Spec.new do |s|
  s.name             = 'cardkeep_apple_vision'
  s.version          = '0.1.0'
  s.summary          = 'On-device text and QR reading for CardKeep with Apple Vision.'
  s.homepage         = 'https://github.com/AxialForge/cardkeep'
  s.license          = { :type => 'Proprietary', :text => 'Part of CardKeep.' }
  s.author           = { 'AxialForge' => 'noreply@axialforge.invalid' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.frameworks       = 'Vision', 'UIKit'
  s.platform         = :ios, '15.5'
  s.swift_version    = '5.9'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
