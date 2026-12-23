import 'agent_scenes.dart';
import 'cast_scenes.dart';
import 'collaboration_scenes.dart';
import 'hero_scenes.dart';
import 'kvm_scenes.dart';
import 'match_window_scenes.dart';
import 'platform_scenes.dart';
import 'remote_app_scenes.dart';
import 'remote_desktop_scenes.dart';
import 'scam_scenes.dart';
import 'second_screen_scenes.dart';
import 'system_rdp_scenes.dart';
import 'virtual_display_scenes.dart';
import 'window_bar_scenes.dart';

void main() {
  registerHeroScenes();
  registerPlatformScenes();
  registerScamScenes();
  registerRemoteDesktopScenes();
  registerCollaborationScenes();
  registerVirtualDisplayScenes();
  registerMatchWindowScenes();
  registerRemoteAppScenes();
  registerAgentScenes();
  registerKvmScenes();
  registerSecondScreenScenes();
  registerCastScenes();
  registerWindowBarScenes();
  registerSystemRdpScenes();
}
