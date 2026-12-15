// avs-go is the launcher in Go (#31): the shell launcher's contract, command
// by command, until it passes the shell launcher's tests unchanged (#34) and
// takes its place. It answers `status`, `doctor` and `down`, and starts a
// session — `run`, `exec`, `shell`; everything else stays with
// agent-vpn-sandbox.
package main

import (
	"fmt"
	"os"
	"strconv"

	"github.com/abdulovia/agent-vpn-sandbox/internal/launcher"
)

func main() {
	s, err := launcher.Open()
	if err != nil {
		fail(err)
	}
	args := os.Args[1:]
	var command string
	if len(args) > 0 {
		command, args = args[0], args[1:]
	}
	var out string
	code := 0
	switch command {
	case "", "-h", "--help", "help":
		fmt.Print(usage)
		os.Exit(0)
	case "stop-after":
		// The detached helper of an idle timeout (session.go); not for a person.
		minutes := 0
		if len(args) > 0 {
			minutes, _ = strconv.Atoi(args[0])
		}
		err = s.StopAfter(minutes)
	case "down":
		out, err = s.Down()
	case "status", "doctor", "run", "exec", "shell":
		var d *launcher.Definition
		if d, args, err = s.ToolOf(args); err == nil {
			switch command {
			case "status":
				out, err = s.Status(d)
			case "doctor":
				out, code, err = s.Doctor(d)
			default:
				code, err = s.SessionCommand(command, d, args)
			}
		}
	default:
		err = fmt.Errorf("unknown command: %s (the shell launcher, agent-vpn-sandbox, has the rest)", command)
	}
	if err != nil {
		fail(err)
	}
	fmt.Print(out)
	os.Exit(code)
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "avs-go:", err)
	os.Exit(1)
}

const usage = `usage: avs-go [TOOL] [args…]          run a tool here; the project is the current directory
       avs-go run TOOL [args…]          the same, explicit
       avs-go exec TOOL "prompt"       one prompt in, the answer out
       avs-go shell [-c CMD]           an ordinary shell inside the sandbox, in this directory
       avs-go status [TOOL]            Docker, images, profile, tunnel, sessions, account
       avs-go doctor [TOOL]            what is missing, in order
       avs-go down                     the sandbox's containers away

The launcher in Go (docs/decisions/0001-the-launcher-in-go.md): a session, and
what a person asks of the sandbox's state. The shell launcher,
agent-vpn-sandbox, has the rest: sign-in, verify, the profile, the tools.`
