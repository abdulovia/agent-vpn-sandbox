package launcher

import (
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// A checkout with the files a tag is made of, at a path of its own.
func checkoutAt(t *testing.T, path string) *Settings {
	t.Helper()
	files := map[string]string{
		"tunnel/Dockerfile":      "FROM x\n",
		"tunnel/entrypoint.sh":   "#!/bin/sh\n",
		"tunnel/avs-iptables":    "#!/bin/sh\n",
		"shared/egress-check.sh": "#!/bin/sh\n",
		"shared/outbound-types":  "vless\n",
		"shared/endpoint-types":  "wireguard\n",
		"base/Dockerfile":        "FROM y\n",
		"base/entrypoint.sh":     "#!/bin/sh\n",
		"tools/toy/tool.sh":      "TOOL_NAME=Toy\n",
		"tools/toy/Dockerfile":   "FROM avs/base\n",
		"tools/toy/README.md":    "not hashed\n",
		"tools.d/mine.sh":        "TOOL_NAME=Mine\n",
	}
	for rel, content := range files {
		os.MkdirAll(filepath.Dir(filepath.Join(path, rel)), 0o755)
		os.WriteFile(filepath.Join(path, rel), []byte(content), 0o644)
	}
	return &Settings{Root: path}
}

func sum12(parts ...string) string {
	sum := sha256.New()
	for _, part := range parts {
		sum.Write([]byte(part))
	}
	return "v" + hex.EncodeToString(sum.Sum(nil))[:12]
}

func TestTagsAreTheFingerprintsOfTheFiles(t *testing.T) {
	s := checkoutAt(t, t.TempDir())
	want := sum12("FROM x\n", "#!/bin/sh\n", "#!/bin/sh\n", "#!/bin/sh\n", "vless\n", "wireguard\n")
	if got := s.TunnelTag(); got != want {
		t.Errorf("tunnel tag %s, want %s", got, want)
	}
	if want := sum12("FROM y\n", "#!/bin/sh\n", "#!/bin/sh\n"); s.BaseTag() != want {
		t.Errorf("base tag %s, want %s", s.BaseTag(), want)
	}
	// Every file of the tool's directory but its README, under its path, sorted;
	// and a file that cannot be read is left out, as `cat` leaves it.
	want = sum12(s.BaseTag()+"\n", "--- tools/toy/Dockerfile\n", "FROM avs/base\n", "--- tools/toy/tool.sh\n", "TOOL_NAME=Toy\n")
	if got := s.ToolTag("toy"); got != want {
		t.Errorf("tool tag %s, want %s", got, want)
	}
	want = sum12(s.BaseTag()+"\n", "--- tools.d/mine.sh\n", "TOOL_NAME=Mine\n")
	if got := s.ToolTag("mine"); got != want {
		t.Errorf("a user's tool tag %s, want %s", got, want)
	}
	if got, want := s.TunnelImage(), "avs/tunnel:"+s.TunnelTag(); got != want {
		t.Errorf("image %s, want %s", got, want)
	}
}

// The same files at another path: the same tags (#52).
func TestTagsDoNotDependOnTheCheckoutPath(t *testing.T) {
	a := checkoutAt(t, t.TempDir())
	b := checkoutAt(t, t.TempDir())
	if a.Root == b.Root {
		t.Fatal("the two checkouts have one path")
	}
	if a.TunnelTag() != b.TunnelTag() || a.BaseTag() != b.BaseTag() || a.ToolTag("toy") != b.ToolTag("toy") {
		t.Errorf("tags differ between %s and %s", a.Root, b.Root)
	}
}

// The shell reads a definition and prints each field's line; a value may hold
// newlines, so a field ends where the next one begins.
func TestParseFields(t *testing.T) {
	marker := "avs-field-end-1-2"
	out := "TOOL_NAME=Toy\n" + marker + "\nTOOL_BIN=\n" + marker + "\nTOOL_EXEC=\n" + marker + "\nTOOL_LOGIN=\n" + marker + "\n" +
		"TOOL_LOGIN_URL=\n" + marker + "\nTOOL_LOGIN_PORTS=\n" + marker + "\nTOOL_STATE=/home/dev/.toy\n" + marker + "\n" +
		"TOOL_CONFIG=\n" + marker + "\nTOOL_SIGNED_IN=\n" + marker + "\nTOOL_INSTALL=apt-get install -y toy\n  && rm -rf /var/lib/apt/lists/*\n" + marker + "\n"
	values := parseFields(out, marker)
	for _, field := range toolFields {
		if _, ok := values[field]; !ok {
			t.Errorf("%s is missing", field)
		}
	}
	if got, want := values["TOOL_NAME"], "Toy"; got != want {
		t.Errorf("name %q, want %q", got, want)
	}
	if got, want := values["TOOL_INSTALL"], "apt-get install -y toy\n  && rm -rf /var/lib/apt/lists/*"; got != want {
		t.Errorf("install %q, want %q", got, want)
	}
	if values["TOOL_EXEC"] != "" || values["TOOL_SIGNED_IN"] != "" {
		t.Errorf("a field the file does not set is not empty: %q, %q", values["TOOL_EXEC"], values["TOOL_SIGNED_IN"])
	}
	// A value whose line looks like a field's own ends where the marker says.
	out = "TOOL_NAME=Toy\n" + marker + "\nTOOL_BIN=toy\nTOOL_NAME=not a field\n" + marker + "\n"
	values = parseFields(out, marker)
	if got, want := values["TOOL_BIN"], "toy\nTOOL_NAME=not a field"; got != want {
		t.Errorf("a value with a line like a field's: %q, want %q", got, want)
	}
	if len(values) != 2 {
		t.Errorf("two fields, got %d: %q", len(values), values)
	}
}

func TestTagVar(t *testing.T) {
	for id, want := range map[string]string{"codex": "AVS_CODEX_TAG", "qwen-code": "AVS_QWEN_CODE_TAG"} {
		if got := tagVar(id); got != want {
			t.Errorf("tagVar(%s) = %s, want %s", id, got, want)
		}
	}
}

const profileOutbound = `{"exit":{"ipv4":"203.0.113.10","ipv6":"2001:db8::10"},"outbound":{"type":"vless","server":"exit.example","server_port":8443,"uuid":"u"}}`
const profileEndpoint = `{"exit":{"ipv4":"203.0.113.10"},"endpoint":{"type":"wireguard","peers":[{"address":"203.0.113.99","port":51820,"public_key":"k"}]}}`

func TestParseProfile(t *testing.T) {
	p, err := parseProfile([]byte(profileOutbound))
	if err != nil {
		t.Fatal(err)
	}
	if p.V4 != "203.0.113.10" || p.V6 != "2001:db8::10" || p.Host != "exit.example" || p.Port != "8443" {
		t.Errorf("outbound profile read as %+v", p)
	}
	p, err = parseProfile([]byte(profileEndpoint))
	if err != nil {
		t.Fatal(err)
	}
	if p.V6 != "" || p.Host != "203.0.113.99" || p.Port != "51820" {
		t.Errorf("endpoint profile read as %+v", p)
	}
	// The port defaults to 443 when the outbound does not say; a number is read
	// as it was written.
	p, err = parseProfile([]byte(`{"exit":{"ipv4":"203.0.113.10"},"outbound":{"server":"exit.example"}}`))
	if err != nil || p.Port != "443" {
		t.Errorf("the default port: %+v, %v", p, err)
	}
	for text, want := range map[string]string{
		"not json":                "the exit profile is damaged: not JSON.",
		`{"exit":{}}`:             "the exit profile is damaged: no exit.ipv4.",
		`{"exit":{"ipv4":"x"}}`:   "the exit profile is damaged: no server to reach.",
		`{"exit":{"ipv4":false}}`: "the exit profile is damaged: no exit.ipv4.",
	} {
		if _, err := parseProfile([]byte(text)); err == nil || err.Error() != want {
			t.Errorf("%s: %v, want %q", text, err, want)
		}
	}
}

// The last line with something in it, of what the health log printed: the
// start as `docker inspect` prints it, the output after it — and the empty
// line the template ends with dropped (#54).
func TestLastExitCheck(t *testing.T) {
	if got := lastExitCheck(nil); got != "" {
		t.Errorf("without a container: %q", got)
	}
	var c container
	c.State.Status = "running"
	c.State.Health = &struct {
		Status string
		Log    []struct {
			Start  string
			Output string
		}
	}{Status: "healthy"}
	c.State.Health.Log = []struct {
		Start  string
		Output string
	}{
		{"2026-12-02T10:00:00Z", "egress: the address seen is not the exit's\n  seen 203.0.113.9\n"},
		{"2026-12-02T10:00:30.5Z", "egress: ok"},
	}
	if want := "2026-12-02 10:00:30.5 +0000 UTC egress: ok"; lastExitCheck(&c) != want {
		t.Errorf("last exit check %q, want %q", lastExitCheck(&c), want)
	}
	c.State.Health.Log = c.State.Health.Log[:1]
	if want := "  seen 203.0.113.9"; lastExitCheck(&c) != want {
		t.Errorf("a multi-line output: %q, want %q", lastExitCheck(&c), want)
	}
	c.State.Health.Log[0].Output = "egress: ok\n"
	if want := "2026-12-02 10:00:00 +0000 UTC egress: ok"; lastExitCheck(&c) != want {
		t.Errorf("an output ending with a newline: %q, want %q", lastExitCheck(&c), want)
	}
}

func TestTunnelStateAndAge(t *testing.T) {
	if got := tunnelState(nil); got != "absent" {
		t.Errorf("no container: %q", got)
	}
	var c container
	if got := tunnelState(&c); got != "stopped" {
		t.Errorf("a container that does not run: %q", got)
	}
	started := time.Now().Add(-5 * time.Minute).Truncate(time.Second).UTC()
	c.State.Status, c.State.StartedAt = "running", started.Format(time.RFC3339Nano)
	if got := tunnelState(&c); got != "" {
		t.Errorf("running without a healthcheck: %q", got)
	}
	if age := tunnelAge(&c); age < 5*time.Minute || age > 6*time.Minute {
		t.Errorf("age %s, want about 5m", age)
	}
}

func TestTun0AndSqueeze(t *testing.T) {
	dev := "Inter-|   Receive                                                |  Transmit\n" +
		" face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed\n" +
		"    lo:       0       0    0    0    0     0          0         0        0       0    0    0    0     0       0          0\n" +
		"  tun0: 1572864      10    0    0    0     0          0         0   524288       8    0    0    0     0       0          0\n" +
		"  eth0:  262144      2    0    0    0     0          0         0   786432       9    0    0    0     0       0          0\n"
	if got, want := tun0From(dev), "received 1.5 MB, sent 0.5 MB"; got != want {
		t.Errorf("tun0 %q, want %q", got, want)
	}
	if got := tun0From("  eth0: 1 0 0 0 0 0 0 0 1 0 0 0 0 0 0 0\n"); got != "" {
		t.Errorf("no tun0: %q", got)
	}
	for text, want := range map[string]string{
		"Uid:\t590\t590\t590\nCapEff:\t0000000000000000\n": "Uid: 590 590 590 CapEff: 0000000000000000 ",
		"a \nb":    "a  b",
		"\t\t\n\t": "   ",
	} {
		if got := squeeze(text); got != want {
			t.Errorf("squeeze(%q) = %q, want %q", text, got, want)
		}
	}
}

func TestLinesAndWithV6(t *testing.T) {
	if got := lines("a\n\nb\n"); strings.Join(got, ",") != "a,b" {
		t.Errorf("lines: %q", got)
	}
	if withV6("") != "" || withV6("2001:db8::1") != ", 2001:db8::1" {
		t.Errorf("withV6: %q, %q", withV6(""), withV6("2001:db8::1"))
	}
}
