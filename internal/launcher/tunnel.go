package launcher

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// The life of the tunnel, as lib/tunnel.sh keeps it: built images, a stale
// tunnel reaped, a tunnel brought up under a lock and never under sessions,
// and the exit confirmed before a tool starts.

// The gate of the images: the exit check a tool container runs in its entrypoint.
const gate = "/usr/local/lib/avs/egress-check.sh"

func say(text string) {
	fmt.Fprintln(os.Stderr, "avs-go:", text)
}

// The images of the checkout: the tunnel's, the base's and the tool's — which
// is FROM the base image. Built when one of them is missing, one after another,
// as compose.yaml asks for the profile's values even to build: the profile is
// loaded first. What the build says is kept to its last lines, as the shell
// launcher shows them.
func (s *Settings) EnsureImages(tool string) error {
	for _, image := range []string{s.TunnelImage(), s.BaseImage(), s.ToolImage(tool)} {
		if imagesExist(image) {
			continue
		}
		if s.Profile == nil {
			if err := s.ProfileForRun(); err != nil {
				return err
			}
		}
		say("building the images (the first run, or changed inputs; needs the network)…")
		for _, service := range []string{"tunnel", "base", tool} {
			out, err := s.composeCombined(s.ComposeEnv(), "build", service)
			fmt.Fprint(os.Stderr, tailLines(out, 3))
			if err != nil {
				return errors.New("the images could not be built.")
			}
		}
		break
	}
	return nil
}

// Temporary directories of the sandbox under dir, older than an hour: what a
// killed launch left behind. Removed; how many is returned.
func removeStaleTempDirs(dir string, now time.Time) int {
	n := 0
	for _, pattern := range []string{"avs.*", "avs-*.??????"} {
		found, _ := filepath.Glob(filepath.Join(dir, pattern))
		for _, path := range found {
			if info, err := os.Stat(path); err == nil && info.IsDir() && now.Sub(info.ModTime()) > time.Hour {
				os.RemoveAll(path)
				n++
			}
		}
	}
	return n
}

// What a killed launcher leaves behind: temporary directories older than an
// hour, and a tunnel without sessions that is stopped or — with no idle
// timeout — older than AVS_STALE_AFTER seconds (120; a younger one may be
// another launch's, bringing its session up). With an idle timeout a healthy
// tunnel is meant to outlive its sessions, and is not touched.
func (s *Settings) ReapStale() {
	removeStaleTempDirs(s.TmpDir, time.Now())
	c := inspectTunnel()
	state := tunnelState(c)
	if state == "absent" {
		if s.Profile == nil {
			os.RemoveAll(s.RunDir)
		}
		return
	}
	if s.LiveSessions() > 0 {
		return
	}
	stale := state == "stopped" || s.IdleStop == 0 && tunnelAge(c) > time.Duration(s.StaleAfter)*time.Second
	if stale {
		s.RemoveTunnel()
	}
	if stale && s.Profile == nil {
		os.RemoveAll(s.RunDir)
	}
}

// The tunnel, healthy, for what is about to run in its namespace.
func (s *Settings) TunnelUp() error {
	if err := s.ProfileForRun(); err != nil {
		return err
	}
	c := inspectTunnel()
	switch state := tunnelState(c); {
	case state == "healthy":
		if s.LiveSessions() > 0 {
			return nil // never under sessions: they share the tunnel's namespace
		}
		// The same profile, and not a sign-in's tunnel left behind: it is reused.
		if c.Label("avs.profile-sha") == s.Profile.SHA && c.Label("avs.socks") != "1" {
			return nil
		}
	case s.LiveSessions() > 0:
		// Not recreated under sessions: waited for, AVS_TUNNEL_WAIT seconds, and
		// then the launch fails and leaves them alone.
		say("the tunnel has not confirmed its exit yet, and sessions are running: waiting, recreating nothing.")
		wait := time.Duration(s.TunnelWait) * time.Second
		for waited := time.Duration(0); waited < wait; waited += 2 * time.Second {
			time.Sleep(2 * time.Second)
			if tunnelState(inspectTunnel()) == "healthy" {
				return nil
			}
		}
		return fmt.Errorf("the tunnel did not confirm its exit within %d s. Running sessions are left alone.%s", s.TunnelWait, s.TunnelReason())
	}
	return s.WithLock(s.TunnelCreate)
}

// A stopped or broken container is replaced: it keeps a stale health status,
// and its configuration may be older than compose.yaml.
func (s *Settings) TunnelCreate() error {
	s.RemoveTunnel()
	s.ours = true
	if _, err := s.compose(s.ComposeEnv(), "up", "-d", "--wait", "--wait-timeout", "150", "tunnel"); err != nil {
		state := tunnelState(inspectTunnel())
		if state == "unhealthy" {
			return fmt.Errorf("exit not confirmed: the tunnel came up, but the outside world does not see the exit address.%s", s.TunnelReason())
		}
		return fmt.Errorf("the tunnel did not come up (%s).%s", state, s.TunnelReason())
	}
	return nil
}

