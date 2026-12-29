package store

import (
	"encoding/json"
	"fmt"
	"regexp"
	"strings"

	"hwm/internal/wol"
)

// Windows 专用：Agent 直接托管 exe 子进程。不再使用 systemd / Windows 系统服务模型。

const (
	managedProgramMaxItems        = 50
	managedProgramDefaultInterval = 10
	managedProgramMinInterval     = 5
	managedProgramMaxInterval     = 300
)

var (
	programNameRe = regexp.MustCompile(`^[A-Za-z0-9_.@-]{1,64}$`)
	windowsExeRe  = regexp.MustCompile(`(?i)^[A-Za-z]:\\(?:[^<>:"|?*\x00-\x1f\\]+\\)*[^<>:"|?*\x00-\x1f\\]+\.exe$`)
	windowsDirRe  = regexp.MustCompile(`(?i)^[A-Za-z]:\\(?:[^<>:"|?*\x00-\x1f\\]+\\)+[^<>:"|?*\x00-\x1f\\]*$`)
	windowsPathRe = regexp.MustCompile(`(?i)^[A-Za-z]:\\[^<>:"|?*\x00-\x1f]+$`)
	uploadNameRe  = regexp.MustCompile(`(?i)^[^<>:"/\\|?*\x00-\x1f]+\.exe$`)
)

// 禁止作为挂载程序直接拉起的解释器与系统宿主，防止绕过命令安全门禁。
var forbiddenProgramExe = map[string]bool{
	"powershell.exe": true, "pwsh.exe": true, "cmd.exe": true,
	"bash.exe": true, "sh.exe": true, "wscript.exe": true,
	"cscript.exe": true, "mshta.exe": true, "rundll32.exe": true,
	"reg.exe": true, "sc.exe": true, "net.exe": true, "wmic.exe": true,
	"hwm-agent.exe": true, "hwm-console.exe": true, "hwm-server.exe": true,
}

// ManagedProgram 是某台 Windows 主机上由 Agent 挂载托管的一条程序声明。
type ManagedProgram struct {
	Name          string  `json:"name"`
	Label         string  `json:"label"`
	Exe           string  `json:"exe"`
	Args          string  `json:"args"`
	WorkDir       string  `json:"work_dir"`
	Desired       string  `json:"desired"`
	RestartPolicy string  `json:"restart_policy"`
	ConfigPath    string  `json:"config_path,omitempty"`
	Status        string  `json:"status,omitempty"`
	PID           int     `json:"pid,omitempty"`
	StartedAt     int64   `json:"started_at,omitempty"`
	LastAction    string  `json:"last_action,omitempty"`
	LastActionAt  int64   `json:"last_action_at,omitempty"`
	LastResult    string  `json:"last_result,omitempty"`
	CPUPct        float64 `json:"cpu_pct"`
	MemMB         float64 `json:"mem_mb"`
}

// NodeProgramsConfig 是下发给 Agent 的节点级挂载程序清单。
type NodeProgramsConfig struct {
	AutoReconcile bool
	IntervalSec   int
	Manage        []ManagedProgram
}

// NodeProgramsConfig 读取节点挂载程序配置，无记录时返回默认值。
func (s *Store) NodeProgramsConfig(nodeID string) (NodeProgramsConfig, error) {
	out := NodeProgramsConfig{AutoReconcile: true, IntervalSec: managedProgramDefaultInterval, Manage: []ManagedProgram{}}
	var auto bool
	var interval int
	if err := s.DB.QueryRow(`SELECT auto_reconcile,interval_sec FROM node_service_config WHERE node_id=$1`, nodeID).Scan(&auto, &interval); err == nil {
		out.AutoReconcile = auto
		out.IntervalSec = clampInterval(interval)
	}
	rows, err := queryMapsDB(s.DB, `SELECT name,label,exe,args,work_dir,desired,restart_policy,config_path,
		status,pid,started_at,last_action,last_action_at,last_result,cpu_pct,mem_mb
		FROM managed_programs WHERE node_id=$1 ORDER BY name`, nodeID)
	if err != nil {
		return out, err
	}
	for _, r := range rows {
		out.Manage = append(out.Manage, ManagedProgram{
			Name:          asString(r["name"]),
			Label:         asString(r["label"]),
			Exe:           asString(r["exe"]),
			Args:          asString(r["args"]),
			WorkDir:       asString(r["work_dir"]),
			Desired:       normalizeDesired(asString(r["desired"])),
			RestartPolicy: normalizeRestartPolicy(asString(r["restart_policy"])),
			ConfigPath:    asString(r["config_path"]),
			Status:        asString(r["status"]),
			PID:           toIntVal(r["pid"], 0),
			StartedAt:     int64(toIntVal(r["started_at"], 0)),
			LastAction:    asString(r["last_action"]),
			LastActionAt:  int64(toIntVal(r["last_action_at"], 0)),
			LastResult:    asString(r["last_result"]),
			CPUPct:        asFloat(r["cpu_pct"]),
			MemMB:         asFloat(r["mem_mb"]),
		})
	}
	return out, nil
}

