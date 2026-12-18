//go:build windows

package main

import (
	"fmt"
	"os"
	"strings"
	"syscall"
	"unsafe"
)

var (
	iphlpapi                = syscall.NewLazyDLL("iphlpapi.dll")
	procGetExtendedTcpTable = iphlpapi.NewProc("GetExtendedTcpTable")
)

const (
	afInet                   = 2
	tcpTableOwnerPidListener = 3
	errorInsufficientBuffer  = 122
	processTerminate         = 0x0001
	engineProcessName        = "musicflow-engine.exe"
)

// mibTcpRowOwnerPid mirrors MIB_TCPROW_OWNER_PID. Ports sit in network byte
// order in the low 16 bits.
type mibTcpRowOwnerPid struct {
	State      uint32
	LocalAddr  uint32
	LocalPort  uint32
	RemoteAddr uint32
	RemotePort uint32
	OwningPid  uint32
}

// listenerPorts maps each pid to the loopback ports it listens on.
//
// The launcher needs this to find a MusicFlow engine left by an earlier build:
// it may sit on a different port than this build would use, and it is still
// holding the user's library file.
func listenerPorts() map[uint32][]int {
	out := map[uint32][]int{}
	var size uint32
	// First call only sizes the buffer; 122 is the expected answer.
	r, _, _ := procGetExtendedTcpTable.Call(0, uintptr(unsafe.Pointer(&size)),
		0, afInet, tcpTableOwnerPidListener, 0)
	if r != errorInsufficientBuffer && r != 0 {
		return out
	}
	if size == 0 {
		return out
	}
	buf := make([]byte, size)
	r, _, _ = procGetExtendedTcpTable.Call(uintptr(unsafe.Pointer(&buf[0])),
		uintptr(unsafe.Pointer(&size)), 0, afInet, tcpTableOwnerPidListener, 0)
	if r != 0 {
		return out
	}
	count := *(*uint32)(unsafe.Pointer(&buf[0]))
	// Rows follow the count directly: the struct is six uint32s, so the 4-byte
	// offset is already correctly aligned on both 32- and 64-bit builds.
	offset := uintptr(4)
	rowSize := unsafe.Sizeof(mibTcpRowOwnerPid{})
	for i := uint32(0); i < count; i++ {
		if offset+rowSize > uintptr(len(buf)) {
			break
		}
		row := (*mibTcpRowOwnerPid)(unsafe.Pointer(&buf[offset]))
		if port := int(ntohs(uint16(row.LocalPort))); port > 0 {
			out[row.OwningPid] = append(out[row.OwningPid], port)
		}
		offset += rowSize
	}
	return out
}

func ntohs(v uint16) uint16 { return v<<8 | v>>8 }

// engineProcesses lists the pids of processes named musicflow-engine.exe.
//
// Matching on the image name is what makes stopping one safe: a process by that
// name is ours by construction, so this can never touch an application the user
// happens to have running.
func engineProcesses() []uint32 {
	var pids []uint32
	snap, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil
	}
	defer syscall.CloseHandle(snap)
	var entry syscall.ProcessEntry32
	entry.Size = uint32(unsafe.Sizeof(entry))
	if err := syscall.Process32First(snap, &entry); err != nil {
		return nil
	}
	for {
		// Case-insensitive: Windows preserves whatever casing the file has on
		// disk, and the match must not depend on it.
		if strings.EqualFold(syscall.UTF16ToString(entry.ExeFile[:]), engineProcessName) {
			pids = append(pids, entry.ProcessID)
		}
		if err := syscall.Process32Next(snap, &entry); err != nil {
			break
		}
	}
	return pids
}

// stopProcess terminates pid.
func stopProcess(pid uint32) error {
	if pid == uint32(os.Getpid()) {
		return fmt.Errorf("拒绝结束启动器自身")
	}
	h, err := syscall.OpenProcess(processTerminate, false, pid)
	if err != nil {
		return err
	}
	defer syscall.CloseHandle(h)
	return syscall.TerminateProcess(h, 1)
}
