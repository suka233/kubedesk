/* The service runs this dialog under the unlocked console user's credentials. */
#include <gtk/gtk.h>

static gboolean enable_approval(gpointer dialog) {
    gtk_dialog_set_response_sensitive(GTK_DIALOG(dialog), GTK_RESPONSE_ACCEPT, TRUE);
    return G_SOURCE_REMOVE;
}

int main(int argc, char **argv) {
    if (argc != 7 || !gtk_init_check(NULL, NULL)) {
        return 1;
    }
    const gboolean first_contact = g_str_equal(argv[1], "true");
    GtkWidget *dialog = gtk_message_dialog_new(
        NULL, GTK_DIALOG_MODAL, first_contact ? GTK_MESSAGE_WARNING : GTK_MESSAGE_QUESTION,
        GTK_BUTTONS_NONE, "%s",
        first_contact ? "New remote controller" : "Allow this remote connection?");
    gtk_window_set_title(GTK_WINDOW(dialog), "Remote connection request");
    gtk_window_set_keep_above(GTK_WINDOW(dialog), TRUE);
    gtk_window_set_position(GTK_WINDOW(dialog), GTK_WIN_POS_CENTER);
    gtk_message_dialog_format_secondary_text(
        GTK_MESSAGE_DIALOG(dialog),
        "Controller: %s\nDevice ID: %s\nFingerprint: %s\nVerification code: %s\n"
        "Permissions: %s\n\n%s",
        argv[2], argv[3], argv[4], argv[5], argv[6],
        first_contact ? "Verify the code with the person you expect. "
                        "Deny requests from anyone you did not invite." : "");
    gtk_dialog_add_buttons(GTK_DIALOG(dialog), "_Deny", GTK_RESPONSE_CANCEL,
                           "_Allow", GTK_RESPONSE_ACCEPT, NULL);
    gtk_dialog_set_default_response(GTK_DIALOG(dialog), GTK_RESPONSE_CANCEL);
    if (first_contact) {
        gtk_dialog_set_response_sensitive(GTK_DIALOG(dialog), GTK_RESPONSE_ACCEPT, FALSE);
        g_timeout_add(5000, enable_approval, dialog);
    }
    const gint answer = gtk_dialog_run(GTK_DIALOG(dialog));
    gtk_widget_destroy(dialog);
    return answer == GTK_RESPONSE_ACCEPT ? 0 : 1;
}
