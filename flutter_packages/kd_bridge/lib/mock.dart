/// Mock implementation of the client API: every feature works without a
/// backend. See [MockKubeDeskClient] for the debug controls.
library;

export 'src/mock/mock_account.dart' show MockAccountService, MockAccounts;
export 'src/mock/mock_annotation.dart' show MockSharedAnnotations;
export 'src/mock/mock_client.dart' show MockIncomingRequest, MockKubeDeskClient;
export 'src/mock/mock_collaboration.dart' show MockHostCollaboration, MockSessionCollaboration;
export 'src/mock/mock_demo.dart' show MockDemo;
export 'src/mock/mock_demo_desktop.dart' show DemoLayout;
export 'src/mock/mock_files.dart' show MockFileSystem, MockFileTransfer, MockFlatItem, MockFsFlavor;
export 'src/mock/mock_group_chat.dart' show MockGroupChat;
export 'src/mock/mock_kvm.dart' show MockKvm;
export 'src/mock/mock_maintenance.dart'
    show MockDesktopMaintenance, MockLinuxServiceMaintenance, MockManualUpdateMaintenance;
export 'src/mock/mock_options.dart'
    show MockAppViewOptions, MockElevationOutcome, MockInstallOutcome, MockOptions;
export 'src/mock/mock_qr.dart' show MockQr;
export 'src/mock/mock_second_screen.dart' show MockSecondScreen;
export 'src/mock/mock_session.dart' show MockRemoteSession;
export 'src/mock/mock_social.dart' show MockChat, MockClipboardSync;
export 'src/mock/mock_tunnel.dart' show MockPortForward;
export 'src/mock/mock_virtual_display_driver.dart' show MockVirtualDisplayDriver;
export 'src/mock/mock_voice.dart' show MockVoice, MockVoiceSession;