// ProgramsPut 整体替换某节点的挂载程序清单并写入审计。
func (s *Store) ProgramsPut(nodeID string, body map[string]any, actor string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT name,os FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if osName := strings.ToLower(asString(node["os"])); strings.Contains(osName, "linux") || strings.Contains(osName, "darwin") {
		return nil, Err(400, "WINDOWS_ONLY", "该管理端仅支持 Windows 主机")
	}
	auto := body["auto_reconcile"] != false
	interval := toIntVal(body["interval_sec"], managedProgramDefaultInterval)
	if interval < managedProgramMinInterval || interval > managedProgramMaxInterval {
		return nil, Err(400, "BAD_INTERVAL", fmt.Sprintf("巡检周期必须在 %d–%d 秒之间", managedProgramMinInterval, managedProgramMaxInterval))
	}
	rawList, ok := body["manage"].([]any)
	if !ok && body["manage"] != nil {
		return nil, Err(400, "BAD_MANAGE", "manage 必须是对象数组")
	}
	if len(rawList) > managedProgramMaxItems {
		return nil, Err(400, "TOO_MANY_PROGRAMS", fmt.Sprintf("挂载程序最多 %d 个", managedProgramMaxItems))
	}
	items := make([]ManagedProgram, 0, len(rawList))
	seen := make(map[string]bool, len(rawList))
	for idx, raw := range rawList {
		m, ok := raw.(map[string]any)
		if !ok {
			return nil, Err(400, "BAD_MANAGE", fmt.Sprintf("第 %d 项必须是对象", idx+1))
		}
		item, err := parseProgramItem(m, idx+1)
		if err != nil {
			return nil, err
		}
		if seen[item.Name] {
			return nil, Err(400, "DUPLICATE_PROGRAM", "程序标识重复: "+item.Name)
		}
		seen[item.Name] = true
		items = append(items, item)
	}
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`INSERT INTO node_service_config(node_id,auto_reconcile,interval_sec,updated_at)
		VALUES($1,$2,$3,now())
		ON CONFLICT(node_id) DO UPDATE SET auto_reconcile=excluded.auto_reconcile,interval_sec=excluded.interval_sec,updated_at=now()`,
		nodeID, auto, interval); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(`DELETE FROM managed_programs WHERE node_id=$1`, nodeID); err != nil {
		return nil, err
	}
	for _, item := range items {
		if _, err := tx.Exec(`INSERT INTO managed_programs(node_id,name,label,exe,args,work_dir,desired,restart_policy,config_path,status,updated_at)
			VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,'unknown',now())`,
			nodeID, item.Name, item.Label, item.Exe, item.Args, item.WorkDir, item.Desired, item.RestartPolicy, item.ConfigPath); err != nil {
			return nil, err
		}
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	detail, _ := json.Marshal(map[string]any{"auto_reconcile": auto, "interval_sec": interval, "count": len(items)})
	s.auditBestEffort(actor, "program.config", asString(node["name"]), "ok", string(detail))
	return map[string]any{
		"ok": true, "node_id": nodeID, "auto_reconcile": auto,
		"interval_sec": interval, "count": len(items),
	}, nil
}

