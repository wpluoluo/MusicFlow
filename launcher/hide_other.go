//go:build !windows

package main

import "os/exec"

// hideWindow is a no-op off Windows, where spawning a process allocates no
// console in the first place.
func hideWindow(cmd *exec.Cmd) {}
