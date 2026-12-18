//go:build !windows

package main

import (
	"fmt"
	"os/exec"
)

// hideWindow is a no-op off Windows, where spawning a process allocates no
// console in the first place.
func hideWindow(cmd *exec.Cmd) {}

// The three functions below are Windows-only in behaviour. The portable build
// ships for Windows alone, so these stubs exist only to keep the package
// compiling elsewhere.

// listenerPorts maps each pid to the loopback ports it listens on.
func listenerPorts() map[uint32][]int { return map[uint32][]int{} }

// engineProcesses lists running MusicFlow engines; off Windows nothing is
// reclaimed, so an upgrade is not handled automatically here.
func engineProcesses() []uint32 { return nil }

// stopProcess terminates pid.
func stopProcess(pid uint32) error {
	return fmt.Errorf("不支持的平台")
}
