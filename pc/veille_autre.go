//go:build !windows

package main

import "time"

func eveil() {}

func inactif() time.Duration { return 0 }
func dormir()                {}
