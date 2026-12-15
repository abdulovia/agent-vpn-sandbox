package launcher

import (
	"fmt"
	"os"
	"strings"
)

// The commands of the first step (#31): what a person runs to learn the state
// of the sandbox, and to stop it. Their output is the shell launcher's, line
// for line — test/parity.sh holds the two against each other — until the day
// the Go launcher passes the shell launcher's tests unchanged (#34).

func (s *Settings) Status(tool string) (string, error) {
	d, err := s.LoadTool(tool)
	if err != nil {
		return "", err
	}
	if err := dockerOK(); err != nil {
		return "", err
	}
	var b strings.Builder
	engine, _ := docker(os.Environ(), "info", "--format", "Engine {{.ServerVersion}}, {{.OperatingSystem}}")
	fmt.Fprintf(&b, "Docker:       running (%s)\n", strings.TrimSpace(engine))
	if imagesExist(s.TunnelImage(), s.BaseImage(), s.ToolImage(tool)) {
		fmt.Fprintf(&b, "Images:       built (tunnel %s, %s %s)\n", s.TunnelTag(), tool, s.ToolTag(tool))
	} else {
		b.WriteString("Images:       not built — run 'avs setup'\n")
	}
	var p *Profile
	if s.profileAvailable() {
		if p, err = s.LoadProfile(); err != nil {
			return "", err
		}
	}
	if p != nil {
		fmt.Fprintf(&b, "Profile:      present; expected exit: %s%s\n", p.V4, withV6(p.V6))
	} else {
		b.WriteString("Profile:      MISSING — 'avs profile set' (the profile as JSON on stdin) or 'avs profile import'\n")
	}
	fmt.Fprintf(&b, "Tool:         %s (%s)\n", tool, d.Name)
	c := inspectTunnel()
	switch state := tunnelState(c); state {
	case "healthy":
		fmt.Fprintf(&b, "Tunnel:       running (healthy, started %d min ago)\n", int(tunnelAge(c).Minutes()))
		fmt.Fprintf(&b, "  last exit check: %s\n", lastExitCheck(c))
		if fwRuleOK() {
			b.WriteString("  firewall on eth0: installed\n")
		} else {
			b.WriteString("  firewall on eth0: MISSING — do not use the sandbox; run 'avs down'\n")
		}
		fmt.Fprintf(&b, "  sing-box: %s\n", singboxStatus())
		fmt.Fprintf(&b, "  tun0: %s\n", tun0())
	case "absent":
		b.WriteString("Tunnel:       stopped (it comes up with the next session)\n")
	case "stopped":
		b.WriteString("Tunnel:       stopped; its container is replaced by the next session\n")
	default:
		fmt.Fprintf(&b, "Tunnel:       %s\n  last exit check: %s\n", state, lastExitCheck(c))
	}
	fmt.Fprintf(&b, "Sessions:     %d", liveSessions())
	if s.IdleStop > 0 {
		fmt.Fprintf(&b, "   (the tunnel lives %d min more after the last one)", s.IdleStop)
	}
	b.WriteString("\n")
	switch sign := signedIn(s, d); sign {
	case "yes":
		fmt.Fprintf(&b, "Account:      signed in to %s (its state is in the volume %s)\n", d.Name, d.HomeVolume)
	case "no":
		fmt.Fprintf(&b, "Account:      not signed in to %s — 'avs login %s'\n", d.Name, tool)
	default:
		b.WriteString("Account:      unknown — the sandbox has not been created yet, or the tool does not say\n")
	}
	if note := oldHomeNote(); note != "" {
		fmt.Fprintf(&b, "Note:         %s\n", note)
	}
	if hostLeavesThroughExit(p) {
		b.WriteString("Host:         leaves through the exit address itself (a VPN to the same server is on): verify proves nothing with it\n")
	}
	return b.String(), nil
}

