#pragma once
#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

G_BEGIN_DECLS

typedef struct FanqieLogin FanqieLogin;

// Owns the official-login WebKitGTK context for one app window. Create on the
// GTK main thread after the Flutter view has a messenger.
FanqieLogin *fanqie_login_new(GtkWindow *parent);
void fanqie_login_free(FanqieLogin *);

// Handles one fqapp/fanqie_account method call on the GTK main thread.
void fanqie_login_call(FanqieLogin *, FlMethodCall *);

G_END_DECLS
