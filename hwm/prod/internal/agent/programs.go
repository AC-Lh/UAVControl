package agent

import (
	"context"
	"fmt"
	"math"
	"os/exec"
	"strings"
	"time"
)

// Windows 专用：Agent 直接挂载并托管 exe 子进程（启动/停止/重启/看护），不依赖系统服务。

const (
	managedProgramCooldown = 20 // 秒，自动纠正冷却，避免频繁重启
)

// managedProgram 是一条由服务端下发、Agent 直接托管的程序声明。
type managedProgram struct {
	Name          string `json:"name"`
	Label         string `json:"label"`
	Exe           string `json:"exe"`
	Args          string `json:"args"`
	WorkDir       string `json:"work_dir"`
	Desired       string `json:"desired"`
	RestartMode   string `json:"restart_policy"`
	Status        string `json:"status"`
	PID           int    `json:"pid"`
	StartedAt     int64  `json:"started_at"`
	LastAction    string `json:"last_action"`
	LastActionAt  int64  `json:"last_action_at"`
	LastResult    string `json:"last_result"`
	handle        *programHandle
}

type programHandle struct {
	cmd      *exec.Cmd
	pid      int
	started  int64
	exitCode int
}

// applyManagedPrograms 解析心跳响应下发的程序清单，保留旧项运行状态并终止已移除的托管进程。
// 返回 true 表示清单或配置有变化。
func (a *Agent) applyManagedPrograms(raw any) bool {
	cfg, ok := raw.(map[string]any)
	if !ok || cfg == nil {
		return false
	}
	auto := true
	if v, ok := cfg["auto_reconcile"].(bool); ok {
		auto = v
	}
	every := intFromAny(cfg["interval_sec"])
	if every < 5 {
		every = 10
	}
	if every > 300 {
		every = 300
	}
	arr, _ := cfg["manage"].([]any)

	a.mu.Lock()
	prev := make(map[string]managedProgram, len(a.managed))
	for _, item := range a.managed {
		prev[item.Name] = item
	}
	next := make([]managedProgram, 0, len(arr))
	seen := map[string]bool{}
	changed := len(arr) != len(a.managed) || a.managedAuto != auto || a.managedEvery != time.Duration(every)*time.Second
	var toStop []managedProgram
	for _, rawItem := range arr {
		m, _ := rawItem.(map[string]any)
		name := strings.TrimSpace(fmt.Sprint(m["name"]))
		if name == "" || seen[name] || !programNameLocalRe.MatchString(name) || protectedServices[name] {
			continue
		}
		seen[name] = true
		exe := strings.TrimSpace(fmt.Sprint(m["exe"]))
		if exe == "<nil>" || exe == "" {
			continue
		}
		desired := strings.TrimSpace(fmt.Sprint(m["desired"]))
		if desired != "running" && desired != "stopped" {
			desired = "running"
		}
		mode := strings.TrimSpace(fmt.Sprint(m["restart_policy"]))
		if mode != "always" && mode != "on-failure" && mode != "never" {
			mode = "always"
		}
		label := strings.TrimSpace(fmt.Sprint(m["label"]))
		if label == "" || label == "<nil>" {
			label = name
		}
		args := cleanOptional(fmt.Sprint(m["args"]))
		workDir := cleanOptional(fmt.Sprint(m["work_dir"]))
		item := managedProgram{
			Name: name, Label: label, Exe: exe, Args: args, WorkDir: workDir,
			Desired: desired, RestartMode: mode, Status: "unknown",
		}
		if old, ok := prev[name]; ok {
			item.Status = old.Status
			item.PID = old.PID
			item.StartedAt = old.StartedAt
			item.LastAction = old.LastAction
			item.LastActionAt = old.LastActionAt
			item.LastResult = old.LastResult
			item.handle = old.handle
			if old.Exe != exe || old.Args != args || old.WorkDir != workDir ||
				old.Desired != desired || old.RestartMode != mode {
				changed = true
				// 启动配置变化：终止旧进程，下一轮对账按新配置重启
				if old.handle != nil {
					toStop = append(toStop, old)
					item.handle = nil
					item.PID = 0
					item.Status = "stopped"
				}
			}
		} else {
			changed = true
		}
		next = append(next, item)
	}
	for name, old := range prev {
		if !seen[name] && old.handle != nil {
			toStop = append(toStop, old)
		}
	}
	a.managed = next
	a.managedAuto = auto
	a.managedEvery = time.Duration(every) * time.Second
	a.mu.Unlock()

	for _, old := range toStop {
		if old.handle != nil {
			killProcessTree(old.handle.pid)
		}
	}
	if changed {
		a.logger.Info("managed programs updated", "count", len(next), "auto", auto, "interval_sec", every)
	}
	return changed
}

