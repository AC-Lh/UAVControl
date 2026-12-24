//go:build windows

package main

import (
	"context"
	_ "embed"
	"fmt"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"time"
	"unsafe"

	"github.com/getlantern/systray"

	"hwm/internal/agent"
)

//go:embed assets/icon.ico
var trayIcon []byte

type trayOptions struct {
	LogFile string
	DataDir string
}

var (
	modShell32        = syscall.NewLazyDLL("shell32.dll")
	procShellExecuteW = modShell32.NewProc("ShellExecuteW")
	procIsUserAnAdmin = modShell32.NewProc("IsUserAnAdmin")

	modKernel32      = syscall.NewLazyDLL("kernel32.dll")
	procCreateMutexW = modKernel32.NewProc("CreateMutexW")
	procCloseHandle  = modKernel32.NewProc("CloseHandle")

	modUser32       = syscall.NewLazyDLL("user32.dll")
	procMessageBoxW = modUser32.NewProc("MessageBoxW")

	singleMu     uintptr
	singleMuLock sync.Mutex
)

const errorAlreadyExists = syscall.Errno(183)

func isAdmin() bool {
	r, _, _ := procIsUserAnAdmin.Call()
	return r != 0
}

func acquireSingleInstance() bool {
	singleMuLock.Lock()
	defer singleMuLock.Unlock()
	if singleMu != 0 {
		return true
	}
	name, _ := syscall.UTF16PtrFromString(`Local\HWM-Agent-SingleInstance`)
	h, _, err := procCreateMutexW.Call(0, 0, uintptr(unsafe.Pointer(name)))
	runtime.KeepAlive(name)
	if h == 0 {
		return true
	}
	if errno, ok := err.(syscall.Errno); ok && errno == errorAlreadyExists {
		procCloseHandle.Call(h)
		return false
	}
	singleMu = h
	return true
}

func releaseSingleInstance() {
	singleMuLock.Lock()
	defer singleMuLock.Unlock()
	if singleMu != 0 {
		procCloseHandle.Call(singleMu)
		singleMu = 0
	}
}

func messageBox(title, text string) {
	t, _ := syscall.UTF16PtrFromString(title)
	c, _ := syscall.UTF16PtrFromString(text)
	procMessageBoxW.Call(0, uintptr(unsafe.Pointer(c)), uintptr(unsafe.Pointer(t)), 0x40)
	runtime.KeepAlive(t)
	runtime.KeepAlive(c)
}

func quoteWinArg(arg string) string {
	if arg == "" {
		return `""`
	}
	if !strings.ContainsAny(arg, " \t\"") {
		return arg
	}
	return `"` + strings.ReplaceAll(arg, `"`, `\"`) + `"`
}

func restartElevated() error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	args := make([]string, 0, len(os.Args)-1)
	for _, a := range os.Args[1:] {
		args = append(args, quoteWinArg(a))
	}
	verb, _ := syscall.UTF16PtrFromString("runas")
	file, _ := syscall.UTF16PtrFromString(exe)
	params, _ := syscall.UTF16PtrFromString(strings.Join(args, " "))
	r, _, callErr := procShellExecuteW.Call(
		0,
		uintptr(unsafe.Pointer(verb)),
		uintptr(unsafe.Pointer(file)),
		uintptr(unsafe.Pointer(params)),
		0,
		1, // SW_SHOWNORMAL
	)
	runtime.KeepAlive(verb)
	runtime.KeepAlive(file)
	runtime.KeepAlive(params)
	if r <= 32 {
		return fmt.Errorf("ShellExecuteW 失败（%d）：%v", r, callErr)
	}
	return nil
}

func openPath(path string) {
	if path == "" {
		return
	}
	if _, err := os.Stat(path); err != nil {
		path = filepath.Dir(path)
	}
	_ = exec.Command("explorer.exe", path).Start()
}

func runTray(ag *agent.Agent, opts trayOptions) error {
	if !acquireSingleInstance() {
		messageBox("HWM Agent", "HWM Agent 已在运行，请查看系统托盘图标。")
		return nil
	}
	defer releaseSingleInstance()

	var (
		ctx    context.Context
		cancel context.CancelFunc
		done   chan struct{}
		ready  = make(chan struct{})
	)

	systray.Run(func() {
		systray.SetIcon(trayIcon)
		systray.SetTooltip("HWM Agent 正在启动…")

		admin := isAdmin()
		permText := "普通用户（服务控制需授权）"
		if admin {
			permText = "管理员（可执行服务控制）"
		}

		mStatus := systray.AddMenuItem("状态：启动中", "")
		mStatus.Disable()
		mNode := systray.AddMenuItem("节点：未注册", "")
		mNode.Disable()
		mPerm := systray.AddMenuItem("权限："+permText, "")
		mPerm.Disable()
		systray.AddSeparator()
		mElevate := systray.AddMenuItem("以管理员身份重启（授权服务控制）", "通过 Windows UAC 手动授权管理员权限")
		if admin {
			mElevate.Hide()
		}
		mLog := systray.AddMenuItem("打开日志", "")
		mData := systray.AddMenuItem("打开数据目录", "")
		systray.AddSeparator()
		mQuit := systray.AddMenuItem("退出", "")

		ctx, cancel = context.WithCancel(context.Background())
		done = make(chan struct{})
		go func() {
			defer close(done)
			if err := ag.Run(ctx); err != nil {
				slog.Default().Error("agent stopped", "err", err)
			}
		}()
		close(ready)

		go func() {
			ticker := time.NewTicker(time.Second)
			defer ticker.Stop()
			for {
				select {
				case <-ctx.Done():
					return
				case <-ticker.C:
					st := ag.Status()
					status := "离线"
					switch {
					case st.Pending:
						status = "等待管理员批准"
					case st.Online:
						status = "在线"
					case st.NodeID == "":
						status = "未注册"
					}
					nodeLabel := "未注册"
					if st.NodeID != "" {
						nodeLabel = st.NodeID
					}
					tip := "HWM Agent · " + status + "\n节点: " + nodeLabel + "\n权限: " + permText
					if st.LastError != "" && !st.Online && !st.Pending {
						tip += "\n" + st.LastError
					}
					systray.SetTooltip(tip)
					mStatus.SetTitle("状态：" + status)
					mNode.SetTitle("节点：" + nodeLabel)
					mPerm.SetTitle("权限：" + permText)
				}
			}
		}()

		go func() {
			for {
				select {
				case <-mElevate.ClickedCh:
					if isAdmin() {
						continue
					}
					releaseSingleInstance()
					if err := restartElevated(); err != nil {
						if !acquireSingleInstance() {
							cancel()
							systray.Quit()
							return
						}
						messageBox("HWM Agent 授权失败", err.Error())
						continue
					}
					cancel()
					systray.Quit()
					return
				case <-mLog.ClickedCh:
					openPath(opts.LogFile)
				case <-mData.ClickedCh:
					openPath(opts.DataDir)
				case <-mQuit.ClickedCh:
					cancel()
					systray.Quit()
					return
				}
			}
		}()
	}, func() {
		<-ready
		if cancel != nil {
			cancel()
		}
		if done != nil {
			select {
			case <-done:
			case <-time.After(3 * time.Second):
			}
		}
	})
	return nil
}
