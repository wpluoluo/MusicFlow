package main

import (
	"path/filepath"
	"testing"
	"time"
)

// stubPorts makes prepareEnginePort see a machine state we control.
type stub struct {
	ports   map[uint32][]int
	engines []uint32
	health  map[int]health
	killed  []uint32
	dead    map[uint32]bool
	free    int
}

func (s *stub) install(t *testing.T) {
	t.Helper()
	origPorts, origEngines, origStop := listPorts, listEngines, stopEngine
	origProbe, origInUse, origFree, origWait := probeHealth, portIsInUse, askFreePort, waitPortFree
	t.Cleanup(func() {
		listPorts, listEngines, stopEngine = origPorts, origEngines, origStop
		probeHealth, portIsInUse, askFreePort, waitPortFree = origProbe, origInUse, origFree, origWait
	})

	listPorts = func() map[uint32][]int { return s.ports }
	listEngines = func() []uint32 { return s.engines }
	stopEngine = func(pid uint32) error {
		s.killed = append(s.killed, pid)
		// A killed process stops answering and releases its port, which the real
		// probe and port table reflect immediately.
		if s.dead == nil {
			s.dead = map[uint32]bool{}
		}
		s.dead[pid] = true
		return nil
	}
	probeHealth = func(port int) (health, bool) {
		// Only answer while some live process still owns the port.
		live := false
		for pid, ports := range s.ports {
			if _, dead := s.dead[pid]; dead {
				continue
			}
			for _, p := range ports {
				if p == port {
					live = true
				}
			}
		}
		if !live {
			return health{}, false
		}
		h, ok := s.health[port]
		return h, ok
	}
	portIsInUse = func(port int) bool {
		for pid, ports := range s.ports {
			if s.dead[pid] {
				continue
			}
			for _, p := range ports {
				if p == port {
					return true
				}
			}
		}
		return false
	}
	askFreePort = func() int { return s.free }
	waitPortFree = func(port int, timeout time.Duration) bool { return true }
}

const ourExe = `F:\App\MusicFlow\runtime\abc\musicflow-engine.exe`

// A free default port is used as is.
func TestPreparePortDefaultFree(t *testing.T) {
	s := &stub{ports: map[uint32][]int{}, free: 7999}
	s.install(t)
	if got := prepareEnginePort(ourExe); got != defaultPort {
		t.Fatalf("got %d, want %d", got, defaultPort)
	}
	if len(s.killed) != 0 {
		t.Fatalf("killed %v, want none", s.killed)
	}
}

// A leftover engine from an earlier build is stopped, and the default port is
// then used. This is the bug: the new UI talked to that engine and the artist
// tab answered 404.
func TestPreparePortKillsStaleEngine(t *testing.T) {
	s := &stub{
		ports:   map[uint32][]int{4242: {defaultPort}},
		engines: []uint32{4242},
		health: map[int]health{
			defaultPort: {App: engineAppName, PID: 4242, Exe: `C:\old\runtime\zzz\musicflow-engine.exe`},
		},
		free: 7999,
	}
	s.install(t)
	if got := prepareEnginePort(ourExe); got != defaultPort {
		t.Fatalf("got %d, want %d", got, defaultPort)
	}
	if len(s.killed) != 1 || s.killed[0] != 4242 {
		t.Fatalf("killed %v, want [4242]", s.killed)
	}
}

// An old engine found on a non-default port is stopped too: the new UI has no
// way to know that port, so it must not be left running.
func TestPreparePortKillsStaleEngineOnOtherPort(t *testing.T) {
	s := &stub{
		ports:   map[uint32][]int{4242: {8123}},
		engines: []uint32{4242},
		health: map[int]health{
			8123: {App: engineAppName, PID: 4242, Exe: `C:\old\runtime\zzz\musicflow-engine.exe`},
		},
		free: 7999,
	}
	s.install(t)
	prepareEnginePort(ourExe)
	if len(s.killed) != 1 || s.killed[0] != 4242 {
		t.Fatalf("killed %v, want [4242]", s.killed)
	}
}

