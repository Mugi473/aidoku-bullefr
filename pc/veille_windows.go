package main

// Pendant une traduction, Windows ne met pas le PC en veille tout seul. L'écran, lui, peut s'éteindre. Le reste du temps, le PC dort comme d'habitude.
import (
	"runtime"
	"syscall"
	"time"
)

func eveil() {
	f := syscall.NewLazyDLL("kernel32.dll").NewProc("SetThreadExecutionState")
	runtime.LockOSThread() // la demande est attachée à ce fil, et cesse avec lui
	on := false
	for {
		c := loadConf().Eveil
		want := (c == nil || *c) && enTravail(time.Now())
		if want {
			f.Call(0x80000001) // ES_CONTINUOUS | ES_SYSTEM_REQUIRED
		} else if on {
			f.Call(0x80000000)
		}
		on = want
		time.Sleep(20 * time.Second)
	}
}
