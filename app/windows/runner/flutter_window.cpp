#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shobjidl.h>

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

// Fenêtre de Windows pour choisir des CBZ, un dossier, des fichiers à convertir ou des polices. Liste vide : annulé.
flutter::EncodableList Choisir(HWND parent, const std::string& quoi) {
  const bool dossier = quoi == "dossier";
  flutter::EncodableList choix;
  IFileOpenDialog* d = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&d)))) return choix;
  COMDLG_FILTERSPEC filtre[] = {{L"Chapitres (CBZ, ZIP)", L"*.cbz;*.zip"}};
  if (quoi == "convertir") filtre[0] = {L"PDF, archives et images", L"*.pdf;*.cbz;*.zip;*.cbr;*.rar;*.cb7;*.7z;*.cbt;*.tar;*.epub;*.jpg;*.jpeg;*.png;*.webp;*.gif;*.bmp;*.avif"};
  if (quoi == "police") filtre[0] = {L"Polices", L"*.ttf;*.otf;*.woff;*.woff2"};
  if (!dossier) d->SetFileTypes(1, filtre);
  d->SetOptions(FOS_FORCEFILESYSTEM | (dossier ? FOS_PICKFOLDERS : FOS_ALLOWMULTISELECT | FOS_FILEMUSTEXIST));
  IShellItemArray* l = nullptr;
  if (SUCCEEDED(d->Show(parent)) && SUCCEEDED(d->GetResults(&l))) {
    DWORD n = 0;
    l->GetCount(&n);
    for (DWORD i = 0; i < n; i++) {
      IShellItem* x = nullptr;
      PWSTR c = nullptr;
      if (SUCCEEDED(l->GetItemAt(i, &x))) {
        if (SUCCEEDED(x->GetDisplayName(SIGDN_FILESYSPATH, &c))) {
          choix.push_back(flutter::EncodableValue(Utf8FromUtf16(c)));
          ::CoTaskMemFree(c);
        }
        x->Release();
      }
    }
    l->Release();
  }
  d->Release();
  return choix;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  canal_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "yomibulle/fenetre",
      &flutter::StandardMethodCodec::GetInstance());
  canal_->SetMethodCallHandler([this](const auto& appel, auto reponse) {
    const auto* b = std::get_if<bool>(appel.arguments());
    const bool oui = b && *b;
    const auto* quoi = std::get_if<std::string>(appel.arguments());
    if (appel.method_name() == "choisir") {
      reponse->Success(flutter::EncodableValue(Choisir(GetHandle(), quoi ? *quoi : std::string())));
    } else if (appel.method_name() == "plein") {
      Plein(oui);
      reponse->Success();
    } else if (appel.method_name() == "eveil") {
      // l'écran reste allumé pendant la lecture, et seulement pendant la lecture
      ::SetThreadExecutionState(oui ? ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED : ES_CONTINUOUS);
      reponse->Success();
    } else {
      reponse->NotImplemented();
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

// Plein écran : la fenêtre perd son cadre et couvre son écran, puis retrouve sa place.
void FlutterWindow::Plein(bool oui) {
  HWND h = GetHandle();
  if (oui == plein_) return;
  plein_ = oui;
  const LONG style = ::GetWindowLong(h, GWL_STYLE);
  if (oui) {
    avant_.length = sizeof(avant_);
    ::GetWindowPlacement(h, &avant_);
    MONITORINFO m = {sizeof(m)};
    ::GetMonitorInfo(::MonitorFromWindow(h, MONITOR_DEFAULTTONEAREST), &m);
    ::SetWindowLong(h, GWL_STYLE, style & ~WS_OVERLAPPEDWINDOW);
    ::SetWindowPos(h, HWND_TOP, m.rcMonitor.left, m.rcMonitor.top,
                   m.rcMonitor.right - m.rcMonitor.left, m.rcMonitor.bottom - m.rcMonitor.top,
                   SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  } else {
    ::SetWindowLong(h, GWL_STYLE, style | WS_OVERLAPPEDWINDOW);
    ::SetWindowPlacement(h, &avant_);
    ::SetWindowPos(h, nullptr, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
  }
}

void FlutterWindow::OnDestroy() {
  canal_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_GETMINMAXINFO: {
      // plus étroit, les barres ne tiennent plus
      const double e = ::GetDpiForWindow(hwnd) / 96.0;
      auto* m = reinterpret_cast<MINMAXINFO*>(lparam);
      m->ptMinTrackSize = {static_cast<LONG>(480 * e), static_cast<LONG>(480 * e)};
      return 0;
    }
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
