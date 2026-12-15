package launcher

import (
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// A tool running inside the sandbox: a session, as lib/session.sh starts one.
//
//	run TOOL [ARGS…]           the tool, with the arguments
//	exec TOOL PROMPT [ARGS…]   the same, unattended: TOOL_EXEC, the prompt, the arguments
//	shell [-c CMD | CMD…]      an ordinary shell inside the sandbox, in this directory

// What run, exec and shell do, in the order the shell launcher does it: the
// environment, the session, what comes after it. The session's exit status.
func (s *Settings) SessionCommand(kind string, d *Definition, args []string) (int, error) {
	var command []string
	stdin := os.Stdin
	switch kind {
	case "run":
		command = append([]string{d.Bin}, args...)
	case "exec":
		if len(args) == 0 {
			return 1, fmt.Errorf("exec needs a prompt: avs-go exec %s \"prompt\" [args…]", d.ID)
		}
		command = append(strings.Fields(d.Exec), args...)
		stdin = nil // unattended: nothing is read
	case "shell":
		command = []string{"bash"} // avs:allow-shell: the session's own shell, in the tool's image
		if len(args) == 0 {
			command = append(command, "-l")
		}
		command = append(command, args...)
	}
	dir, err := os.Getwd()
	if err != nil {
		return 1, err
	}
	defer s.Cleanup()
	terminal, err := s.StartEnvironment(d, dir)
	if err != nil {
		return 1, err
	}
	if terminal {
		done := make(chan struct{})
		defer close(done)
		go s.watchTunnel(done)
	}
	code, err := s.Session(d, dir, terminal, stdin, command)
	s.AfterSession()
	return code, err
}

// Common part of every command that starts something inside the sandbox: a
// healthy tunnel with a verified exit. A terminal for the session when the
// launcher has one.
func (s *Settings) StartEnvironment(d *Definition, dir string) (bool, error) {
	// `docker compose run` turns the project bind into a host:target:mode string,
	// so a colon in the path cannot be mounted at all.
	if strings.Contains(dir, ":") {
		return false, fmt.Errorf("the project path contains a colon, which compose run cannot mount: %s", dir)
	}
	if err := dockerOK(); err != nil {
		return false, err
	}
	if err := s.EnsureImages(d.ID); err != nil {
		return false, err
	}
	s.adoptOldHome(d)
	s.ReapStale()
	if err := s.TunnelUp(); err != nil {
		return false, err
	}
	if err := s.CheckEgress(d.ID); err != nil {
		return false, err
	}
	info, err := os.Stdin.Stat()
	return err == nil && info.Mode()&os.ModeCharDevice != 0, nil
}

// A session: a one-off container in the project directory, the command in the
// tool's image. The terminal, when there is one, is the launcher's own; the
// session's exit status is returned.
func (s *Settings) Session(d *Definition, dir string, terminal bool, stdin *os.File, command []string) (int, error) {
	args := []string{"run", "--rm", "--no-deps"}
	if !terminal {
		args = append(args, "-T")
	}
	args = append(args, gitIdentity()...)
	args = append(args, projectVolumes(dir)...)
	args = append(args, "-w", "/host"+dir, d.ID)
	cmd := exec.Command("docker", s.composeArgs(append(args, command...)...)...)
	cmd.Env = envWith(s.ComposeEnv(), "AVS_PROJECT="+dir, "AVS_HOME_VOLUME="+d.HomeVolume)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = stdin, os.Stdout, os.Stderr
	// A Ctrl-C in the terminal reaches the session through the terminal itself.
	// The launcher holds its own signals until the session has ended — it has a
	// tunnel to take down first — and then answers as a shell does.
	held := holdSignals()
	err := cmd.Run()
	signal.Stop(held)
	if err == nil {
		return 0, nil
	}
	code := exitCode(err)
	if code < 0 && len(held) > 0 {
		code = 130 // ended by the signal the launch was sent, as a shell answers
	}
	if code < 0 {
		return 1, err // docker itself did not run
	}
	return code, nil
}

// Signals from the keyboard and from a stop, held while a session runs.
func holdSignals() chan os.Signal {
	held := make(chan os.Signal, 1)
	signal.Notify(held, os.Interrupt, syscall.SIGTERM)
	return held
}

// While an interactive session runs, a notification when the tunnel loses its
// exit and when it gets it back: the tool's own interface is not touched.
func (s *Settings) watchTunnel(done <-chan struct{}) {
	last := ""
	for {
		state := inspectTunnel().health()
		if state != last {
			switch {
			case state == "unhealthy":
				notify("agent-vpn-sandbox: the tunnel lost its exit", "The sandbox has no network until the tunnel recovers.")
			case state == "healthy" && last == "unhealthy":
				notify("agent-vpn-sandbox: the tunnel recovered", "The exit is back.")
			}
			last = state
		}
		select {
		case <-done:
			return
		case <-time.After(5 * time.Second):
		}
	}
}

// A desktop notification where there is a desktop: the operating system's own
// command. Nowhere else, and never an error.
func notify(title, text string) {
	switch runtime.GOOS {
	case "darwin":
		if fileExists("/usr/bin/osascript") {
			exec.Command("/usr/bin/osascript", "-e", "display notification "+appleString(text)+" with title "+appleString(title)).Run()
		}
	case "linux":
		if _, err := exec.LookPath("notify-send"); err == nil {
			exec.Command("notify-send", "-a", "agent-vpn-sandbox", title, text).Run()
		}
	}
}

// A string as AppleScript quotes it.
func appleString(text string) string {
	return `"` + strings.NewReplacer(`\`, `\\`, `"`, `\"`).Replace(text) + `"`
}

// After a session: with the last one the tunnel goes too, so that nothing of
// the sandbox keeps running — unless an idle timeout keeps it warm for a while.
func (s *Settings) AfterSession() {
	if s.LiveSessions() > 0 {
		return
	}
	if s.IdleStop > 0 && tunnelState(inspectTunnel()) == "healthy" {
		if err := s.stopLater(); err != nil {
			say("the tunnel will not be kept warm: " + err.Error())
		} else {
			s.ours = false
			return
		}
	}
	s.RemoveTunnel()
	s.ours = false
	os.RemoveAll(s.RunDir)
}

// A copy of this launcher, detached from the terminal, to stop the tunnel once
// the idle timeout has passed.
func (s *Settings) stopLater() error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	null, err := os.OpenFile(os.DevNull, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer null.Close()
	cmd := exec.Command(exe, "stop-after", strconv.Itoa(s.IdleStop))
	cmd.Dir, cmd.Env = s.Root, os.Environ()
	cmd.Stdin, cmd.Stdout, cmd.Stderr = null, null, null
	detach(cmd)
	return cmd.Start()
}

// What the detached helper of an idle timeout does: once the minutes have
// passed, the tunnel goes if no session is left, and the profile's copy with it.
func (s *Settings) StopAfter(minutes int) error {
	time.Sleep(time.Duration(minutes) * time.Minute)
	if s.LiveSessions() == 0 && tunnelRunning() {
		docker(os.Environ(), "rm", "-f", tunnelContainer)
	}
	if !tunnelRunning() {
		os.RemoveAll(s.RunDir)
	}
	return nil
}

// Commits the agent makes carry the host's own identity, as if made on the
// host: the global git configuration, as variables for the session's container.
func gitIdentity() []string {
	name, email := gitConfig("user.name"), gitConfig("user.email")
	if name == "" || email == "" {
		say("no user.name or user.email in the global git config: git commit inside the sandbox will fail.")
		return nil
	}
	return []string{"-e", "GIT_AUTHOR_NAME=" + name, "-e", "GIT_AUTHOR_EMAIL=" + email,
		"-e", "GIT_COMMITTER_NAME=" + name, "-e", "GIT_COMMITTER_EMAIL=" + email}
}

func gitConfig(key string) string {
	out, err := command(os.Environ(), "git", "config", "--global", key)
	if err != nil {
		return ""
	}
	return strings.TrimRight(out, "\n")
}

// Heavy directories of a project kept on volumes (`avs volume add`): the
// project's list names them, and each is mounted over its directory for the session.
func projectVolumes(dir string) []string {
	list, err := os.ReadFile(filepath.Join(dir, ".avs-volumes"))
	if err != nil {
		return nil
	}
	var args []string
	for _, line := range strings.Split(string(list), "\n") {
		p := strings.TrimSuffix(strings.TrimPrefix(strings.TrimSpace(line), "./"), "/")
		if p == "" || strings.HasPrefix(p, "#") || p == "." {
			continue
		}
		args = append(args, "-v", volumeName(dir, p)+":/host"+dir+"/"+p)
	}
	return args
}

// The volume's name for a directory of a project: the project's path and the
// directory's, fingerprinted — as lib/volumes.sh names it, so that a volume
// one launcher made serves the other.
func volumeName(dir, relative string) string {
	sum := sha256.Sum256([]byte(dir + "/" + relative))
	return project + "-vol-" + hex.EncodeToString(sum[:8])
}
