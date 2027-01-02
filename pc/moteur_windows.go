package main

// Page cachée : une fenêtre posée hors de l'écran, et le WebView2 fourni par Windows.
// Une fenêtre vraiment masquée serait ralentie : ses minuteries ne passent plus qu'une fois par seconde.
import (
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"

	"github.com/wailsapp/go-webview2/pkg/edge"
)

var user32 = syscall.NewLazyDLL("user32.dll")
var message [8]uint64 // MSG : hors de la pile, que Go peut déplacer

func moteur() {
	runtime.LockOSThread() // la fenêtre et ses messages restent sur ce fil
	adresse, e := lireAdresse(os.Stdin, func() { os.Exit(0) })
	if e != nil {
		os.Exit(2)
	}
	const discrete, flottante = 0x80 | 0x08000000, 0x80000000 // ni barre des tâches, ni Alt+Tab, jamais active
	const loin = ^uintptr(31999)                              // -32000
	classe, _ := syscall.UTF16PtrFromString("Static")
	h, _, _ := user32.NewProc("CreateWindowExW").Call(discrete, uintptr(unsafe.Pointer(classe)), 0, flottante, loin, loin, 1280, 900, 0, 0, 0, 0)
	if h == 0 {
		os.Exit(3)
	}
	c := edge.NewChromium()
	c.DataPath = filepath.Join(confDir(), "moteur")
	c.AdditionalBrowserArgs = []string{"--disable-background-timer-throttling", "--disable-renderer-backgrounding", "--disable-backgrounding-occluded-windows", "--disable-features=CalculateNativeWinOcclusion,Translate,msEdgeTranslate"}
	// la page a planté : on sort, le service en relance une neuve
	c.ProcessFailedCallback = func(*edge.ICoreWebView2, *edge.ICoreWebView2ProcessFailedEventArgs) { os.Exit(4) }
	user32.NewProc("ShowWindow").Call(h, 4) // montrée sans prendre la main
	c.Embed(h)
	c.Navigate(adresse)
	p := uintptr(unsafe.Pointer(&message))
	get, tr, dis := user32.NewProc("GetMessageW"), user32.NewProc("TranslateMessage"), user32.NewProc("DispatchMessageW")
	for {
		if r, _, _ := get.Call(p, 0, 0, 0); int32(r) <= 0 {
			return
		}
		tr.Call(p)
		dis.Call(p)
	}
}
