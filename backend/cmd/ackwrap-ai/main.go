package main

import (
	"context"
	"os"

	"github.com/ackwrap/ackrun/internal/aictl"
)

func main() {
	os.Exit(aictl.Run(context.Background(), os.Args[1:], os.Stdin, os.Stdout, os.Stderr))
}
