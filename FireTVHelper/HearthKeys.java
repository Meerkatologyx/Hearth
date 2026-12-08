import android.os.SystemClock;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;

import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.lang.reflect.Method;

/**
 * Hearth's Fire TV key helper. Hearth copies this (as a dex) to /data/local/tmp and starts it once
 * over ADB with app_process, then streams key codes to it, one line per batch, e.g. "19 19 23".
 *
 * `input keyevent` starts a new Java runtime on every press (about 1.1 s each on the Hisense Fire TV);
 * this runs once and injects each key in a few milliseconds, the same way `input` does it
 * (InputManager.injectInputEvent as the ADB shell user, virtual keyboard, keyboard source).
 *
 * Build: see build.ps1 next to this file.
 */
public final class HearthKeys {
    public static void main(String[] args) throws Exception {
        Class<?> imClass = Class.forName("android.hardware.input.InputManager");
        Object im = imClass.getMethod("getInstance").invoke(null);
        Method inject = imClass.getMethod("injectInputEvent", InputEvent.class, int.class);

        PrintStream out = System.out;
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        out.println("HEARTH-KEYS-READY");
        out.flush();

        String line;
        while ((line = in.readLine()) != null) {
            line = line.trim();
            if (line.isEmpty()) continue;
            if (line.equals("ping")) {
                out.println("HEARTH-KEYS-PONG");
                out.flush();
                continue;
            }
            int sent = 0;
            for (String token : line.split(" ")) {
                int code;
                try {
                    code = Integer.parseInt(token);
                } catch (NumberFormatException e) {
                    continue;
                }
                long now = SystemClock.uptimeMillis();
                KeyEvent down = new KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0, 0,
                        KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD);
                KeyEvent up = new KeyEvent(now, SystemClock.uptimeMillis(), KeyEvent.ACTION_UP, code, 0, 0,
                        KeyCharacterMap.VIRTUAL_KEYBOARD, 0, 0, InputDevice.SOURCE_KEYBOARD);
                inject.invoke(im, down, 0);
                inject.invoke(im, up, 0);
                sent++;
            }
            out.println("HEARTH-KEYS-OK " + sent);
            out.flush();
        }
    }
}
