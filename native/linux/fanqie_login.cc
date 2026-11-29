// Official Fanqie login for Linux.
//
// The Windows/macOS builds embed their platform WebView; Linux has no such
// Flutter plugin, so this file opens a small WebKitGTK window in the app's own
// data directory. The user completes the official login and verification
// there; the app only reads the resulting fanqienovel.com cookies. No account
// password, captcha answer, or page content crosses the channel.
//
// Cookie storage is a dedicated WebKit data manager under
// `$XDG_DATA_HOME/fqapp/fanqie-web`, so the login survives restarts without
// sharing a profile with the user's browser or other WebKit apps.
#include "fanqie_login.h"

#include <webkit2/webkit2.h>

#include <cstring>
#include <memory>
#include <string>

namespace {

// Direct official login page (matches Android/iOS/macOS/Windows). Media is
// disabled on the WebView below because the page's decorative background
// <video> crashes WebKitWebProcess on Linux systems without GStreamer's
// autoaudiosink plugin.
constexpr const char *kLoginUrl = "https://fanqienovel.com/main/writer/login";
constexpr const char *kCookieOrigin = "https://fanqienovel.com/";
constexpr size_t kMaxCookieBytes = 12 * 1024;

struct CookieTask {
  struct FanqieLogin *login;
  std::shared_ptr<bool> alive;
  FlMethodCall *call;  // owned reference for headless session(), null for window reads
  bool fromWindow;
};

struct ClearTask {
  std::shared_ptr<bool> alive;
  FlMethodCall *call;  // owned reference
};

std::string dataPath() {
  const char *base = g_get_user_data_dir();
  std::string path =
      std::string(base ? base : ".") + "/fqapp/fanqie-web";
  g_mkdir_with_parents(path.c_str(), 0700);
  return path;
}

std::string cachePath() {
  const char *base = g_get_user_cache_dir();
  std::string path =
      std::string(base ? base : ".") + "/fqapp/fanqie-web";
  g_mkdir_with_parents(path.c_str(), 0700);
  return path;
}

bool allowedHost(const char *host) {
  if (!host || !*host)
    return false;
  static const char *kHosts[] = {
      "fanqienovel.com", "snssdk.com", "bytedance.com", "zijieapi.com",
  };
  for (const char *allowed : kHosts) {
    if (g_ascii_strcasecmp(host, allowed) == 0)
      return true;
    const size_t suffix = std::strlen(allowed);
    const size_t length = std::strlen(host);
    if (length > suffix && host[length - suffix - 1] == '.' &&
        g_ascii_strcasecmp(host + length - suffix, allowed) == 0)
      return true;
  }
  return false;
}

bool allowedUri(const char *uri) {
  if (!uri || !*uri)
    return false;
  g_autoptr(GUri) parsed = g_uri_parse(uri, G_URI_FLAGS_NONE, nullptr);
  if (!parsed)
    return false;
  const char *scheme = g_uri_get_scheme(parsed);
  const char *userinfo = g_uri_get_userinfo(parsed);
  if (!scheme || g_ascii_strcasecmp(scheme, "https") != 0)
    return false;
  if (userinfo && *userinfo)
    return false;
  return allowedHost(g_uri_get_host(parsed));
}

}  // namespace

struct FanqieLogin {
  GtkWindow *parent = nullptr;
  GtkWindow *dialog = nullptr;
  WebKitWebView *webview = nullptr;
  GtkWidget *hint = nullptr;
  GtkWidget *readButton = nullptr;

  WebKitWebsiteDataManager *data = nullptr;
  WebKitWebContext *context = nullptr;
  WebKitCookieManager *cookies = nullptr;

  FlMethodCall *pending = nullptr;  // owned reference for the open login window
  bool reading = false;
  std::shared_ptr<bool> alive = std::make_shared<bool>(true);
  GCancellable *cancellable = g_cancellable_new();

