import android.content.pm.ApplicationInfo;
import android.content.res.AssetManager;
import android.content.res.Resources;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.media.MediaMetadata;
import android.media.session.PlaybackState;
import android.os.IBinder;
import android.os.SystemClock;
import android.util.Base64;
import android.util.DisplayMetrics;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.KeyCharacterMap;
import android.view.KeyEvent;

import java.io.BufferedReader;
import java.io.ByteArrayOutputStream;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.ArrayList;
import java.util.List;

/**
 * Hearth's Fire TV helper. Hearth copies this (as a dex) to /data/local/tmp and starts it over ADB
 * with app_process, as the ADB shell user, then talks to it one line at a time:
 *
 *   "19 19 23"            key presses (like `input keyevent`, but without starting Java each time:
 *                         about 40 ms instead of 1.1 s on the Hisense Fire TV)  -> HEARTH-KEYS-OK n
 *   "media"               what's playing, as one JSON line                       -> HEARTH-MEDIA {...}
 *   "art 600"             the playing item's artwork, JPEG base64                 -> HEARTH-ART <b64>|none
 *   "ctl play|pause|next|previous|ff|rw|stop"  or  "ctl seek <ms>"               -> HEARTH-CTL ok|none
 *   "icons 128 pkg pkg…"  app icons, PNG base64, one line each                   -> HEARTH-ICON pkg <b64>, then HEARTH-ICONS-DONE
 *
 * Media sessions are read through the media_session service (the shell user holds
 * STATUS_BAR_SERVICE, which Android 11 accepts for that). Icons are drawn from each app's APK.
 *
 * Build: see build.ps1 next to this file.
 */
public final class HearthKeys {
    private static Object inputManager;
    private static Method inject;

    public static void main(String[] args) throws Exception {
        PrintStream out = System.out;
        if (args.length > 0) {
            // One-shot mode, e.g. `app_process … HearthKeys icons 128 com.netflix.ninja`.
            handle(String.join(" ", args), out);
            out.flush();
            return;
        }
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        out.println("HEARTH-KEYS-READY");
        out.flush();
        String line;
        while ((line = in.readLine()) != null) {
            line = line.trim();
            if (line.isEmpty()) continue;
            try {
                handle(line, out);
            } catch (Throwable t) {
                out.println("HEARTH-ERROR " + oneLine(String.valueOf(t)));
                // Keep the markers coming so the caller never waits for nothing.
                String cmd = line.split(" ")[0];
                if (cmd.equals("media")) out.println("HEARTH-MEDIA {}");
                else if (cmd.equals("art")) out.println("HEARTH-ART none");
                else if (cmd.equals("ctl")) out.println("HEARTH-CTL none");
                else if (cmd.equals("icons")) out.println("HEARTH-ICONS-DONE");
                else out.println("HEARTH-KEYS-OK 0");
            }
            out.flush();
        }
    }

    private static void handle(String line, PrintStream out) throws Exception {
        String[] parts = line.split(" ");
        switch (parts[0]) {
            case "ping":
                out.println("HEARTH-KEYS-PONG");
                return;
            case "media":
                out.println("HEARTH-MEDIA " + media());
                return;
            case "art":
                out.println("HEARTH-ART " + art(parts.length > 1 ? Integer.parseInt(parts[1]) : 600));
                return;
            case "ctl":
                out.println("HEARTH-CTL " + control(parts.length > 1 ? parts[1] : "", parts.length > 2 ? parts[2] : "0"));
                return;
            case "icons": {
                int size = parts.length > 1 ? Integer.parseInt(parts[1]) : 128;
                for (int i = 2; i < parts.length; i++) {
                    String b64;
                    try {
                        b64 = icon(parts[i], size);
                    } catch (Throwable t) {
                        b64 = "none";
                    }
                    out.println("HEARTH-ICON " + parts[i] + " " + b64);
                    out.flush();
                }
                out.println("HEARTH-ICONS-DONE");
                return;
            }
            default:
                out.println("HEARTH-KEYS-OK " + keys(parts));
        }
    }

    // MARK: Keys

    private static int keys(String[] tokens) throws Exception {
        if (inject == null) {
            Class<?> imClass = Class.forName("android.hardware.input.InputManager");
            inputManager = imClass.getMethod("getInstance").invoke(null);
            inject = imClass.getMethod("injectInputEvent", InputEvent.class, int.class);
        }
        int sent = 0;
        for (String token : tokens) {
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
            inject.invoke(inputManager, down, 0);
            inject.invoke(inputManager, up, 0);
            sent++;
        }
        return sent;
    }

    // MARK: Media sessions

    private static Method method(Class<?> c, String name, int argc) {
        for (Method m : c.getMethods()) {
            if (m.getName().equals(name) && m.getParameterTypes().length == argc) return m;
        }
        return null;
    }