func cleanOptional(s string) string {
	if s == "" || s == "<nil>" {
		return ""
	}
	return s
}

// programSnapshot 返回挂载程序运行状态快照，并附带进程树 CPU/内存占用，随心跳上报服务端。
func (a *Agent) programSnapshot() []map[string]any {
	a.mu.RLock()
	managed := append([]managedProgram(nil), a.managed...)
	procs := append([]map[string]any(nil), a.processesAll...)
	a.mu.RUnlock()

	type procStat struct {
		cpu, mem float64
	}
	stats := make(map[int]procStat, len(procs))
	children := make(map[int][]int)
	for _, raw := range procs {
		pid := intFromAny(raw["pid"])
		if pid <= 0 {
			continue
		}
		ppid := intFromAny(raw["ppid"])
		cpu, _ := raw["cpu_pct"].(float64)
		mem, _ := raw["mem_mb"].(float64)
		stats[pid] = procStat{cpu: cpu, mem: mem}
		if ppid > 0 && ppid != pid {
			children[ppid] = append(children[ppid], pid)
		}
	}

	out := make([]map[string]any, 0, len(managed))
	for _, item := range managed {
		cpu, mem, count := 0.0, 0.0, 0
		if item.PID > 0 {
			seen := map[int]bool{}
			queue := []int{item.PID}
			for len(queue) > 0 {
				cur := queue[0]
				queue = queue[1:]
				if seen[cur] {
					continue
				}
				seen[cur] = true
				st, ok := stats[cur]
				if !ok {
					continue
				}
				cpu += st.cpu
				mem += st.mem
				count++
				queue = append(queue, children[cur]...)
			}
		}
		out = append(out, map[string]any{
			"name": item.Name, "status": item.Status, "pid": item.PID,
			"started_at": item.StartedAt, "last_action": item.LastAction,
			"last_action_at": item.LastActionAt, "last_result": item.LastResult,
			"cpu_pct": math.Round(cpu*10) / 10, "mem_mb": math.Round(mem*10) / 10,
			"proc_count": count,
		})
	}
	return out
}

// reconcileLoop 周期性检查挂载程序的实际状态并按期望态纠正。
func (a *Agent) reconcileLoop(ctx context.Context) {
	var lastDone time.Time
	for {
		sleepCtx(ctx, time.Second)
		if ctx.Err() != nil {
			return
		}
		a.mu.RLock()
		every := a.managedEvery
		hasRules := len(a.managed) > 0
		a.mu.RUnlock()
		if !hasRules {
			lastDone = time.Time{}
			continue
		}
		if every <= 0 {
			every = 10 * time.Second
		}
		if !lastDone.IsZero() && time.Since(lastDone) < every {
			continue
		}
		a.reconcileManagedPrograms(ctx, false)
		lastDone = time.Now()
	}
}

// probeManagedProgram 探测单条程序的真实运行状态（校验 PID 与 exe 路径）。
func (a *Agent) probeManagedProgram(prog managedProgram) string {
	if prog.handle != nil && prog.PID > 0 {
		if programProcessAlive(prog.PID, prog.Exe) {
			return "running"
		}
		if prog.handle.exitCode != 0 {
			return "failed"
		}
		return "stopped"
	}
	return "stopped"
}

// startManagedProgram 校验白名单后拉起托管程序并记录进程句柄。
func (a *Agent) startManagedProgram(name string) (bool, string) {
	a.mu.RLock()
	var prog managedProgram
	found := false
	for _, item := range a.managed {
		if item.Name == name {
			prog = item
			found = true
			break
		}
	}
	roots := append([]string(nil), a.cfg.AllowedRoots...)
	dataDir := a.cfg.DataDir
	a.mu.RUnlock()
	if !found {
		return false, "程序不在挂载清单中"
	}
	if err := validateProgramExe(prog.Exe, roots, dataDir); err != nil {
		a.recordProgramResult(name, "failed", "start", "路径白名单拒绝: "+err.Error())
		return false, err.Error()
	}
	if prog.handle != nil && programProcessAlive(prog.handle.pid, prog.Exe) {
		return true, "程序已在运行"
	}
	cmd, err := startProgramProcess(prog)
	if err != nil {
		msg := "启动失败: " + err.Error()
		a.recordProgramResult(name, "failed", "start", msg)
		return false, msg
	}
	pid := cmd.Process.Pid
	started := time.Now().Unix()
	a.mu.Lock()
	for i := range a.managed {
		if a.managed[i].Name == name {
			a.managed[i].Status = "running"
			a.managed[i].PID = pid
			a.managed[i].StartedAt = started
			a.managed[i].LastAction = "start"
			a.managed[i].LastActionAt = started
			a.managed[i].LastResult = "已启动"
			a.managed[i].handle = &programHandle{cmd: cmd, pid: pid, started: started}
			break
		}
	}
	a.mu.Unlock()
	go func() {
		err := cmd.Wait()
		code := 0
		if err != nil {
			code = 1
			if ee, ok := err.(*exec.ExitError); ok {
				code = ee.ExitCode()
			}
		}
		a.onProgramExited(name, pid, code)
	}()
	return true, fmt.Sprintf("已启动 PID=%d", pid)
}

