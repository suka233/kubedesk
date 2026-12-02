/// Product identity used by the interface. The defaults match the macOS
/// development app. Values can be replaced at build time with `--dart-define`.
abstract final class Brand {
  static String productName = const String.fromEnvironment(
    'KD_PRODUCT_NAME',
    defaultValue: 'KubeDesk Dev',
  );
  static String applicationId = const String.fromEnvironment(
    'KD_APPLICATION_ID',
    defaultValue: 'com.usekube.kubedesk.dev',
  );
  static String version = const String.fromEnvironment(
    'KD_VERSION',
    defaultValue: '0.1.0',
  );
}
