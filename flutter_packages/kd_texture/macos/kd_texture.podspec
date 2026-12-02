Pod::Spec.new do |s|
  s.name = 'kd_texture'
  s.version = '0.1.0'
  s.summary = 'Native engine textures for decoded desktop video.'
  s.description = s.summary
  s.homepage = 'https://example.com'
  s.license = { :type => 'MIT' }
  s.author = 'KubeDesk contributors'
  s.source = { :path => '.' }
  s.source_files = 'kd_texture/Sources/kd_texture/**/*.{h,mm}'
  s.public_header_files = 'kd_texture/Sources/kd_texture/include/*.h'
  s.dependency 'FlutterMacOS'
  s.platform = :osx, '10.15'
  s.frameworks = 'CoreVideo', 'ApplicationServices'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'CLANG_ENABLE_OBJC_ARC' => 'YES', 'CLANG_CXX_LANGUAGE_STANDARD' => 'c++17' }
end