func (a *Agent) onProgramExited(name string, pid, exitCode int) {
	a.mu.Lock()
	defer a.mu.Unlock()
	for i := range a.managed {
		if a.managed[i].Name != name {
			continue
		}
		h := a.managed[i].handle
		if h == nil || h.pid != pid {
			return // 已被重启或替换，忽略旧进程退出事件
		}
		h.exitCode = exitCode
		a.managed[i].handle = h
		a.managed[i].PID = 0
		a.managed[i].Status = "stopped"
		if exitCode != 0 {
			a.managed[i].Status = "failed"
			a.managed[i].LastResult = fmt.Sprintf("异常退出，退出码 %d", exitCode)
		}
		return
	}
}

// stopManagedProgram 终止托管程序及其子进程树。
func (a *Agent) stopManagedProgram(name string) (bool, string) {
	a.mu.RLock()
	var prog managedProgram
	found := false
	for _, item := range a.managed {
		if item.Name == name {
			prog = item
			found = true
			break
		}
	}
	a.mu.RUnlock()
	if !found {
		return false, "程序不在挂载清单中"
	}
	if prog.handle != nil && programProcessAlive(prog.handle.pid, prog.Exe) {
		killProcessTree(prog.handle.pid)
		// 等待进程退出，最多 5 秒；不重复调用 cmd.Wait，避免与 onProgramExited 竞态
		deadline := time.Now().Add(5 * time.Second)
		for time.Now().Before(deadline) {
			if !programProcessAlive(prog.handle.pid, prog.Exe) {
				break
			}
			sleepCtx(context.Background(), 100*time.Millisecond)
		}
	}
	a.recordProgramResult(name, "stopped", "stop", "已停止")
	return true, "已停止"
}

func (a *Agent) recordProgramResult(name, status, action, result string) {
	now := time.Now().Unix()
	a.mu.Lock()
	defer a.mu.Unlock()
	for i := range a.managed {
		if a.managed[i].Name != name {
			continue
		}
		a.managed[i].Status = status
		a.managed[i].LastAction = action
		a.managed[i].LastActionAt = now
		a.managed[i].LastResult = result
		if status == "stopped" || status == "failed" {
			a.managed[i].PID = 0
			a.managed[i].handle = nil
		}
		return
	}
}

// applyProgramAction 执行单条程序的 start/stop/restart，串行化以避免并发拉起。
func (a *Agent) applyProgramAction(name, action string) (bool, string) {
	a.reconcileMu.Lock()
	defer a.reconcileMu.Unlock()
	switch action {
	case "start":
		return a.startManagedProgram(name)
	case "stop":
		return a.stopManagedProgram(name)
	case "restart":
		ok, msg := a.stopManagedProgram(name)
		if !ok {
			return false, msg
		}
		return a.startManagedProgram(name)
	default:
		return false, "非法动作"
	}
}

