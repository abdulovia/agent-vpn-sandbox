package launcher

import (
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// The tunnel: the container avs-tunnel, its state, its age, what it lets out.
// Read through `docker inspect` of the container, as the shell launcher reads
// it — through the API, with no parsing of text, is #35.

const (
	tunnelContainer = project + "-tunnel"
	singboxUID      = 590
)

type container struct {
	State struct {
		Status    string
		StartedAt string
		Health    *struct {
			Status string
			Log    []struct {
				Start  string // as Docker reports it
				Output string
			}
		}
	} `json:"State"`
	Config struct {
		Labels map[string]string
	} `json:"Config"`
}

// The tunnel's container, or nil when there is none.
func inspectTunnel() *container {
	out, err := docker(os.Environ(), "inspect", tunnelContainer)
	if err != nil {
		return nil
	}
	var c []container
	if json.Unmarshal([]byte(out), &c) != nil || len(c) == 0 {
		return nil
	}
	return &c[0]
}

// absent | stopped | starting | healthy | unhealthy — the shell launcher's words.
func tunnelState(c *container) string {
	switch {
	case c == nil:
		return "absent"
	case c.State.Status != "running":
		return "stopped" // created, exited, dead: a container exists but nothing runs
	}
	if c.State.Health != nil {
		return c.State.Health.Status
	}
	return ""
}

func tunnelAge(c *container) time.Duration {
	if c == nil || c.State.StartedAt == "" {
		return 0
	}
	started, err := time.Parse(time.RFC3339Nano, c.State.StartedAt)
	if err != nil {
		return 0
	}
	return time.Since(started)
}

// The tunnel's last exit check, as `status` shows it: what the health log
// printed — the start and the output of every entry one after the other, as
// `docker inspect` prints them, the last line with something in it.
func lastExitCheck(c *container) string {
	var all strings.Builder
	if c != nil && c.State.Health != nil {
		for _, entry := range c.State.Health.Log {
			all.WriteString(asInspectPrints(entry.Start) + " " + entry.Output)
		}
	}
	last := ""
	for _, line := range strings.Split(all.String(), "\n") {
		if line != "" {
			last = line
		}
	}
	return last
}

// A time as the template of the shell launcher prints it: `time.Time` through
// its String, not as the JSON has it.
func asInspectPrints(start string) string {
	if t, err := time.Parse(time.RFC3339Nano, start); err == nil {
		return t.String()
	}
	return start
}

// The one-off tool containers `compose run` starts.
func liveSessions() int {
	out, _ := docker(os.Environ(), "ps", "-q",
		"--filter", "label=com.docker.compose.project="+project,
		"--filter", "label=com.docker.compose.oneoff=True")
	return len(lines(out))
}

func lines(out string) []string {
	var kept []string
	for _, line := range strings.Split(out, "\n") {
		if line != "" {
			kept = append(kept, line)
		}
	}
	return kept
}

// The firewall of the tunnel's network namespace, as its entrypoint installs
// it: nothing leaves eth0 but sing-box.
func fwRuleOK() bool {
	for _, ip6 := range []string{"", "-6"} {
		args := []string{"exec", tunnelContainer, "avs-iptables"}
		if ip6 != "" {
			args = append(args, ip6)
		}
		args = append(args, "-C", "OUTPUT", "-o", "eth0", "-m", "owner", "!", "--uid-owner", strconv.Itoa(singboxUID),
			"-m", "conntrack", "--ctstate", "NEW", "-j", "DROP")
		if _, err := docker(os.Environ(), args...); err != nil {
			return false
		}
	}
	return true
}

// What sing-box runs as, in the tunnel.
func singboxStatus() string {
	out, err := docker(os.Environ(), "exec", tunnelContainer, "sh", "-c", `grep -E "^(Uid|CapEff)" /proc/1/status`)
	if err != nil {
		return ""
	}
	return squeeze(out)
}

// The tunnel's traffic, in megabytes.
func tun0() string {
	out, err := docker(os.Environ(), "exec", tunnelContainer, "cat", "/proc/net/dev")
	if err != nil {
		return ""
	}
	return tun0From(out)
}

// What /proc/net/dev says of tun0: its line's first number is what it received,
// the ninth what it sent.
func tun0From(text string) string {
	for _, line := range strings.Split(text, "\n") {
		fields := strings.Fields(strings.ReplaceAll(line, ":", " "))
		if len(fields) > 10 && fields[0] == "tun0" {
			rx, _ := strconv.ParseFloat(fields[1], 64)
			tx, _ := strconv.ParseFloat(fields[9], 64)
			return fmt.Sprintf("received %.1f MB, sent %.1f MB", rx/1048576, tx/1048576)
		}
	}
	return ""
}

// Runs of blanks to one blank each, as `tr -s '\t ' ' '` does; then every
// newline as a blank, as the launcher does after it.
func squeeze(s string) string {
	var b strings.Builder
	blank := false
	for i := 0; i < len(s); i++ {
		switch r := s[i]; {
		case r == '\t' || r == ' ':
			if !blank {
				b.WriteByte(' ')
			}
			blank = true
		case r == '\n':
			b.WriteByte(' ')
			blank = false
		default:
			b.WriteByte(r)
			blank = false
		}
	}
	return b.String()
}

// Whether the host itself leaves through the exit address (a VPN to the same
// server is on). The exit check then cannot tell the sandbox's tunnel from the
// host's own, and a green report would mean nothing.
func hostLeavesThroughExit(p *Profile) bool {
	if p == nil || p.V4 == "" {
		return false
	}
	out, _ := command(os.Environ(), "curl", "-4", "-s", "--max-time", "8", "https://api.ipify.org")
	return strings.TrimSpace(out) == p.V4
}

// TCP to the exit server's port from the host's own network, the path Docker uses.
func exitPortOpen(p *Profile) bool {
	conn, err := net.DialTimeout("tcp", net.JoinHostPort(p.Host, p.Port), 6*time.Second)
	if err != nil {
		return false
	}
	conn.Close()
	return true
}

// Whether a volume exists.
func volumeExists(name string) bool {
	_, err := docker(os.Environ(), "volume", "inspect", name)
	return err == nil
}

// yes | no | unknown: whether the tool is signed in, by the test its
// definition names, run in its image with its home volume mounted and no
// network. A tool without a test, or one whose image or volume is not there
// yet, is unknown.
func signedIn(s *Settings, d *Definition) string {
	if d.SignedIn == "" || !imagesExist(s.ToolImage(d.ID)) {
		return "unknown"
	}
	s.adoptOldHome(d)
	if !volumeExists(d.HomeVolume) {
		return "unknown"
	}
	out, err := docker(os.Environ(), "run", "--rm", "--network", "none",
		"-v", d.HomeVolume+":/home/dev", "--user", fmt.Sprintf("%d:%d", s.UID, s.GID),
		"--entrypoint", "sh", s.ToolImage(d.ID), "-c", d.SignedIn+" && echo yes")
	if err == nil && strings.TrimSpace(out) == "yes" {
		return "yes"
	}
	return "no"
}

// A computer that used an earlier version has one home volume shared by every
// tool (avs-home). A tool's own volume starts as a copy of what was the tool's
// there, as lib/tools.sh does it — the two launchers share the volumes.
func (s *Settings) adoptOldHome(d *Definition) {
	old := project + "-home"
	if volumeExists(d.HomeVolume) || !volumeExists(old) {
		return
	}
	paths := strings.Fields(d.State)
	if d.Config != "" {
		paths = append(paths, filepath.Dir(d.Config))
	}
	args := []string{"run", "--rm", "--network", "none", "--user", fmt.Sprintf("%d:%d", s.UID, s.GID),
		"-v", old + ":/old:ro", "-v", d.HomeVolume + ":/home/dev", "--entrypoint", "sh", s.ToolImage(d.ID), "-c",
		`for p do r="${p#/home/dev}"; [ -e "/old$r" ] && mkdir -p "/home/dev$(dirname "$r")" && cp -a "/old$r" "/home/dev$r"; done`, "sh"}
	if _, err := docker(os.Environ(), append(args, paths...)...); err != nil {
		fmt.Fprintf(os.Stderr, "avs-go: the state of %s was not copied from the home volume of an earlier version (%s): %s starts empty.\n", d.Name, old, d.HomeVolume)
	}
}

// What to say while the shared home volume of an earlier version is still on
// the computer: nothing reads it any more.
func oldHomeNote() string {
	if !volumeExists(project + "-home") {
		return ""
	}
	return fmt.Sprintf("the home volume of an earlier version (%[1]s-home) is still there, and nothing reads it now: remove it once every tool has what it needs — docker volume rm %[1]s-home", project)
}

// Temporary directories older than an hour that a killed launch left behind.
func (s *Settings) staleTempDirs() int {
	n := 0
	found, _ := filepath.Glob(filepath.Join(s.TmpDir, "avs.*"))
	for _, path := range found {
		if info, err := os.Stat(path); err == nil && info.IsDir() && time.Since(info.ModTime()) > time.Hour {
			n++
		}
	}
	return n
}
