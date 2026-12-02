/// Product identity used by the interface. Android passes its build identity
/// as Dart defines. The defaults match the iOS development app.
abstract final class Brand {
  static const productName = String.fromEnvironment(
    'KD_PRODUCT_NAME',
    defaultValue: 'KubeDesk Dev',
  );
  static const applicationId = String.fromEnvironment(
    'KD_APPLICATION_ID',
    defaultValue: 'com.usekube.kubedesk.dev',
  );
  static const version = String.fromEnvironment('KD_VERSION', defaultValue: '0.1.0');
}
