//go:build windows

package main

import (
	"os/exec"
	"syscall"
)

// createNoWindow keeps a child process from opening a console window. Without it
// launching the engine flashes a terminal at the user, which looks like a bug.
const createNoWindow = 0x08000000

// hideWindow suppresses the console for a child process.
func hideWindow(cmd *exec.Cmd) {
	if cmd.SysProcAttr == nil {
		cmd.SysProcAttr = &syscall.SysProcAttr{}
	}
	cmd.SysProcAttr.CreationFlags |= createNoWindow
	cmd.SysProcAttr.HideWindow = true
}
