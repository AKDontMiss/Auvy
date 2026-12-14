package com.auvy.app;

import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertTrue;

import android.view.KeyEvent;

import com.ryanheise.audioservice.AudioService;

import org.junit.Test;

public class LiteralMediaKeysTest {
    @Test
    public void notificationAndLauncherControllersAreDirectUi() {
        assertTrue(LiteralMediaKeys.isDirectUiController("com.android.systemui", false, KeyEvent.KEYCODE_UNKNOWN));
        assertTrue(LiteralMediaKeys.isDirectUiController("bitpit.launcher", false, KeyEvent.KEYCODE_UNKNOWN));
        assertTrue(LiteralMediaKeys.isDirectUiController("com.sec.android.app.launcher", false, KeyEvent.KEYCODE_UNKNOWN));
        assertTrue(LiteralMediaKeys.isDirectUiController("com.samsung.android.app.aodservice", false, KeyEvent.KEYCODE_UNKNOWN));
        // Samsung One UI media card dispatching KEYCODE_MEDIA_PLAY through SystemUI.
        assertTrue(LiteralMediaKeys.isDirectUiController("com.android.systemui", true, KeyEvent.KEYCODE_MEDIA_PLAY));
        // audio_service's own notification Play PendingIntent.
        assertTrue(LiteralMediaKeys.isDirectUiController(null, true, AudioService.KEYCODE_BYPASS_PLAY));
        assertTrue(LiteralMediaKeys.isDirectUiController("android", true, AudioService.KEYCODE_BYPASS_PLAY));
    }

    @Test
    public void bluetoothAndGenericHardwareControllersAreNotDirectUi() {
        assertFalse(LiteralMediaKeys.isDirectUiController("com.android.bluetooth", false, KeyEvent.KEYCODE_UNKNOWN));
        assertFalse(LiteralMediaKeys.isDirectUiController("com.android.bluetooth", true, KeyEvent.KEYCODE_MEDIA_PLAY));
        assertFalse(LiteralMediaKeys.isDirectUiController("com.google.android.bluetooth", false, KeyEvent.KEYCODE_UNKNOWN));
        assertFalse(LiteralMediaKeys.isDirectUiController("android", true, KeyEvent.KEYCODE_MEDIA_PLAY));
        assertFalse(LiteralMediaKeys.isDirectUiController("android.media.session.MediaController", false, KeyEvent.KEYCODE_UNKNOWN));
        assertFalse(LiteralMediaKeys.isDirectUiController("com.android.server.telecom", false, KeyEvent.KEYCODE_UNKNOWN));
        // MediaButtonReceiver inside com.auvy.app forwarding a hardware PLAY key.
        assertFalse(LiteralMediaKeys.isDirectUiController("com.auvy.app", true, KeyEvent.KEYCODE_MEDIA_PLAY));
        assertFalse(LiteralMediaKeys.isDirectUiController(null, true, KeyEvent.KEYCODE_MEDIA_PLAY));
        assertFalse(LiteralMediaKeys.isDirectUiController("   ", false, KeyEvent.KEYCODE_UNKNOWN));
    }
}