// Doctor's exit status: 0 when nothing failed, 1 otherwise.
func (s *Settings) Doctor(tool string) (string, int, error) {
	d, err := s.LoadTool(tool)
	if err != nil {
		return "", 1, err
	}
	var b strings.Builder
	ok := true
	fail := func(text string) { fmt.Fprintf(&b, "FAIL   %s\n", text); ok = false }
	engine, err := docker(os.Environ(), "info", "--format", "Engine {{.ServerVersion}}")
	if err == nil {
		fmt.Fprintf(&b, "ok     Docker is running (%s)\n", strings.TrimSpace(engine))
	} else {
		fail("Docker is not running")
	}
	var p *Profile
	if s.profileAvailable() {
		if p, err = s.LoadProfile(); err != nil {
			return "", 1, err
		}
		fmt.Fprintf(&b, "ok     the exit profile is readable; expected exit %s%s\n", p.V4, withV6(p.V6))
	} else {
		fail("no exit profile: 'avs profile set' (the profile as JSON on stdin)")
	}
	if imagesExist(s.TunnelImage(), s.BaseImage(), s.ToolImage(tool)) {
		b.WriteString("ok     the images are built\n")
	} else {
		fail("the images are not built for the current inputs — 'avs setup'")
	}
	if n := staleImages(s.TunnelImage(), s.BaseImage(), s.ToolImage(tool)); n > 0 {
		fmt.Fprintf(&b, "note   images from earlier inputs: %d ('avs upgrade' removes them)\n", n)
	}
	c := inspectTunnel()
	switch state := tunnelState(c); state {
	case "healthy":
		fmt.Fprintf(&b, "ok     the tunnel is running; last exit check: %s\n", lastExitCheck(c))
		if fwRuleOK() {
			b.WriteString("ok     the firewall on eth0 is installed\n")
		} else {
			fail("the firewall on eth0 is missing — 'avs down'")
		}
	case "absent":
		b.WriteString("ok     the tunnel is stopped (it comes up with the next session)\n")
	default:
		fmt.Fprintf(&b, "note   the tunnel is %s; without sessions it is replaced by the next session\n", state)
	}
	if tunnelState(c) != "absent" && p != nil && !exitPortOpen(p) {
		b.WriteString("note   the exit server's port does not answer right now — the tunnel will not connect\n")
	}
	switch sign := signedIn(s, d); sign {
	case "yes":
		fmt.Fprintf(&b, "ok     signed in to %s\n", d.Name)
	case "no":
		fmt.Fprintf(&b, "note   not signed in to %s — 'avs login %s'\n", d.Name, tool)
	}
	if hostLeavesThroughExit(p) {
		b.WriteString("note   the host itself leaves through the exit address (a VPN is on): 'verify' proves nothing with it\n")
	}
	if n := s.staleTempDirs(); n > 0 {
		fmt.Fprintf(&b, "note   stale temporary directories: %d (removed by the next session)\n", n)
	}
	if note := oldHomeNote(); note != "" {
		fmt.Fprintf(&b, "note   %s\n", note)
	}
	if !ok {
		return b.String(), 1, nil
	}
	return b.String(), 0, nil
}

// Down takes everything of the project's containers away and says so only once
// none is left. compose.yaml asks for the exit's address and the profile's file
// for every command, this one included; where the real values are not in the
// environment, compose gets stand-ins — nothing is started by a stop.
func (s *Settings) Down() (string, error) {
	if err := dockerOK(); err != nil {
		return "", err
	}
	env := append(os.Environ(),
		"AVS_PROFILE_FILE="+envOr("AVS_PROFILE_FILE", "/dev/null"),
		"AVS_PROFILE_SHA="+envOr("AVS_PROFILE_SHA", "none"),
		"AVS_EXPECT_V4="+envOr("AVS_EXPECT_V4", "203.0.113.1"))
	s.compose(env, "down", "--remove-orphans")
	// Whatever compose could parse, the containers go; and it is by looking at
	// them that the sandbox is called down, not by the command having returned.
	removeProjectContainers()
	if left := projectContainers(); len(left) > 0 {
		return "", fmt.Errorf("the sandbox is not down: a container of the project is still there — 'docker ps -a --filter label=com.docker.compose.project=%s'", project)
	}
	os.RemoveAll(s.RunDir)
	return "The sandbox is down: containers removed; images and the home volume kept.\n", nil
}

// The containers of the project, by their label — what a stop goes by.
func projectContainers() []string {
	out, _ := docker(os.Environ(), "ps", "-aq", "--filter", "label=com.docker.compose.project="+project)
	return lines(out)
}

func removeProjectContainers() {
	if ids := projectContainers(); len(ids) > 0 {
		docker(os.Environ(), append([]string{"rm", "-f"}, ids...)...)
	}
}

// ", <address>" for an exit with an IPv6 address; nothing otherwise.
func withV6(v6 string) string {
	if v6 == "" {
		return ""
	}
	return ", " + v6
}