func filepathBase(p string) string {
	idx := strings.LastIndexAny(p, `/\`)
	if idx < 0 {
		return p
	}
	return p[idx+1:]
}

// parseProgramItem 校验并规范化一条挂载程序定义（手工添加与上传安装共用）。
func parseProgramItem(m map[string]any, idx int) (ManagedProgram, error) {
	var item ManagedProgram
	name := strings.TrimSpace(asString(m["name"]))
	if !programNameRe.MatchString(name) || ProtectedServices[name] {
		return item, Err(400, "BAD_PROGRAM_NAME", fmt.Sprintf("第 %d 项程序标识不合法", idx))
	}
	exe := strings.TrimSpace(asString(m["exe"]))
	if !windowsExeRe.MatchString(exe) || strings.Contains(exe, "..") {
		return item, Err(400, "BAD_PROGRAM_EXE", fmt.Sprintf("第 %d 项必须是合法的 Windows .exe 绝对路径", idx))
	}
	base := strings.ToLower(filepathBase(exe))
	if forbiddenProgramExe[base] {
		return item, Err(403, "FORBIDDEN_PROGRAM_EXE", fmt.Sprintf("第 %d 项禁止挂载解释器或管理端自身程序: %s", idx, base))
	}
	args := sanitizeText(asString(m["args"]), 1024)
	if strings.ContainsRune(args, 0) {
		return item, Err(400, "BAD_PROGRAM_ARGS", "启动参数含非法字符")
	}
	workDir := strings.TrimSpace(asString(m["work_dir"]))
	if workDir != "" && (!windowsDirRe.MatchString(workDir) || strings.Contains(workDir, "..")) {
		return item, Err(400, "BAD_WORK_DIR", fmt.Sprintf("第 %d 项工作目录必须是合法的 Windows 绝对路径", idx))
	}
	configPath := strings.TrimSpace(asString(m["config_path"]))
	if configPath != "" {
		if len(configPath) > 512 || strings.Contains(configPath, "..") || !windowsPathRe.MatchString(configPath) {
			return item, Err(400, "BAD_CONFIG_PATH", fmt.Sprintf("第 %d 项配置文件路径必须是合法的 Windows 绝对路径", idx))
		}
	}
	desired := asString(m["desired"])
	if desired != "running" && desired != "stopped" {
		return item, Err(400, "BAD_DESIRED", fmt.Sprintf("第 %d 项期望状态必须是 running/stopped", idx))
	}
	policy := asString(m["restart_policy"])
	if policy != "always" && policy != "on-failure" && policy != "never" {
		return item, Err(400, "BAD_RESTART_POLICY", fmt.Sprintf("第 %d 项重启策略必须是 always/on-failure/never", idx))
	}
	label := sanitizeText(strings.TrimSpace(asString(m["label"])), 64)
	if label == "" {
		label = name
	}
	item = ManagedProgram{
		Name: name, Label: label, Exe: exe, Args: args, WorkDir: workDir,
		Desired: desired, RestartPolicy: policy, ConfigPath: configPath,
	}
	return item, nil
}

// ProgramUploadTarget 计算上传安装的目标 exe 路径：<第一个 allowed_root>\<程序标识>\<文件名>。
func (s *Store) ProgramUploadTarget(nodeID, name, fileName string) (string, error) {
	name = strings.TrimSpace(name)
	fileName = strings.TrimSpace(fileName)
	if !programNameRe.MatchString(name) || ProtectedServices[name] {
		return "", Err(400, "BAD_PROGRAM_NAME", "程序标识只能包含字母、数字、点、下划线、@ 与连字符（最长 64）")
	}
	if !uploadNameRe.MatchString(fileName) || strings.Contains(fileName, "..") {
		return "", Err(400, "BAD_UPLOAD_NAME", "上传文件必须是合法的 .exe 文件名")
	}
	if strings.Contains(strings.ToLower(fileName), "hwm-agent") {
		return "", Err(403, "FORBIDDEN_PROGRAM_EXE", "禁止挂载 Agent 自身程序")
	}
	node, err := queryOneMap(s.DB, `SELECT name,status,allowed_roots FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return "", err
	}
	if node == nil {
		return "", Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if asString(node["status"]) != "online" {
		return "", Err(409, "NODE_OFFLINE", "节点不在线，无法上传并安装挂载程序")
	}
	var roots []string
	_ = json.Unmarshal([]byte(asString(node["allowed_roots"])), &roots)
	root := ""
	for _, r := range roots {
		if strings.TrimSpace(r) != "" {
			root = strings.TrimSpace(r)
			break
		}
	}
	if root == "" {
		return "", Err(409, "NO_ALLOWED_ROOT", "节点尚未上报允许根目录（HWM_ALLOWED_ROOTS），无法上传程序")
	}
	driveOK := len(root) >= 3 && ((root[0] >= 'A' && root[0] <= 'Z') || (root[0] >= 'a' && root[0] <= 'z')) &&
		root[1] == ':' && (root[2] == '\\' || root[2] == '/')
	if !driveOK && !strings.HasPrefix(root, `/`) {
		return "", Err(409, "BAD_ALLOWED_ROOT", "节点允许根目录不是合法的 Windows 绝对路径: "+root)
	}
	exe := strings.TrimRight(root, `\/`) + `\` + name + `\` + fileName
	if !windowsExeRe.MatchString(exe) || len(exe) > 1024 {
		return "", Err(400, "BAD_PROGRAM_EXE", "目标 exe 路径不合法")
	}
	return exe, nil
}

// ProgramInstall 登记一个由管理端上传 exe 的新挂载程序，并创建 Agent 安装任务。
// item.Exe 为服务端计算出的目标绝对路径（位于节点 allowed_roots 内）；
// artifactSha 指向服务端制品库，Agent 通过任务拉取并校验 SHA-256 后原子落盘。
func (s *Store) ProgramInstall(nodeID string, body map[string]any, artifactSha string, actor string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT name,status,os FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if asString(node["status"]) != "online" {
		return nil, Err(409, "NODE_OFFLINE", "节点不在线，无法上传并安装挂载程序")
	}
	item, err := parseProgramItem(body, 1)
	if err != nil {
		return nil, err
	}
	cur, err := s.NodeProgramsConfig(nodeID)
	if err != nil {
		return nil, err
	}
	if len(cur.Manage) >= managedProgramMaxItems {
		return nil, Err(400, "TOO_MANY_PROGRAMS", fmt.Sprintf("挂载程序最多 %d 个", managedProgramMaxItems))
	}
	for _, existing := range cur.Manage {
		if existing.Name == item.Name {
			return nil, Err(409, "DUPLICATE_PROGRAM", "程序标识已存在: "+item.Name)
		}
	}
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`INSERT INTO managed_programs(node_id,name,label,exe,args,work_dir,desired,restart_policy,config_path,status,updated_at)
		VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,'installing',now())`,
		nodeID, item.Name, item.Label, item.Exe, item.Args, item.WorkDir, item.Desired, item.RestartPolicy, item.ConfigPath); err != nil {
		return nil, err
	}
	payload, _ := json.Marshal(map[string]any{
		"name": item.Name, "artifact_sha256": artifactSha,
		"dest_path": item.Exe, "file_name": filepathBase(item.Exe),
	})
	var taskID int64
	if err := tx.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'program_install',$2,now()) RETURNING id`,
		nodeID, string(payload)).Scan(&taskID); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "program.install", asString(node["name"])+"/"+item.Name, "ok",
		fmt.Sprintf("exe=%s sha256=%s task=%d", item.Exe, artifactSha, taskID))
	return map[string]any{
		"ok": true, "node_id": nodeID, "name": item.Name, "exe": item.Exe,
		"task_id": taskID, "artifact_sha256": artifactSha, "status": "pending",
	}, nil
}

