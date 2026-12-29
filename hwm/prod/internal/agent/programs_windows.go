//go:build windows

package agent

import (
	"fmt"
	"io"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/shirou/gopsutil/v4/process"
)

// startProgramProcess 以独立进程组拉起一个 Agent 挂载的 Windows 程序，不弹控制台窗口。
func startProgramProcess(prog managedProgram) (*exec.Cmd, error) {
	cmd := exec.Command(prog.Exe, splitProgramArgs(prog.Args)...)
	if prog.WorkDir != "" {
		cmd.Dir = prog.WorkDir
	}
	const createNoWindow = 0x08000000 // Windows CREATE_NO_WINDOW
	cmd.SysProcAttr = &syscall.SysProcAttr{
		CreationFlags: syscall.CREATE_NEW_PROCESS_GROUP | createNoWindow,
	}
	cmd.Stdin = nil
	cmd.Stdout = io.Discard
	cmd.Stderr = io.Discard
	if err := cmd.Start(); err != nil {
		return nil, err
	}
	return cmd, nil
}

// programProcessAlive 校验 PID 存活且可执行映像路径与程序清单一致，防止 PID 复用误判。
func programProcessAlive(pid int, exe string) bool {
	if pid <= 0 {
		return false
	}
	p, err := process.NewProcess(int32(pid))
	if err != nil {
		return false
	}
	running, err := p.IsRunning()
	if err != nil || !running {
		return false
	}
	actual, err := p.Exe()
	if err != nil || actual == "" {
		return false
	}
	return strings.EqualFold(filepath.Clean(actual), filepath.Clean(exe))
}

// validateProgramExe 校验挂载程序位于 Agent 允许目录白名单内，且不在 Agent 自身数据目录中。
func validateProgramExe(exe string, allowedRoots []string, dataDir string) error {
	if !filepath.IsAbs(exe) {
		return fmt.Errorf("挂载程序必须使用 Windows 绝对路径: %s", exe)
	}
	clean := filepath.Clean(exe)
	if dataDir != "" {
		root := strings.ToLower(filepath.Clean(dataDir)) + string(filepath.Separator)
		if strings.HasPrefix(strings.ToLower(clean), root) {
			return fmt.Errorf("禁止挂载 Agent 数据目录内的程序: %s", exe)
		}
	}
	for _, r := range allowedRoots {
		root := strings.ToLower(filepath.Clean(r))
		if strings.HasPrefix(strings.ToLower(clean), root+string(filepath.Separator)) {
			return nil
		}
	}
	return fmt.Errorf("挂载程序不在 HWM_ALLOWED_ROOTS 白名单内: %s", exe)
}

// powerOS 执行 Windows 关机或重启；/t 10 留出时间让 Agent 回报任务结果。
func powerOS(action string) error {
	var flag, label string
	switch action {
	case "shutdown":
		flag, label = "/s", "HWM管理端远程关机"
	case "reboot":
		flag, label = "/r", "HWM管理端远程重启"
	default:
		return fmt.Errorf("不支持的电源动作: %s", action)
	}
	cmd := exec.Command("shutdown", flag, "/t", "10", "/f", "/c", label)
	out, err := cmd.CombinedOutput()
	if err != nil {
		msg := strings.TrimSpace(string(out))
		if msg == "" {
			msg = err.Error()
		}
		return fmt.Errorf("执行 shutdown %s 失败（需管理员权限）: %s", flag, msg)
	}
	return nil
}