    /** ISessionController binders of the active sessions, most important first. */
    private static List<Object> controllers() throws Exception {
        Class<?> sm = Class.forName("android.os.ServiceManager");
        IBinder binder = (IBinder) sm.getMethod("getService", String.class).invoke(null, "media_session");
        Object manager = Class.forName("android.media.session.ISessionManager$Stub")
                .getMethod("asInterface", IBinder.class).invoke(null, binder);
        Method getSessions = method(manager.getClass(), "getSessions", 2);
        List<?> tokens = (List<?>) getSessions.invoke(manager, null, 0);
        Method asController = Class.forName("android.media.session.ISessionController$Stub")
                .getMethod("asInterface", IBinder.class);
        List<Object> result = new ArrayList<>();
        for (Object t : tokens) {
            // Android 11: the token holds the ISessionController itself; older: a raw binder.
            Object v = t;
            if (!(t instanceof IBinder)) {
                Method gb = method(t.getClass(), "getBinder", 0);
                if (gb != null) {
                    v = gb.invoke(t);
                } else {
                    Field f = t.getClass().getDeclaredField("mBinder");
                    f.setAccessible(true);
                    v = f.get(t);
                }
            }
            if (v instanceof IBinder && method(v.getClass(), "getPlaybackState", 0) == null) {
                v = asController.invoke(null, (IBinder) v);
            }
            result.add(v);
        }
        return result;
    }

    private static Object call(Object controller, String name) {
        try {
            Method m = method(controller.getClass(), name, 0);
            return m == null ? null : m.invoke(controller);
        } catch (Throwable t) {
            return null;
        }
    }

    /** The session to show: the first one that is playing, else the first paused/buffering one. */
    private static Object current(List<Object> cs) {
        Object paused = null;
        for (Object c : cs) {
            PlaybackState s = (PlaybackState) call(c, "getPlaybackState");
            if (s == null) continue;
            int st = s.getState();
            if (st == PlaybackState.STATE_PLAYING || st == PlaybackState.STATE_BUFFERING
                    || st == PlaybackState.STATE_FAST_FORWARDING || st == PlaybackState.STATE_REWINDING) return c;
            if (paused == null && st == PlaybackState.STATE_PAUSED) {
                MediaMetadata md = (MediaMetadata) call(c, "getMetadata");
                if (md != null && title(md) != null) paused = c;
            }
        }
        return paused;
    }

    private static String title(MediaMetadata md) {
        String[] keys = {MediaMetadata.METADATA_KEY_DISPLAY_TITLE, MediaMetadata.METADATA_KEY_TITLE};
        for (String k : keys) {
            CharSequence v = md.getText(k);
            if (v != null && v.length() > 0) return v.toString();
        }
        return md.getDescription() != null && md.getDescription().getTitle() != null
                ? md.getDescription().getTitle().toString() : null;
    }

    private static String text(MediaMetadata md, String... keys) {
        for (String k : keys) {
            CharSequence v = md.getText(k);
            if (v != null && v.length() > 0) return v.toString();
        }
        return null;
    }

    private static String media() throws Exception {
        List<Object> cs = controllers();
        Object c = current(cs);
        long now = SystemClock.elapsedRealtime();
        if (c == null) return "{\"now\":" + now + "}";
        PlaybackState s = (PlaybackState) call(c, "getPlaybackState");
        MediaMetadata md = (MediaMetadata) call(c, "getMetadata");
        StringBuilder j = new StringBuilder("{");
        j.append("\"now\":").append(now);
        j.append(",\"package\":").append(q((String) call(c, "getPackageName")));
        if (s != null) {
            j.append(",\"state\":").append(s.getState());
            j.append(",\"position\":").append(s.getPosition());
            j.append(",\"updated\":").append(s.getLastPositionUpdateTime());
            j.append(",\"speed\":").append(s.getPlaybackSpeed());
            j.append(",\"actions\":").append(s.getActions());
        }
        if (md != null) {
            j.append(",\"title\":").append(q(title(md)));
            String artist = text(md, MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, MediaMetadata.METADATA_KEY_ARTIST,
                    MediaMetadata.METADATA_KEY_ALBUM_ARTIST, MediaMetadata.METADATA_KEY_AUTHOR);
            if (artist == null && md.getDescription() != null && md.getDescription().getSubtitle() != null) {
                artist = md.getDescription().getSubtitle().toString();
            }
            j.append(",\"artist\":").append(q(artist));
            j.append(",\"album\":").append(q(text(md, MediaMetadata.METADATA_KEY_ALBUM)));
            j.append(",\"duration\":").append(md.getLong(MediaMetadata.METADATA_KEY_DURATION));
            j.append(",\"artUri\":").append(q(text(md, MediaMetadata.METADATA_KEY_DISPLAY_ICON_URI,
                    MediaMetadata.METADATA_KEY_ART_URI, MediaMetadata.METADATA_KEY_ALBUM_ART_URI)));
            j.append(",\"hasArt\":").append(artBitmap(md) != null);
        }
        return j.append("}").toString();
    }

