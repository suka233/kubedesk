Pod::Spec.new do |s|
  s.name = 'kd_bridge'
  s.version = '0.1.0'
  s.summary = 'System clipboard images for Flutter.'
  s.homepage = 'https://example.com'
  s.license = { :type => 'MIT' }
  s.author = { 'KubeDesk' => 'support@example.com' }
  s.source = { :path => '.' }
  s.source_files = 'kd_bridge/Sources/kd_bridge/**/*.swift'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'
  s.swift_version = '5.0'
end