// ProgramAction 为指定挂载程序下发 start/stop/restart 任务。
func (s *Store) ProgramAction(nodeID, name, action, actor string) (map[string]any, error) {
	if action != "start" && action != "stop" && action != "restart" {
		return nil, Err(400, "BAD_REQUEST", "action 必须是 start/stop/restart")
	}
	if !programNameRe.MatchString(name) {
		return nil, Err(400, "BAD_PROGRAM_NAME", "非法程序标识")
	}
	node, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if asString(node["status"]) != "online" {
		return nil, Err(409, "NODE_OFFLINE", "节点不在线，无法操作挂载程序")
	}
	cfg, _, _, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	if downlinkDisabled(cfg) {
		return nil, Err(409, "DOWNLINK_DISABLED", "节点下行已关闭: "+asString(node["name"]))
	}
	var exists int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM managed_programs WHERE node_id=$1 AND name=$2`, nodeID, name).Scan(&exists)
	if exists == 0 {
		return nil, Err(404, "PROGRAM_NOT_FOUND", "挂载程序不存在")
	}
	traceID := randomID("trace", 6)
	payload, _ := json.Marshal(map[string]any{"name": name, "action": action, "trace_id": traceID})
	var taskID int64
	if err := s.DB.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'program_action',$2,now()) RETURNING id`,
		nodeID, string(payload)).Scan(&taskID); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "program.action", asString(node["name"])+"/"+name, "ok",
		fmt.Sprintf("action=%s trace=%s", action, traceID))
	return map[string]any{"task_id": taskID, "trace_id": traceID, "status": "dispatched"}, nil
}

