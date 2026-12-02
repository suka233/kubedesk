package com.usekube.kubedesk.texture;

import android.Manifest;
import android.content.Context;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.AudioTrack;
import android.media.MediaRecorder;
import android.media.audiofx.AcousticEchoCanceler;
import android.util.Log;

/** Duplex voice devices owned by one native call worker. */
public final class VoiceAudio {
    private static final int RATE = 48000;
    private static final int ENCODING = AudioFormat.ENCODING_PCM_16BIT;
    private static final int BUFFER_BYTES = 3 * 960 * Short.BYTES;
    private final AudioManager manager;
    private final int previousMode;
    private AudioRecord recorder;
    private AudioTrack player;
    private AcousticEchoCanceler echo;

    private VoiceAudio(AudioManager manager) {
        this.manager = manager;
        previousMode = manager.getMode();
    }

    public static boolean hasPermission(Context context) {
        return context.checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                == PackageManager.PERMISSION_GRANTED;
    }

    public static VoiceAudio open(Context context) {
        if (!hasPermission(context)) return null;
        AudioManager manager = (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
        if (manager == null) return null;
        VoiceAudio audio = new VoiceAudio(manager);
        try {
            manager.setMode(AudioManager.MODE_IN_COMMUNICATION);
            audio.recorder = new AudioRecord.Builder()
                    .setAudioSource(MediaRecorder.AudioSource.VOICE_COMMUNICATION)
                    .setAudioFormat(format(AudioFormat.CHANNEL_IN_MONO))
                    .setBufferSizeInBytes(Math.max(BUFFER_BYTES,
                            AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, ENCODING)))
                    .build();
            audio.player = new AudioTrack.Builder()
                    .setAudioAttributes(new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build())
                    .setAudioFormat(format(AudioFormat.CHANNEL_OUT_MONO))
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setBufferSizeInBytes(Math.max(BUFFER_BYTES,
                            AudioTrack.getMinBufferSize(RATE, AudioFormat.CHANNEL_OUT_MONO, ENCODING)))
                    .build();
            audio.enableEchoCancellation();
            audio.player.play();
            audio.recorder.startRecording();
            return audio;
        } catch (RuntimeException error) {
            Log.w("VoiceAudio", "Cannot start communication audio", error);
            audio.close();
            return null;
        }
    }

    private static AudioFormat format(int channels) {
        return new AudioFormat.Builder()
                .setSampleRate(RATE)
                .setEncoding(ENCODING)
                .setChannelMask(channels)
                .build();
    }

    private void enableEchoCancellation() {
        if (!AcousticEchoCanceler.isAvailable()) return;
        try {
            echo = AcousticEchoCanceler.create(recorder.getAudioSessionId());
            if (echo != null && !echo.getEnabled()) echo.setEnabled(true);
        } catch (RuntimeException error) {
            Log.d("VoiceAudio", "Using the device's communication audio effects", error);
        }
    }

    public int read(short[] samples, int offset, int count) {
        return recorder.read(samples, offset, count, AudioRecord.READ_NON_BLOCKING);
    }

    public int write(short[] samples) {
        return player.write(samples, 0, samples.length, AudioTrack.WRITE_NON_BLOCKING);
    }

    public void close() {
        if (recorder != null) recorder.release();
        if (echo != null) echo.release();
        if (player != null) player.release();
        if (manager.getMode() == AudioManager.MODE_IN_COMMUNICATION) {
            manager.setMode(previousMode);
        }
    }
}
