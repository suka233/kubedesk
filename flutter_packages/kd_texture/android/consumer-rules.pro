# Native callbacks are looked up by name from the texture and input bridges.
-keepclassmembers class com.usekube.kubedesk.texture.KdTexturePlugin {
    public long registerTexture();
    public void unregisterTexture(long);
    public java.lang.String[] hardwareDecoders(java.lang.String, int, int);
    public android.view.Surface newVideoSurface(long);
}
-keepclassmembers class com.usekube.kubedesk.texture.InputService {
    public static boolean inject(int, double, double, java.lang.String);
}

# The system certificate verifier is also reached through JNI.
-keep,includedescriptorclasses class org.rustls.platformverifier.** { *; }
-keep class com.usekube.kubedesk.texture.VoiceAudio { *; }
