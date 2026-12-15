//go:build !windows

package launcher

import (
	"os/exec"
	"syscall"
)

// Whether a process of this computer is running. One of another user's is
// running too: the signal is refused, not lost.
func processAlive(pid int) bool {
	if pid <= 0 {
		return false
	}
	err := syscall.Kill(pid, 0)
	return err == nil || err == syscall.EPERM
}

// A child in a session of its own, with nothing of the launcher's terminal:
// the helper of an idle timeout must outlive the launch that made it.
func detach(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
}
