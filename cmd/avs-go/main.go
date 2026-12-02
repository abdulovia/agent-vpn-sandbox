// avs-go is the launcher in Go (#31): the shell launcher's contract, command
// by command, until it passes the shell launcher's tests unchanged (#34) and
// takes its place. Today it answers `status`, `doctor` and `down`; everything
// else stays with agent-vpn-sandbox.
package main

import (
	"fmt"
	"os"

	"github.com/abdulovia/agent-vpn-sandbox/internal/launcher"
)

func main() {
	s, err := launcher.Open()
	if err != nil {
		fmt.Fprintln(os.Stderr, "avs-go:", err)
		os.Exit(1)
	}
	args := os.Args[1:]
	var command string
	if len(args) > 0 {
		command, args = args[0], args[1:]
	}
	tool := ""
	if len(args) > 0 {
		tool = args[0]
	}
	var out string
	code := 0
	switch command {
	case "status":
		if tool == "" {
			tool = s.DefaultTool()
		}
		out, err = s.Status(tool)
	case "doctor":
		if tool == "" {
			tool = s.DefaultTool()
		}
		out, code, err = s.Doctor(tool)
	case "down":
		out, err = s.Down()
	case "", "-h", "--help", "help":
		fmt.Println(usage)
		os.Exit(0)
	default:
		err = fmt.Errorf("unknown command: %s (the shell launcher, agent-vpn-sandbox, has the rest)", command)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "avs-go:", err)
		os.Exit(1)
	}
	fmt.Print(out)
	os.Exit(code)
}

const usage = `usage: avs-go status [TOOL]
       avs-go doctor [TOOL]
       avs-go down

The launcher in Go, command by command (docs/decisions/0001-the-launcher-in-go.md).
The shell launcher, agent-vpn-sandbox, answers everything else.`