    private static Bitmap artBitmap(MediaMetadata md) {
        String[] keys = {MediaMetadata.METADATA_KEY_ART, MediaMetadata.METADATA_KEY_ALBUM_ART,
                MediaMetadata.METADATA_KEY_DISPLAY_ICON};
        for (String k : keys) {
            Bitmap b = md.getBitmap(k);
            if (b != null) return b;
        }
        if (md.getDescription() != null && md.getDescription().getIconBitmap() != null) {
            return md.getDescription().getIconBitmap();
        }
        return null;
    }

    private static String art(int max) throws Exception {
        Object c = current(controllers());
        if (c == null) return "none";
        MediaMetadata md = (MediaMetadata) call(c, "getMetadata");
        Bitmap b = md == null ? null : artBitmap(md);
        if (b == null) return "none";
        int w = b.getWidth(), h = b.getHeight();
        float scale = Math.min(1f, (float) max / Math.max(w, h));
        if (scale < 1f) b = Bitmap.createScaledBitmap(b, Math.max(1, (int) (w * scale)), Math.max(1, (int) (h * scale)), true);
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        b.compress(Bitmap.CompressFormat.JPEG, 85, bytes);
        return Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP);
    }

    private static String control(String action, String arg) throws Exception {
        Object c = current(controllers());
        if (c == null) return "none";
        String pkg = "com.android.shell";
        String name;
        switch (action) {
            case "play": name = "play"; break;
            case "pause": name = "pause"; break;
            case "next": name = "next"; break;
            case "previous": name = "previous"; break;
            case "ff": name = "fastForward"; break;
            case "rw": name = "rewind"; break;
            case "stop": name = "stop"; break;
            case "seek": {
                Method m = method(c.getClass(), "seekTo", 2);
                if (m == null) return "none";
                m.invoke(c, pkg, Long.parseLong(arg));
                return "ok";
            }
            default: return "none";
        }
        Method m = method(c.getClass(), name, 1);
        if (m == null) return "none";
        m.invoke(c, pkg);
        return "ok";
    }

    // MARK: App icons

    private static Object packageManager;
    private static Method getAppInfo;

    private static String icon(String pkg, int size) throws Exception {
        if (packageManager == null) {
            packageManager = Class.forName("android.app.ActivityThread").getMethod("getPackageManager").invoke(null);
            getAppInfo = method(packageManager.getClass(), "getApplicationInfo", 3);
        }
        ApplicationInfo ai = (ApplicationInfo) getAppInfo.invoke(packageManager, pkg, 0, 0);
        if (ai == null) return "none";
        Constructor<AssetManager> ctor = AssetManager.class.getDeclaredConstructor();
        ctor.setAccessible(true);
        AssetManager assets = ctor.newInstance();
        Method addPath = AssetManager.class.getDeclaredMethod("addAssetPath", String.class);
        addPath.setAccessible(true);
        addPath.invoke(assets, ai.sourceDir);
        if (ai.splitSourceDirs != null) for (String s : ai.splitSourceDirs) addPath.invoke(assets, s);
        Resources system = Resources.getSystem();
        Resources res = new Resources(assets, system.getDisplayMetrics(), system.getConfiguration());
        int id = ai.icon != 0 ? ai.icon : ai.banner;
        if (id == 0) return "none";
        Drawable d = res.getDrawableForDensity(id, DisplayMetrics.DENSITY_XXXHIGH, null);
        if (d == null) return "none";
        Bitmap b = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888);
        Canvas canvas = new Canvas(b);
        d.setBounds(0, 0, size, size);
        d.draw(canvas);
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        b.compress(Bitmap.CompressFormat.PNG, 100, bytes);
        return Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP);
    }

    // MARK: JSON

    private static String oneLine(String s) {
        return s.replace('\n', ' ').replace('\r', ' ');
    }

    private static String q(String s) {
        if (s == null) return "null";
        StringBuilder b = new StringBuilder("\"");
        for (char ch : s.toCharArray()) {
            switch (ch) {
                case '"': b.append("\\\""); break;
                case '\\': b.append("\\\\"); break;
                case '\n': b.append("\\n"); break;
                case '\r': b.append("\\r"); break;
                case '\t': b.append("\\t"); break;
                default:
                    if (ch < 0x20) b.append(String.format("\\u%04x", (int) ch));
                    else b.append(ch);
            }
        }
        return b.append('"').toString();
    }
}
