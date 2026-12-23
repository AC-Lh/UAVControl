//go:build !windows

package main

import "hwm/internal/agent"

type trayOptions struct {
	LogFile string
	DataDir string
}

func runTray(ag *agent.Agent, _ trayOptions) error {
	return runAgentDirect(ag)
}
