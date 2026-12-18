package main

import (
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// defaultPort is where the engine listens unless something else already owns
// the port.
const defaultPort = 7788

// engineAppName is the identity the engine reports in /health.
const engineAppName = "musicflow-engine"

// The process table and the health probe are variables so the port decision can
// be tested without spawning engines or reading the real machine state.
var (
	listPorts    = listenerPorts
	listEngines  = engineProcesses
	stopEngine   = stopProcess
	probeHealth  = probeHealthAt
	portIsInUse  = portInUse
	askFreePort  = freePort
	waitPortFree = waitPortFreeFor
)

// health is the part of /health the launcher cares about.
type health struct {
	App string `json:"app"`
	PID int    `json:"pid"`
	Exe string `json:"exe"`
}

// probeHealthAt asks whatever listens on port what it is.
//
// Identity rather than mere reachability: a bare TCP dial says only that
// *something* is listening, which is how the launcher used to adopt an engine
// left by an older build and then hand the new UI to routes that build did not
// have.
func probeHealthAt(port int) (health, bool) {
	client := &http.Client{Timeout: 700 * time.Millisecond}
	resp, err := client.Get("http://127.0.0.1:" + strconv.Itoa(port) + "/health")
	if err != nil {
		return health{}, false
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return health{}, false
	}
	var h health
	if err := json.NewDecoder(resp.Body).Decode(&h); err != nil {
		return health{}, false
	}
	return h, true
}

// sameFile reports whether two paths name the same executable.
//
// Windows paths differ in case between the launcher, the engine's own
// os.Executable and anything the user typed, so compare cleaned and
// case-insensitively.
func sameFile(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	return strings.EqualFold(filepath.Clean(a), filepath.Clean(b))
}

// portInUse reports whether any process is listening on the loopback port.
func portInUse(port int) bool {
	for _, ports := range listenerPorts() {
		for _, p := range ports {
			if p == port {
				return true
			}
		}
	}
	return false
}

// freePort asks the OS for a loopback port nobody is using.
func freePort() int {
	for i := 0; i < 8; i++ {
		ln, err := net.Listen("tcp", "127.0.0.1:0")
		if err != nil {
			continue
		}
		port := ln.Addr().(*net.TCPAddr).Port
		_ = ln.Close()
		// The OS may hand the same port to someone else the moment we close it;
		// confirm it is still free before committing to it.
		if !portInUse(port) {
			return port
		}
	}
	return defaultPort
}

// waitPortFreeFor waits for a port to stop being listened on after a kill.
func waitPortFreeFor(port int, timeout time.Duration) bool {
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if !portInUse(port) {
			return true
		}
		time.Sleep(100 * time.Millisecond)
	}
	return !portInUse(port)
}

// prepareEnginePort decides which loopback port this launch uses.
//
// Three cases, in order:
//
//  1. An engine of *this* build is already serving — reuse its port, so a
//     second launch does not start a rival engine that would fight the first
//     over library.json.
//  2. Engines left by an earlier build are stopped. They still hold the port
//     and the user's library, and they serve only the routes they were built
//     with, so every newer feature looks broken (the artist tab answered HTTP
//     404 for exactly this reason). Their port is discovered from the TCP
//     table, because an old build may well have used a different one.
//  3. Otherwise the default port is used if free. A port owned by anything else
//     is never fought over: the launcher moves to a free port and tells both the
//     engine and the UI through MUSICFLOW_PORT.
//
// Only processes named musicflow-engine.exe are ever stopped. That name is ours
// by construction, so an application the user happens to be running is safe.
func prepareEnginePort(ourExe string) int {
	byPID := listPorts()
	self := uint32(os.Getpid())
	ownPort := 0
	var stale []uint32

	for _, pid := range listEngines() {
		if pid == self {
			continue
		}
		ours := false
		for _, p := range byPID[pid] {
			if h, ok := probeHealth(p); ok && h.App == engineAppName && sameFile(h.Exe, ourExe) {
				ours, ownPort = true, p
				break
			}
		}
		if !ours {
			stale = append(stale, pid)
		}
	}

	for _, pid := range stale {
		_ = stopEngine(pid)
	}
	if len(stale) > 0 {
		waitPortFree(defaultPort, 3*time.Second)
	}
	if ownPort > 0 {
		return ownPort
	}

	if _, ok := probeHealth(defaultPort); ok {
		// Something answered but it is not this build's engine, or it was one we
		// could not stop. Leave it alone and move.
		return askFreePort()
	}
	if portIsInUse(defaultPort) {
		// Bound but not answering: another application owns it.
		return askFreePort()
	}
	return defaultPort
}

// startEngine launches the engine and waits until it answers on /health.
//
// Returns an error describing what went wrong instead of letting the UI show a
// bare "connection refused" with no context.
func startEngine(exe, dir string, env []string, port int) error {
	if h, ok := probeHealth(port); ok && h.App == engineAppName {
		return nil
	}
	cmd := exec.Command(exe)
	cmd.Dir = dir
	cmd.Env = env
	// The engine is a background service; it must not open a console window.
	hideWindow(cmd)
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("无法启动 %s: %w", filepath.Base(exe), err)
	}
	// Detach: the engine must outlive this launcher process, which exits when
	// the user closes the window.
	_ = cmd.Process.Release()

	deadline := time.Now().Add(20 * time.Second)
	for time.Now().Before(deadline) {
		if h, ok := probeHealth(port); ok && h.App == engineAppName {
			return nil
		}
		time.Sleep(200 * time.Millisecond)
	}
	return fmt.Errorf("等了 20 秒引擎仍未就绪，端口 %d 可能被占用或程序被拦截", port)
}
