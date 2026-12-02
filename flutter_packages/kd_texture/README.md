# Native video textures

The plugin registers engine textures on macOS, Windows, Android and iOS and loads the SDK
library from the application bundle. The Dart method channel only handles
initialization, OS permissions and numeric diagnostics.

macOS uses a BGRA CVPixelBuffer pool with IOSurface and Metal compatibility.
Windows uses FlutterDesktopPixelBufferTextureConfig with immutable RGBA frame
leases; the common BGRA submission ABI is converted to RGBA inside the plugin.
The Windows release callback retains each frame until the engine has finished
reading it, and asynchronous unregistration retains its texture callback owner.

The ABI supports register, synchronous frame submission, and unregister. The
Rust owner must drain frame workers before unregistering. Registration, removal,
and SDK executor polling run on the platform thread. A single engine can show
the same texture in several views without registering it again.

Use Flutter 3.44.x. macOS supports Swift Package Manager and CocoaPods. Windows
uses the plugin's CMake configuration. The desktop application embeds the Rust
library and non-system codec libraries on macOS; Windows installs kd_flutter.dll
next to the executable. Set KD_FLUTTER_DLL when using a prebuilt Windows DLL.


Android registers SurfaceTexture entries with TextureRegistry. A native window
copies BGRA submissions into RGBA surface buffers; no frame payload enters a
method channel. The plugin's Gradle task builds the requested supported Rust Android ABIs.
The minimum Android API level is 26.

iOS uses FlutterTexture and BGRA CVPixelBuffer pools with the same bounded frame
ownership as macOS. Swift Package Manager and CocoaPods are supported. The mobile
app embeds the Rust dylib in KdCore.framework. Android/iOS executor polling runs
on the platform thread.

Android screen sharing uses a MediaProjection foreground service with a visible
stop action. The service copies ImageReader frames directly into Rust, outside
Dart. A system-enabled accessibility service dispatches gestures and focused-field
text. Each projection requires fresh system consent; stopping capture invalidates
the frame stream and closes the corresponding hosted sessions.