// The engine this build started earlier is reused rather than killed, so a
// second launch does not create a rival that fights over library.json.
func TestPreparePortReusesOwnEngine(t *testing.T) {
	s := &stub{
		ports:   map[uint32][]int{555: {defaultPort}},
		engines: []uint32{555},
		health: map[int]health{
			defaultPort: {App: engineAppName, PID: 555, Exe: `f:/app/musicflow/runtime/ABC/musicflow-engine.exe`},
		},
		free: 7999,
	}
	s.install(t)
	if got := prepareEnginePort(ourExe); got != defaultPort {
		t.Fatalf("got %d, want %d", got, defaultPort)
	}
	if len(s.killed) != 0 {
		t.Fatalf("killed %v, want none", s.killed)
	}
}

// An own engine that is serving a fallback port is reused on that port, not
// duplicated on the default one.
func TestPreparePortReusesOwnEngineOnFallbackPort(t *testing.T) {
	s := &stub{
		ports:   map[uint32][]int{555: {8123}},
		engines: []uint32{555},
		health: map[int]health{
			8123: {App: engineAppName, PID: 555, Exe: `F:\App\MusicFlow\runtime\abc\musicflow-engine.exe`},
		},
		free: 7999,
	}
	s.install(t)
	if got := prepareEnginePort(ourExe); got != 8123 {
		t.Fatalf("got %d, want 8123", got)
	}
	if len(s.killed) != 0 {
		t.Fatalf("killed %v, want none", s.killed)
	}
}

// The default port held by an unrelated application is never touched: the app
// moves to a free port instead.
func TestPreparePortMovesOffForeignPort(t *testing.T) {
	s := &stub{
		ports:   map[uint32][]int{9001: {defaultPort}},
		engines: nil, // not one of ours, so never a kill candidate
		health:  map[int]health{},
		free:    7999,
	}
	s.install(t)
	if got := prepareEnginePort(ourExe); got != 7999 {
		t.Fatalf("got %d, want 7999", got)
	}
	if len(s.killed) != 0 {
		t.Fatalf("killed %v, want none", s.killed)
	}
}

// A foreign program that happens to answer /health on the default port is still
// left alone: only an engine whose app name matches counts.
func TestPreparePortIgnoresForeignHealth(t *testing.T) {
	s := &stub{
		ports:   map[uint32][]int{9001: {defaultPort}},
		engines: nil,
		health: map[int]health{
			defaultPort: {App: "some-other-app", PID: 9001, Exe: `C:\other\app.exe`},
		},
		free: 7999,
	}
	s.install(t)
	if got := prepareEnginePort(ourExe); got != 7999 {
		t.Fatalf("got %d, want 7999", got)
	}
	if len(s.killed) != 0 {
		t.Fatalf("killed %v, want none", s.killed)
	}
}

// sameFile tolerates the casing and separator differences Windows reports.
func TestSameFile(t *testing.T) {
	if !sameFile(`F:\App\MusicFlow\runtime\abc\musicflow-engine.exe`,
		`f:/app/musicflow/runtime/ABC/musicflow-engine.exe`) {
		t.Fatal("same path in different case should match")
	}
	if sameFile(`F:\App\a\musicflow-engine.exe`, `F:\App\b\musicflow-engine.exe`) {
		t.Fatal("different directories must not match")
	}
	if sameFile("", `F:\App\a`) {
		t.Fatal("empty path must not match")
	}
}

// The packaged exe name is what engineProcesses matches on, which is what makes
// stopping a process safe.
func TestEngineProcessName(t *testing.T) {
	if engineProcessName != "musicflow-engine.exe" {
		t.Fatalf("engineProcessName = %q", engineProcessName)
	}
	if filepath.Base(ourExe) != engineProcessName {
		t.Fatalf("test fixture should name the engine, got %q", filepath.Base(ourExe))
	}
}
