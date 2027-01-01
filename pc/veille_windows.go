package main

// Tant que le programme est ouvert, Windows ne met pas le PC en veille tout seul. L'écran, lui, peut s'éteindre.
import (
	"runtime"
	"syscall"
	"time"
	"unsafe"
)

func eveil() {
	f := syscall.NewLazyDLL("kernel32.dll").NewProc("SetThreadExecutionState")
	runtime.LockOSThread() // la demande est attachée à ce fil, et cesse avec lui
	on := false
	for {
		want := loadConf().Eveil == nil || *loadConf().Eveil
		if want {
			f.Call(0x80000001) // ES_CONTINUOUS | ES_SYSTEM_REQUIRED
		} else if on {
			f.Call(0x80000000)
		}
		on = want
		time.Sleep(20 * time.Second)
	}
}

// inactif : temps depuis la dernière touche ou le dernier mouvement de souris
func inactif() time.Duration {
	q := struct{ taille, quand uint32 }{8, 0}
	if r, _, _ := syscall.NewLazyDLL("user32.dll").NewProc("GetLastInputInfo").Call(uintptr(unsafe.Pointer(&q))); r == 0 {
		return 0
	}
	t, _, _ := syscall.NewLazyDLL("kernel32.dll").NewProc("GetTickCount").Call()
	return time.Duration(uint32(t)-q.quand) * time.Millisecond
}
func dormir() { syscall.NewLazyDLL("powrprof.dll").NewProc("SetSuspendState").Call(0, 0, 0) }
