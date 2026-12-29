//go:build !windows

package agent

import (
	"errors"
	"os/exec"
)

var errWindowsOnly = errors.New("HWM Agent 挂载程序与电源控制仅支持 Windows 主机")

func startProgramProcess(managedProgram) (*exec.Cmd, error) { return nil, errWindowsOnly }
func programProcessAlive(int, string) bool                 { return false }
func validateProgramExe(string, []string, string) error    { return errWindowsOnly }
func powerOS(string) error                                 { return errWindowsOnly }