  bool ensureContext() {
    if (context)
      return true;
    const std::string dataDir = dataPath();
    const std::string cacheDir = cachePath();
    data = webkit_website_data_manager_new(
        "base-data-directory", dataDir.c_str(), "base-cache-directory",
        cacheDir.c_str(), nullptr);
    if (!data)
      return false;
    cookies = webkit_website_data_manager_get_cookie_manager(data);
    if (cookies) {
      g_object_ref(cookies);
      webkit_cookie_manager_set_accept_policy(
          cookies, WEBKIT_COOKIE_POLICY_ACCEPT_NO_THIRD_PARTY);
      const std::string jar = dataDir + "/cookies.sqlite";
      webkit_cookie_manager_set_persistent_storage(
          cookies, jar.c_str(), WEBKIT_COOKIE_PERSISTENT_STORAGE_SQLITE);
    }
    G_GNUC_BEGIN_IGNORE_DEPRECATIONS
    context = webkit_web_context_new_with_website_data_manager(data);
    G_GNUC_END_IGNORE_DEPRECATIONS
    return context != nullptr;
  }

  void setHint(const char *text) {
    if (hint)
      gtk_label_set_text(GTK_LABEL(hint), text);
  }

  void respondPending(FlValue *value) {
    if (!pending)
      return;
    fl_method_call_respond_success(pending, value, nullptr);
    g_object_unref(pending);
    pending = nullptr;
  }

  void closeDialog() {
    if (!dialog)
      return;
    GtkWidget *window = GTK_WIDGET(dialog);
    dialog = nullptr;
    webview = nullptr;
    hint = nullptr;
    readButton = nullptr;
    reading = false;
    gtk_widget_destroy(window);
  }

  void readWindowCookies() {
    if (!dialog || !pending || reading || !cookies)
      return;
    reading = true;
    if (readButton)
      gtk_widget_set_sensitive(readButton, FALSE);
    setHint("正在读取登录态…");
    // Keep `pending` on `this` so an early click before login finishes does
    // not resolve the Dart call; the user can finish logging in and retry.
    auto *task = new CookieTask{this, alive, nullptr, true};
    webkit_cookie_manager_get_cookies(cookies, kCookieOrigin, cancellable,
                                      onCookies, task);
  }

  static void onCookies(GObject *source, GAsyncResult *result,
                        gpointer user_data) {
    auto *task = static_cast<CookieTask *>(user_data);
    if (!*task->alive) {
      if (task->call)
        g_object_unref(task->call);
      delete task;
      return;
    }
    auto *self = task->login;
    GError *error = nullptr;
    GList *list = webkit_cookie_manager_get_cookies_finish(
        WEBKIT_COOKIE_MANAGER(source), result, &error);
    std::string header;
    bool hasSession = false;
    for (GList *item = list; item; item = item->next) {
      auto *cookie = static_cast<SoupCookie *>(item->data);
      const char *name = soup_cookie_get_name(cookie);
      const char *value = soup_cookie_get_value(cookie);
      if (!name || !value)
        continue;
      if (!header.empty())
        header += "; ";
      header += name;
      header += "=";
      header += value;
      if (!*value)
        continue;
      if (!std::strcmp(name, "sessionid") ||
          !std::strcmp(name, "sessionid_ss") || !std::strcmp(name, "sid_tt"))
        hasSession = true;
    }
    g_list_free_full(list, reinterpret_cast<GDestroyNotify>(soup_cookie_free));
    if (error)
      g_error_free(error);

    const bool oversize = hasSession && header.size() > kMaxCookieBytes;
    const bool valid = hasSession && !oversize;
    if (task->fromWindow) {
      self->reading = false;
      // If the window closed/cancelled while the read was in flight, onDestroy
      // or onCancel already answered null to `pending`.
      if (!self->dialog) {
        delete task;
        return;
      }
      if (valid) {
        g_autoptr(FlValue) value = fl_value_new_string(header.c_str());
        self->respondPending(value);
        self->closeDialog();
      } else {
        if (self->readButton)
          gtk_widget_set_sensitive(self->readButton, TRUE);
        self->setHint(oversize
                          ? "登录数据过大，请清除会话后重试。"
                          : "尚未取得有效登录态，请先完成官方登录和验证。");
      }
    } else if (task->call) {
      g_autoptr(FlValue) value =
          valid ? fl_value_new_string(header.c_str()) : nullptr;
      fl_method_call_respond_success(task->call, value, nullptr);
      g_object_unref(task->call);
    }
    delete task;
  }

