Pod::Spec.new do |s|
  s.name = 'kd_texture'
  s.version = '0.1.0'
  s.summary = 'Native engine textures.'
  s.homepage = 'https://example.com'
  s.license = { :type => 'MIT' }
  s.author = { 'KubeDesk' => 'support@example.com' }
  s.source = { :path => '.' }
  s.source_files = 'kd_texture/Sources/kd_texture/**/*.{h,mm}'
  s.public_header_files = 'kd_texture/Sources/kd_texture/include/*.h'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'
  s.frameworks = 'CoreVideo', 'CoreMedia', 'VideoToolbox', 'UIKit'
  s.pod_target_xcconfig = { 'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17' }
end
