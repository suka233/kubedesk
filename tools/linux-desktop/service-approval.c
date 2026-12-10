/* The service runs this dialog under the unlocked console user's credentials.
 * Arguments: first-contact flag, controller name, device ID, fingerprint,
 * verification code, comma-separated permission keys. */
#include <gtk/gtk.h>
#include <string.h>

typedef struct {
    const char *key;
    const char *en;
    const char *zh;
} Label;

static const Label permissions[] = {
    {"view", "View screen", "查看屏幕"},
    {"input", "Control keyboard and mouse", "控制键盘和鼠标"},
    {"clipboard", "Clipboard", "剪贴板"},
    {"file", "File transfer", "文件传输"},
    {"terminal", "Terminal", "终端"},
    {"tunnel", "Port forwarding", "端口转发"},
    {"chat", "Chat", "聊天"},
    {"audio", "Sound", "声音"},
    {"agent", "AI agent", "AI 助手"},
    {"restart", "Restart this computer", "重启这台电脑"},
    {"privacy", "Privacy screen", "隐私屏"},
    {"voice", "Voice call", "语音通话"},
    {"camera", "Camera", "摄像头"},
    {"annotation", "Screen annotation", "屏幕标注"},
};

static gboolean chinese;

static const char *text(const char *en, const char *zh) {
    return chinese ? zh : en;
}

static char *permission_labels(const char *keys) {
    GString *out = g_string_new(NULL);
    gchar **parts = g_strsplit(keys, ",", -1);
    for (gchar **part = parts; *part != NULL; part++) {
        if (**part == '\0') {
            continue;
        }
        const char *label = *part;
        for (gsize i = 0; i < G_N_ELEMENTS(permissions); i++) {
            if (strcmp(*part, permissions[i].key) == 0) {
                label = text(permissions[i].en, permissions[i].zh);
                break;
            }
        }
        if (out->len > 0) {
            g_string_append(out, text(", ", "、"));
        }
        g_string_append(out, label);
    }
    g_strfreev(parts);
    return g_string_free(out, FALSE);
}

/* Asks the screen savers of GNOME, KDE and deepin whether the session is
 * locked. Some desktops do not report the lock to logind. */
static gboolean screen_saver_active(GDBusConnection *bus, const char *name, const char *path) {
    GVariant *reply = g_dbus_connection_call_sync(bus, name, path, name, "GetActive", NULL,
                                                  G_VARIANT_TYPE("(b)"), G_DBUS_CALL_FLAGS_NONE,
                                                  1000, NULL, NULL);
    gboolean active = FALSE;
    if (reply != NULL) {
        g_variant_get(reply, "(b)", &active);
        g_variant_unref(reply);
    }
    return active;
}

static gboolean session_locked(void) {
    GDBusConnection *bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (bus == NULL) {
        return FALSE;
    }
    gboolean locked =
        screen_saver_active(bus, "org.freedesktop.ScreenSaver", "/org/freedesktop/ScreenSaver") ||
        screen_saver_active(bus, "org.gnome.ScreenSaver", "/org/gnome/ScreenSaver");
    if (!locked) {
        GVariant *reply = g_dbus_connection_call_sync(
            bus, "org.deepin.dde.SessionManager1", "/org/deepin/dde/SessionManager1",
            "org.freedesktop.DBus.Properties", "Get",
            g_variant_new("(ss)", "org.deepin.dde.SessionManager1", "Locked"),
            G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL, NULL);
        if (reply != NULL) {
            GVariant *value = NULL;
            g_variant_get(reply, "(v)", &value);
            locked = g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN) &&
                     g_variant_get_boolean(value);
            g_variant_unref(value);
            g_variant_unref(reply);
        }
    }
    g_object_unref(bus);
    return locked;
}

static gboolean enable_approval(gpointer dialog) {
    gtk_dialog_set_response_sensitive(GTK_DIALOG(dialog), GTK_RESPONSE_ACCEPT, TRUE);
    return G_SOURCE_REMOVE;
}

int main(int argc, char **argv) {
    if (argc != 7 || !gtk_init_check(NULL, NULL)) {
        return 1;
    }
    /* Nobody can answer behind a lock screen; deny at once instead of waiting. */
    if (session_locked()) {
        return 1;
    }
    const char *lang = g_getenv("LANG");
    chinese = lang != NULL && g_str_has_prefix(lang, "zh");
    const gboolean first_contact = g_str_equal(argv[1], "true");
    GtkWidget *dialog = gtk_message_dialog_new(
        NULL, GTK_DIALOG_MODAL, first_contact ? GTK_MESSAGE_WARNING : GTK_MESSAGE_QUESTION,
        GTK_BUTTONS_NONE, "%s",
        first_contact ? text("New remote controller", "新的远程控制端")
                      : text("Allow this remote connection?", "允许这次远程连接吗？"));
    gtk_window_set_title(GTK_WINDOW(dialog), text("Remote connection request", "远程连接请求"));
    gtk_window_set_keep_above(GTK_WINDOW(dialog), TRUE);
    gtk_window_set_position(GTK_WINDOW(dialog), GTK_WIN_POS_CENTER);
    char *labels = permission_labels(argv[6]);
    gtk_message_dialog_format_secondary_text(
        GTK_MESSAGE_DIALOG(dialog), "%s%s\n%s%s\n%s%s\n%s%s\n%s%s\n\n%s",
        text("Controller: ", "控制端："), argv[2],
        text("Device ID: ", "设备 ID："), argv[3],
        text("Fingerprint: ", "指纹："), argv[4],
        text("Verification code: ", "验证码："), argv[5],
        text("Permissions: ", "权限："), labels,
        first_contact ? text("Verify the code with the person you expect. "
                             "Deny requests from anyone you did not invite.",
                             "请和你要连接的人核对验证码。不认识的人发来的请求请拒绝。")
                      : "");
    g_free(labels);
    gtk_dialog_add_buttons(GTK_DIALOG(dialog), text("_Deny", "拒绝(_D)"), GTK_RESPONSE_CANCEL,
                           text("_Allow", "允许(_A)"), GTK_RESPONSE_ACCEPT, NULL);
    gtk_dialog_set_default_response(GTK_DIALOG(dialog), GTK_RESPONSE_CANCEL);
    if (first_contact) {
        gtk_dialog_set_response_sensitive(GTK_DIALOG(dialog), GTK_RESPONSE_ACCEPT, FALSE);
        g_timeout_add(5000, enable_approval, dialog);
    }
    const gint answer = gtk_dialog_run(GTK_DIALOG(dialog));
    gtk_widget_destroy(dialog);
    return answer == GTK_RESPONSE_ACCEPT ? 0 : 1;
}