  void show(FlMethodCall *call) {
    if (dialog || pending) {
      fl_method_call_respond_error(call, "LOGIN_BUSY", "登录窗口正在处理", nullptr,
                                   nullptr);
      return;
    }
    if (!ensureContext()) {
      fl_method_call_respond_error(call, "NO_WEBKIT", "无法初始化官方登录窗口",
                                   nullptr, nullptr);
      return;
    }
    pending = FL_METHOD_CALL(g_object_ref(call));

    dialog = GTK_WINDOW(gtk_window_new(GTK_WINDOW_TOPLEVEL));
    gtk_window_set_title(dialog, "番茄官方登录 · 只读导入");
    gtk_window_set_default_size(dialog, 1080, 740);
    gtk_window_set_position(dialog, GTK_WIN_POS_CENTER_ON_PARENT);
    gtk_window_set_transient_for(dialog, parent);
    gtk_window_set_modal(dialog, TRUE);
    gtk_window_set_destroy_with_parent(dialog, TRUE);
    g_signal_connect(dialog, "destroy", G_CALLBACK(onDestroy), this);

    auto *box = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0);
    gtk_container_add(GTK_CONTAINER(dialog), box);

    auto *bar = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 8);
    gtk_container_set_border_width(GTK_CONTAINER(bar), 8);
    auto *cancel = gtk_button_new_with_label("取消");
    auto *title = gtk_label_new("番茄官方登录");
    gtk_label_set_xalign(GTK_LABEL(title), 0.5f);
    gtk_widget_set_hexpand(title, TRUE);
    readButton = gtk_button_new_with_label("读取书架");
    gtk_box_pack_start(GTK_BOX(bar), cancel, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(bar), title, TRUE, TRUE, 0);
    gtk_box_pack_start(GTK_BOX(bar), readButton, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(box), bar, FALSE, FALSE, 0);
    g_signal_connect(cancel, "clicked", G_CALLBACK(onCancel), this);
    g_signal_connect(readButton, "clicked", G_CALLBACK(onRead), this);

    hint = gtk_label_new(
        "请在番茄官方页面完成登录和验证（支持手机号验证码或扫码），再点击“读取书架”。登录状态保存在本应用内。");
    gtk_label_set_xalign(GTK_LABEL(hint), 0.0f);
    gtk_label_set_line_wrap(GTK_LABEL(hint), TRUE);
    gtk_widget_set_margin_start(hint, 12);
    gtk_widget_set_margin_end(hint, 12);
    gtk_widget_set_margin_top(hint, 4);
    gtk_widget_set_margin_bottom(hint, 8);
    gtk_box_pack_start(GTK_BOX(box), hint, FALSE, FALSE, 0);

    webview = WEBKIT_WEB_VIEW(webkit_web_view_new_with_context(context));
    auto *settings = webkit_web_view_get_settings(webview);
    webkit_settings_set_enable_javascript(settings, TRUE);
    webkit_settings_set_enable_media(settings, FALSE);
    webkit_settings_set_enable_html5_local_storage(settings, TRUE);
    webkit_settings_set_enable_html5_database(settings, TRUE);
    webkit_settings_set_javascript_can_open_windows_automatically(settings,
                                                                  FALSE);
    webkit_settings_set_enable_developer_extras(settings, FALSE);
    webkit_settings_set_user_agent(
        settings,
        "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36");
    g_signal_connect(webview, "decide-policy", G_CALLBACK(onDecidePolicy),
                     this);
    g_signal_connect(webview, "create", G_CALLBACK(onCreate), this);
    g_signal_connect(webview, "web-process-terminated",
                     G_CALLBACK(onWebProcessTerminated), this);

    // WebKitWebView owns its own scrolling. Wrapping it in a
    // GtkScrolledWindow leaves the viewport unallocated and renders a blank
    // page on WebKitGTK 4.1, so pack it directly and let it expand.
    gtk_widget_set_hexpand(GTK_WIDGET(webview), TRUE);
    gtk_widget_set_vexpand(GTK_WIDGET(webview), TRUE);
    gtk_box_pack_start(GTK_BOX(box), GTK_WIDGET(webview), TRUE, TRUE, 0);

    gtk_widget_show_all(GTK_WIDGET(dialog));
    webkit_web_view_load_uri(webview, kLoginUrl);
  }

  void readSession(FlMethodCall *call) {
    if (!ensureContext() || !cookies) {
      fl_method_call_respond_success(call, nullptr, nullptr);
      return;
    }
    auto *task =
        new CookieTask{this, alive, FL_METHOD_CALL(g_object_ref(call)), false};
    webkit_cookie_manager_get_cookies(cookies, kCookieOrigin, cancellable,
                                      onCookies, task);
  }

  void clearSession(FlMethodCall *call) {
    respondPending(nullptr);
    closeDialog();
    if (!ensureContext() || !data) {
      fl_method_call_respond_success(call, nullptr, nullptr);
      return;
    }
    auto *task = new ClearTask{alive, FL_METHOD_CALL(g_object_ref(call))};
    webkit_website_data_manager_clear(data, WEBKIT_WEBSITE_DATA_ALL, 0,
                                      cancellable, onCleared, task);
  }

  static void onCleared(GObject *source, GAsyncResult *result,
                        gpointer user_data) {
    auto *task = static_cast<ClearTask *>(user_data);
    GError *error = nullptr;
    webkit_website_data_manager_clear_finish(
        WEBKIT_WEBSITE_DATA_MANAGER(source), result, &error);
    if (error)
      g_error_free(error);
    if (*task->alive && task->call) {
      fl_method_call_respond_success(task->call, nullptr, nullptr);
    }
    if (task->call)
      g_object_unref(task->call);
    delete task;
  }

  static void onWebProcessTerminated(WebKitWebView *,
                                     WebKitWebProcessTerminationReason,
                                     gpointer data) {
    static_cast<FanqieLogin *>(data)->setHint(
        "官方登录页面渲染进程中断，请取消后重试。");
  }

  static void onCancel(GtkWidget *, gpointer data) {
    auto *self = static_cast<FanqieLogin *>(data);
    self->respondPending(nullptr);
    self->closeDialog();
  }

  static void onRead(GtkWidget *, gpointer data) {
    static_cast<FanqieLogin *>(data)->readWindowCookies();
  }

  static void onDestroy(GtkWidget *, gpointer data) {
    auto *self = static_cast<FanqieLogin *>(data);
    self->dialog = nullptr;
    self->webview = nullptr;
    self->hint = nullptr;
    self->readButton = nullptr;
    self->reading = false;
    self->respondPending(nullptr);
  }

  static gboolean onDecidePolicy(WebKitWebView *, WebKitPolicyDecision *decision,
                                 WebKitPolicyDecisionType type, gpointer data) {
    if (type != WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION &&
        type != WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION)
      return FALSE;
    auto *navigation = webkit_navigation_policy_decision_get_navigation_action(
        WEBKIT_NAVIGATION_POLICY_DECISION(decision));
    auto *request =
        navigation ? webkit_navigation_action_get_request(navigation) : nullptr;
    const char *uri = request ? webkit_uri_request_get_uri(request) : nullptr;
    if (allowedUri(uri)) {
      webkit_policy_decision_use(decision);
    } else {
      webkit_policy_decision_ignore(decision);
      static_cast<FanqieLogin *>(data)->setHint("已阻止离开官方登录域名。");
    }
    return TRUE;
  }

  static GtkWidget *onCreate(WebKitWebView *, WebKitNavigationAction *,
                             gpointer) {
    return nullptr;
  }
};

FanqieLogin *fanqie_login_new(GtkWindow *parent) {
  auto *login = new FanqieLogin();
  login->parent = parent;
  return login;
}

void fanqie_login_free(FanqieLogin *login) {
  if (!login)
    return;
  *login->alive = false;
  g_cancellable_cancel(login->cancellable);
  login->respondPending(nullptr);
  login->closeDialog();
  if (login->cookies)
    g_object_unref(login->cookies);
  if (login->context)
    g_object_unref(login->context);
  if (login->data)
    g_object_unref(login->data);
  g_object_unref(login->cancellable);
  delete login;
}

void fanqie_login_call(FanqieLogin *login, FlMethodCall *call) {
  if (!login || !call)
    return;
  const char *method = fl_method_call_get_name(call);
  if (!std::strcmp(method, "login")) {
    login->show(call);
  } else if (!std::strcmp(method, "session")) {
    login->readSession(call);
  } else if (!std::strcmp(method, "cancelLogin")) {
    login->respondPending(nullptr);
    login->closeDialog();
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (!std::strcmp(method, "clearSession")) {
    login->clearSession(call);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}