// ProgramReconcile 下发一次挂载程序立即巡检任务。
func (s *Store) ProgramReconcile(nodeID, actor string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if asString(node["status"]) != "online" {
		return nil, Err(409, "NODE_OFFLINE", "节点不在线，无法巡检")
	}
	var count int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM managed_programs WHERE node_id=$1`, nodeID).Scan(&count)
	if count == 0 {
		return nil, Err(409, "NO_MANAGED_PROGRAM", "该节点尚未配置挂载程序清单")
	}
	var taskID int64
	if err := s.DB.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'program_reconcile','{}',now()) RETURNING id`,
		nodeID).Scan(&taskID); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "program.reconcile", asString(node["name"]), "ok", fmt.Sprintf("managed=%d", count))
	return map[string]any{"task_id": taskID, "managed": count, "status": "dispatched"}, nil
}

// HeartbeatPrograms 接收 Agent 上报的挂载程序运行状态，仅更新已登记的程序项。
func (s *Store) HeartbeatPrograms(nodeID string, raw any) {
	arr, ok := raw.([]any)
	if !ok {
		return
	}
	for i, item := range arr {
		if i >= managedProgramMaxItems {
			break
		}
		m := toMap(item)
		name := asString(m["name"])
		if name == "" {
			continue
		}
		_, _ = s.DB.Exec(`UPDATE managed_programs SET status=$1,pid=$2,started_at=$3,last_action=$4,
			last_action_at=$5,last_result=$6,cpu_pct=$7,mem_mb=$8,updated_at=now() WHERE node_id=$9 AND name=$10`,
			asString(m["status"]), toIntVal(m["pid"], 0), int64(toIntVal(m["started_at"], 0)),
			asString(m["last_action"]), int64(toIntVal(m["last_action_at"], 0)),
			asString(m["last_result"]), asFloat(m["cpu_pct"]), asFloat(m["mem_mb"]), nodeID, name)
	}
}

