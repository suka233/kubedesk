import '../../kd_bridge.dart';

/// Features not yet exposed through the SDK fail explicitly.
Never unsupported(String operation) =>
    throw KdError('unsupported', 'The SDK does not expose $operation');
