#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shobjidl.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

// Fenêtre de Windows pour choisir des CBZ, ou un dossier. Liste vide : annulé.
flutter::EncodableList Choisir(HWND parent, bool dossier) {
  flutter::EncodableList choix;
  IFileOpenDialog* d = nullptr;
  if (FAILED(::CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&d)))) return choix;
  const COMDLG_FILTERSPEC filtre[] = {{L"Chapitres (CBZ, ZIP)", L"*.cbz;*.zip"}};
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
    if (appel.method_name() != "choisir") return reponse->NotImplemented();
    const auto* dossier = std::get_if<bool>(appel.arguments());
    reponse->Success(flutter::EncodableValue(Choisir(GetHandle(), dossier && *dossier)));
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