// reconcileManagedPrograms 比对实际状态与期望态，必要时执行启停并返回统计。
func (a *Agent) reconcileManagedPrograms(ctx context.Context, force bool) (checked, actions, failures int, details []string) {
	a.reconcileMu.Lock()
	defer a.reconcileMu.Unlock()

	a.mu.RLock()
	rules := append([]managedProgram(nil), a.managed...)
	auto := a.managedAuto
	a.mu.RUnlock()
	if len(rules) == 0 {
		return 0, 0, 0, nil
	}

	now := time.Now().Unix()
	type outcome struct {
		status   string
		action   string
		actionAt int64
		result   string
	}
	results := make(map[string]outcome, len(rules))
	for _, item := range rules {
		if ctx.Err() != nil {
			return checked, actions, failures, details
		}
		status := a.probeManagedProgram(item)
		checked++
		action := ""
		if auto || force {
			action = chooseProgramAction(item.Desired, status, item.RestartMode, force)
			if action != "" && !force && now-item.LastActionAt < managedProgramCooldown {
				action = ""
			}
		}
		if action == "" {
			a.mu.Lock()
			for i := range a.managed {
				if a.managed[i].Name == item.Name && a.managed[i].Status != status {
					a.managed[i].Status = status
				}
			}
			a.mu.Unlock()
			results[item.Name] = outcome{status: status}
			continue
		}
		var ok bool
		var msg string
		switch action {
		case "start":
			ok, msg = a.startManagedProgram(item.Name)
		case "stop":
			ok, msg = a.stopManagedProgram(item.Name)
		}
		actions++
		res := outcome{action: action, actionAt: now}
		if ok {
			res.status = map[string]string{"start": "running", "stop": "stopped"}[action]
			res.result = "已" + programActionLabel(action)
		} else {
			res.status = "failed"
			res.result = action + " 失败: " + msg
			failures++
		}
		results[item.Name] = res
		details = append(details, item.Name+" "+res.result)
	}
	for name, res := range results {
		if res.action != "" {
			a.recordProgramResult(name, res.status, res.action, res.result)
			// recordProgramResult 会把 stopped 的 PID 清零，running 的 PID 在 startManagedProgram 内已写入
		}
	}
	return checked, actions, failures, details
}

func programActionLabel(action string) string {
	switch action {
	case "start":
		return "启动"
	case "stop":
		return "停止"
	case "restart":
		return "重启"
	default:
		return action
	}
}

// chooseProgramAction 依据期望态、实际态与重启策略决定是否干预；手动巡检忽略 restart_policy。
func chooseProgramAction(desired, status, mode string, force bool) string {
	if !force && mode == "never" {
		return ""
	}
	if desired == "running" {
		switch status {
		case "failed":
			if force || mode == "always" || mode == "on-failure" {
				return "start"
			}
		case "stopped":
			if force || mode == "always" {
				return "start"
			}
		}
		return ""
	}
	if desired == "stopped" && status == "running" && (force || mode == "always") {
		return "stop"
	}
	return ""
}

func (a *Agent) handleProgramAction(ctx context.Context, taskID int64, payload map[string]any) {
	name := strings.TrimSpace(fmt.Sprint(payload["name"]))
	action := strings.TrimSpace(fmt.Sprint(payload["action"]))
	ok, detail := a.applyProgramAction(name, action)
	status := "succeeded"
	if !ok {
		status = "failed"
	}
	_, _ = a.doJSON(ctx, httpMethodPost, "/api/v1/agent/task-result", map[string]any{
		"task_id": taskID, "status": status, "detail": detail,
	}, nil)
}

func (a *Agent) handleProgramReconcile(ctx context.Context, taskID int64) {
	checked, actions, failures, details := a.reconcileManagedPrograms(ctx, true)
	status := "succeeded"
	if failures > 0 {
		status = "failed"
	}
	msg := fmt.Sprintf("巡检 %d 个挂载程序，纠正 %d 个，失败 %d 个", checked, actions, failures)
	if len(details) > 0 {
		msg += "：" + strings.Join(details, "；")
	}
	if len(msg) > 480 {
		msg = msg[:480]
	}
	_, _ = a.doJSON(ctx, httpMethodPost, "/api/v1/agent/task-result", map[string]any{
		"task_id": taskID, "status": status, "detail": msg,
	}, nil)
}

func (a *Agent) handlePowerAction(ctx context.Context, taskID int64, payload map[string]any) {
	action := strings.TrimSpace(fmt.Sprint(payload["action"]))
	err := powerOS(action)
	status, detail := "succeeded", "已下发 "+action+" 指令，主机将在 10 秒后执行"
	if err != nil {
		status, detail = "failed", err.Error()
	}
	_, _ = a.doJSON(ctx, httpMethodPost, "/api/v1/agent/task-result", map[string]any{
		"task_id": taskID, "status": status, "detail": detail,
	}, nil)
}

// programTaskResult 将任务结果写入电源事件表由服务端处理；这里仅保留公共常量避免循环导入。
const httpMethodPost = "POST"

func splitProgramArgs(s string) []string {
	var out []string
	var buf strings.Builder
	inQuote := false
	started := false
	for i := 0; i < len(s); i++ {
		c := s[i]
		switch {
		case c == '\\' && i+1 < len(s) && s[i+1] == '"':
			buf.WriteByte('"')
			i++
			started = true
		case c == '"':
			inQuote = !inQuote
			started = true
		case (c == ' ' || c == '\t') && !inQuote:
			if started {
				out = append(out, buf.String())
				buf.Reset()
				started = false
			}
		default:
			buf.WriteByte(c)
			started = true
		}
	}
	if started {
		out = append(out, buf.String())
	}
	return out
}