// The tunnel's container away, whatever compose could parse of its files.
func (s *Settings) RemoveTunnel() {
	s.compose(s.ComposeEnv(), "rm", "-sf", "tunnel")
}

// Why the tunnel does not work, in words: the last check, and whether the
// exit server is reachable at all. No secrets, no addresses. It starts with a
// newline: the continuation of the message that ends a launch.
func (s *Settings) TunnelReason() string {
	var b strings.Builder
	b.WriteString("\n  last lines of the tunnel's log:\n")
	logs, _ := s.composeCombined(s.ComposeEnv(), "logs", "--tail", "4", "tunnel")
	for _, line := range strings.Split(logs, "\n") {
		if line != "" {
			fmt.Fprintf(&b, "    %s\n", line)
		}
	}
	out := lastExitCheck(inspectTunnel())
	fmt.Fprintf(&b, "  last exit check: %s\n", orNone(out))
	switch {
	case strings.Contains(out, "is not the exit"):
		b.WriteString("  the tunnel works, but the traffic does not leave through the exit address\n")
	case strings.Contains(out, "no echo service answered"):
		if exitPortOpen(s.Profile) {
			b.WriteString("  the exit server's port answers, but nothing gets through: credentials rejected, protocol mismatch, or the echo services are down\n")
		} else {
			b.WriteString("  the exit server's port does not answer: the server is down, or this network cannot reach it\n")
		}
	case strings.Contains(out, "echo services saw"):
		b.WriteString("  not every echo service answered: try again in a minute\n")
	}
	return strings.TrimSuffix(b.String(), "\n")
}

// The outer gate: Docker's own healthcheck of the tunnel, which asks echo
// services from inside the namespace. If it ran within the last half minute it
// counts; otherwise a throw-away container repeats it. The tool container then
// checks the exit again in its entrypoint.
func (s *Settings) CheckEgress(tool string) error {
	if c := inspectTunnel(); c != nil && c.State.Health != nil && len(c.State.Health.Log) > 0 {
		last := c.State.Health.Log[len(c.State.Health.Log)-1].End
		if end, err := time.Parse(time.RFC3339Nano, last); err == nil && time.Since(end) < 35*time.Second {
			return nil
		}
	}
	out, err := s.composeCombined(s.ComposeEnv(), "run", "--rm", "--no-deps", "-T", "--entrypoint", gate, tool)
	if err == nil {
		return nil
	}
	return fmt.Errorf("exit not confirmed — the tool is not started. %s", lastLine(out))
}

// Runs a command holding the launcher's lock, so that two launches do not
// build the tunnel at the same time. The lock holds the PID of its owner and
// is treated as stale once that process is gone.
func (s *Settings) WithLock(held func() error) error {
	lock := filepath.Join(s.RunDir, "starting.lock")
	os.MkdirAll(s.RunDir, 0o700)
	ours := false
	for tries := 60; tries > 0 && !ours; tries-- {
		if f, err := os.OpenFile(lock, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644); err == nil {
			fmt.Fprintf(f, "%d\n", os.Getpid())
			f.Close()
			ours = true
			break
		}
		if owner, _ := os.ReadFile(lock); !processAlive(atoi(strings.TrimSpace(string(owner)))) {
			os.Remove(lock)
			continue
		}
		time.Sleep(time.Second)
	}
	if !ours {
		return errors.New("another launch has held the tunnel's lock for over a minute.")
	}
	defer os.Remove(lock)
	return held()
}

// Nothing of the sandbox keeps running because this launcher died on the way:
// the tunnel this invocation started goes when no session is left, and the
// profile's copy goes with the last tunnel. Run when a command ends, however
// it ends; after a last session, AfterSession has done it already.
func (s *Settings) Cleanup() {
	if s.ours && s.LiveSessions() == 0 {
		s.RemoveTunnel()
	}
	if tunnelState(inspectTunnel()) == "absent" && !fileExists(filepath.Join(s.RunDir, "starting.lock")) {
		os.RemoveAll(s.RunDir)
	}
}

// The last n lines of a text, each with its newline: what `tail -n` prints.
func tailLines(text string, n int) string {
	lines := strings.SplitAfter(text, "\n")
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, "")
}

// The last line with something in it.
func lastLine(text string) string {
	lines := strings.Split(text, "\n")
	for i := len(lines) - 1; i >= 0; i-- {
		if lines[i] != "" {
			return lines[i]
		}
	}
	return ""
}

func orNone(text string) string {
	if text == "" {
		return "no entries"
	}
	return text
}

func atoi(text string) int {
	n := 0
	for _, c := range text {
		if c < '0' || c > '9' {
			return 0
		}
		n = n*10 + int(c-'0')
	}
	return n
}
