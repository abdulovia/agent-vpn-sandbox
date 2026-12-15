//go:build windows

package launcher

import (
	"os/exec"
	"syscall"
)

// Whether a process of this computer is running.
func processAlive(pid int) bool {
	if pid <= 0 {
		return false
	}
	process, err := syscall.OpenProcess(syscall.PROCESS_QUERY_INFORMATION, false, uint32(pid))
	if err != nil {
		return false
	}
	defer syscall.CloseHandle(process)
	var code uint32
	if err := syscall.GetExitCodeProcess(process, &code); err != nil {
		return false
	}
	return code == 259 // STILL_ACTIVE
}

// A child in a process group of its own, with no console: the helper of an
// idle timeout must outlive the launch that made it.
func detach(cmd *exec.Cmd) {
	const detachedProcess = 0x00000008 // DETACHED_PROCESS, of the Win32 API
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CreationFlags: syscall.CREATE_NEW_PROCESS_GROUP | detachedProcess,
	}
}