// PowerAction 执行主机电源操作：shutdown / reboot 由在线 Agent 执行，wol 由服务端广播唤醒包。
func (s *Store) PowerAction(nodeID, action, actor string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT id,name,os,ip,mac,wol_enabled,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	name := asString(node["name"])
	switch action {
	case "shutdown", "reboot":
		if asString(node["status"]) != "online" {
			return nil, Err(409, "NODE_OFFLINE", "主机不在线，请确认 Agent 已运行")
		}
		if osName := strings.ToLower(asString(node["os"])); strings.Contains(osName, "linux") || strings.Contains(osName, "darwin") {
			return nil, Err(400, "WINDOWS_ONLY", "该管理端仅支持 Windows 主机")
		}
		var eventID, taskID int64
		tx, err := s.DB.Begin()
		if err != nil {
			return nil, err
		}
		defer tx.Rollback()
		if err := tx.QueryRow(`INSERT INTO power_events(node_id,action,actor,status,detail,created_at)
			VALUES($1,$2,$3,'pending','等待 Agent 执行',now()) RETURNING id`, nodeID, action, actor).Scan(&eventID); err != nil {
			return nil, err
		}
		payload, _ := json.Marshal(map[string]any{"action": action, "event_id": eventID})
		if err := tx.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'power_action',$2,now()) RETURNING id`,
			nodeID, string(payload)).Scan(&taskID); err != nil {
			return nil, err
		}
		if err := tx.Commit(); err != nil {
			return nil, err
		}
		s.auditBestEffort(actor, "power."+action, name, "dispatched", fmt.Sprintf("task_id=%d event_id=%d", taskID, eventID))
		return map[string]any{"task_id": taskID, "event_id": eventID, "action": action, "status": "dispatched"}, nil
	case "wol":
		macStr := asString(node["mac"])
		mac, err := wol.ParseMAC(macStr)
		if err != nil {
			return nil, Err(400, "BAD_MAC", "请先配置合法的主机 MAC 地址（如 AA:BB:CC:DD:EE:FF）")
		}
		if toIntVal(node["wol_enabled"], 0) != 1 {
			return nil, Err(409, "WOL_DISABLED", "该主机未启用远程唤醒（WoL），请先在主机设置中开启并保存")
		}
		if err := wol.Send(mac, wol.BroadcastFromEnv()); err != nil {
			s.recordPowerEvent(nodeID, "wol", actor, "failed", err.Error())
			s.auditBestEffort(actor, "power.wol", name, "failed", err.Error())
			return nil, Err(500, "WOL_SEND_FAILED", "发送唤醒包失败: "+err.Error())
		}
		detail := fmt.Sprintf("已向广播地址发送 WoL 魔法包 MAC=%s；是否成功开机以节点重新上线为准", macStr)
		eventID := s.recordPowerEvent(nodeID, "wol", actor, "dispatched", detail)
		s.auditBestEffort(actor, "power.wol", name, "ok", detail)
		return map[string]any{"event_id": eventID, "action": "wol", "status": "dispatched", "detail": detail}, nil
	default:
		return nil, Err(400, "BAD_REQUEST", "action 必须是 shutdown/reboot/wol")
	}
}

func (s *Store) recordPowerEvent(nodeID, action, actor, status, detail string) int64 {
	var id int64
	_ = s.DB.QueryRow(`INSERT INTO power_events(node_id,action,actor,status,detail,created_at)
		VALUES($1,$2,$3,$4,$5,now()) RETURNING id`, nodeID, action, actor, status, detail).Scan(&id)
	return id
}

// PowerEvents 返回最近的主机电源操作记录。
func (s *Store) PowerEvents(limit int) (map[string]any, error) {
	if limit < 1 {
		limit = 50
	}
	if limit > 200 {
		limit = 200
	}
	rows, err := queryMapsDB(s.DB, `SELECT p.id,p.node_id,n.name AS node_name,p.action,p.actor,p.status,p.detail,p.created_at
		FROM power_events p LEFT JOIN nodes n ON n.id=p.node_id ORDER BY p.created_at DESC LIMIT ?`, limit)
	if err != nil {
		return nil, err
	}
	return map[string]any{"events": rows}, nil
}

// NodePowerConfig 更新主机的 MAC 与 WoL 开关；清空 MAC 时自动关闭 WoL。
func (s *Store) NodePowerConfig(nodeID, mac string, wolEnabled bool, actor string) error {
	node, err := queryOneMap(s.DB, `SELECT name,mac,wol_enabled FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return err
	}
	if node == nil {
		return Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	mac = strings.TrimSpace(mac)
	if mac != "" {
		parsed, err := wol.ParseMAC(mac)
		if err != nil {
			return Err(400, "BAD_MAC", "MAC 地址格式不合法，应为 AA:BB:CC:DD:EE:FF")
		}
		mac = strings.ToUpper(parsed.String())
	} else {
		wolEnabled = false
	}
	if _, err := s.DB.Exec(`UPDATE nodes SET mac=$1,wol_enabled=$2 WHERE id=$3`, mac, boolInt(wolEnabled), nodeID); err != nil {
		return err
	}
	return s.Audit(actor, "node.power_config", asString(node["name"]), "ok",
		fmt.Sprintf("mac=%s wol_enabled=%v", mac, wolEnabled))
}

func boolInt(v bool) int {
	if v {
		return 1
	}
	return 0
}
