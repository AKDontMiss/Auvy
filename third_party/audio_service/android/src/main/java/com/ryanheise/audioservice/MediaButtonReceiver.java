package com.ryanheise.audioservice;

import android.content.Context;
import android.content.Intent;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.SecureRandom;

public class MediaButtonReceiver extends androidx.media.session.MediaButtonReceiver {
    public static final String ACTION_NOTIFICATION_DELETE = "com.ryanheise.audioservice.intent.action.ACTION_NOTIFICATION_DELETE";
    static final String EXTRA_DELETE_TOKEN = "com.ryanheise.audioservice.intent.extra.DELETE_TOKEN";
    static final String DELETE_TOKEN = generateToken();

    private static String generateToken() {
        byte[] bytes = new byte[16];
        new SecureRandom().nextBytes(bytes);
        StringBuilder sb = new StringBuilder(32);
        for (byte b : bytes) {
            sb.append(String.format("%02x", b));
        }
        return sb.toString();
    }

    @Override
    public void onReceive(Context context, Intent intent) {
        if (intent == null) return;
        try {
            if (ACTION_NOTIFICATION_DELETE.equals(intent.getAction())
                    && AudioService.instance != null) {
                String token = intent.getStringExtra(EXTRA_DELETE_TOKEN);
                if (token != null && MessageDigest.isEqual(
                        token.getBytes(StandardCharsets.UTF_8),
                        DELETE_TOKEN.getBytes(StandardCharsets.UTF_8))) {
                    AudioService.instance.handleDeleteNotification();
                }
                return;
            }
            super.onReceive(context, intent);
        } catch (RuntimeException ignored) {
            // Drop malformed Parcelable extras from untrusted external broadcasts.
        }
    }
}
