package store

import (
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"sort"
	"strings"
)

func toMap(v any) map[string]any {
	if m, ok := v.(map[string]any); ok {
		return m
	}
	return map[string]any{}
}

func toList(v any) []any {
	if l, ok := v.([]any); ok {
		return l
	}
	return nil
}

func toIntVal(v any, def int) int {
	if n, ok := asInt(v); ok {
		return n
	}
	return def
}

func toStrVal(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	return ""
}

func sha256Text(text string) string {
	sum := sha256.Sum256([]byte(text))
	return hex.EncodeToString(sum[:])
}

func downlinkDisabled(cfg map[string]any) bool {
	enabled, ok := toMap(cfg["downlink"])["enabled"].(bool)
	return ok && !enabled
}

// EffectivePolicy 返回节点生效策略、版本与哈希。
func (s *Store) EffectivePolicy(nodeID string) (map[string]any, int, string, error) {
	cfg := DeepMerge(DefaultPolicy, nil)
	version := 0
	var cfgText string
	var ver int
	if err := s.DB.QueryRow(`SELECT config,version FROM policies WHERE scope_type='global' AND scope_id='global'`).Scan(&cfgText, &ver); err == nil {
		var m map[string]any
		if json.Unmarshal([]byte(cfgText), &m) == nil {
			cfg = DeepMerge(cfg, m)
			if ver > version {
				version = ver
			}
		}
	}
	node, err := queryOneMap(s.DB, `SELECT id,group_name FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, 0, "", err
	}
	if node != nil {
		if group := asString(node["group_name"]); group != "" {
			if err := s.DB.QueryRow(`SELECT config,version FROM policies WHERE scope_type='group' AND scope_id=$1`, group).Scan(&cfgText, &ver); err == nil {
				var m map[string]any
				if json.Unmarshal([]byte(cfgText), &m) == nil {
					cfg = DeepMerge(cfg, m)
					if ver > version {
						version = ver
					}
				}
			}
		}
		if err := s.DB.QueryRow(`SELECT config,version FROM policies WHERE scope_type='node' AND scope_id=$1`, nodeID).Scan(&cfgText, &ver); err == nil {
			var m map[string]any
			if json.Unmarshal([]byte(cfgText), &m) == nil {
				cfg = DeepMerge(cfg, m)
				if ver > version {
					version = ver
				}
			}
		}
	}
	return cfg, version, PolicyHash(cfg), nil
}

// NodeEffectivePolicy 返回节点生效策略与基于策略生成的下行控制命令。
func (s *Store) NodeEffectivePolicy(nodeID string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT id,name FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	cfg, version, hash, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	return map[string]any{
		"node_id":     nodeID,
		"version":     version,
		"policy_hash": hash,
		"config":      cfg,
		"commands":    DownlinkCommands(cfg),
	}, nil
}

func (s *Store) ensureAlert(nodeID, kind, severity, title string) {
	var existing string
	err := s.DB.QueryRow(`SELECT id FROM alerts WHERE node_id=$1 AND kind=$2 AND status IN ('firing','acked') LIMIT 1`, nodeID, kind).Scan(&existing)
	if err == nil {
		return
	}
	aid := randomID("al", 5)
	_, _ = s.DB.Exec(`INSERT INTO alerts(id,node_id,kind,severity,title,status,created_at,updated_at) VALUES($1,$2,$3,$4,$5,'firing',now(),now())`,
		aid, nodeID, kind, severity, title)
	s.auditBestEffort("system", "alert.firing", nodeID, "ok", title)
}

func (s *Store) resolveAlert(nodeID, kind string) {
	rows, err := queryMapsDB(s.DB, `SELECT id,title FROM alerts WHERE node_id=$1 AND kind=$2 AND status IN ('firing','acked')`, nodeID, kind)
	if err != nil {
		return
	}
	for _, r := range rows {
		_, _ = s.DB.Exec(`UPDATE alerts SET status='resolved',updated_at=now() WHERE id=$1`, r["id"])
		s.auditBestEffort("system", "alert.resolved", nodeID, "ok", asString(r["title"]))
	}
}

func (s *Store) Heartbeat(body map[string]any) (map[string]any, error) {
	nodeID := asString(body["node_id"])
	node, err := queryOneMap(s.DB, `SELECT id,name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	switch asString(node["status"]) {
	case "pending":
		return nil, Err(403, "NODE_PENDING", "节点待管理员批准")
	case "rejected":
		return nil, Err(403, "NODE_REJECTED", "节点已被拒绝")
	case "disabled":
		return nil, Err(403, "NODE_DISABLED", "节点已被禁用")
	}
	if osName := strings.ToLower(asString(body["os"])); strings.Contains(osName, "linux") || strings.Contains(osName, "darwin") {
		return nil, Err(400, "WINDOWS_ONLY", "该管理端仅支持 Windows 主机，非 Windows Agent 禁止接入")
	}
	metrics := toMap(body["metrics"])
	policyVersion := toIntVal(body["policy_version"], 0)
	policyHash := asString(body["policy_hash"])
	_, err = s.DB.Exec(`UPDATE nodes SET status='online',last_seen=now(),
		agent_version=COALESCE(NULLIF($1,''),agent_version), os=COALESCE(NULLIF($2,''),os),
		policy_version=$3, policy_hash=$4 WHERE id=$5`,
		asString(body["agent_version"]), asString(body["os"]), policyVersion, policyHash, nodeID)
	if err != nil {
		return nil, err
	}
	_, err = s.DB.Exec(`INSERT INTO metrics(node_id,ts,cpu_pct,mem_pct,disk_pct,net_rx_bps,net_tx_bps,load1)
		VALUES($1,now(),$2,$3,$4,$5,$6,$7)`, nodeID,
		asFloat(metrics["cpu_pct"]), asFloat(metrics["mem_pct"]), asFloat(metrics["disk_pct"]),
		asFloat(metrics["net_rx_bps"]), asFloat(metrics["net_tx_bps"]), asFloat(metrics["load1"]))
	if err != nil {
		return nil, err
	}
	_, _ = s.DB.Exec(`DELETE FROM metrics WHERE node_id=$1 AND ts NOT IN (
		SELECT ts FROM metrics WHERE node_id=$1 ORDER BY ts DESC LIMIT 300)`, nodeID)
	if procs, ok := body["processes"].([]any); ok {
		_, _ = s.DB.Exec(`DELETE FROM processes WHERE node_id=$1`, nodeID)
		for i, raw := range procs {
			if i >= 120 {
				break
			}
			p := toMap(raw)
			_, _ = s.DB.Exec(`INSERT INTO processes(node_id,pid,name,exe,cmdline,cpu_pct,mem_mb,username)
				VALUES($1,$2,$3,$4,$5,$6,$7,$8)`, nodeID,
				toIntVal(p["pid"], 0), asString(p["name"]), asString(p["exe"]), asString(p["cmdline"]),
				asFloat(p["cpu_pct"]), asFloat(p["mem_mb"]), asString(p["user"]))
		}
	}
	if services, ok := body["services"].([]any); ok {
		_, _ = s.DB.Exec(`DELETE FROM services WHERE node_id=$1`, nodeID)
		for i, raw := range services {
			if i >= 200 {
				break
			}
			svc := toMap(raw)
			_, _ = s.DB.Exec(`INSERT INTO services(node_id,name,status,updated_at) VALUES($1,$2,$3,now())
				ON CONFLICT(node_id,name) DO UPDATE SET status=excluded.status,updated_at=now()`,
				nodeID, asString(svc["name"]), asString(svc["status"]))
		}
	}
	if targets, ok := body["service_targets"].([]any); ok {
		_, _ = s.DB.Exec(`DELETE FROM service_targets WHERE node_id=$1`, nodeID)
		for i, raw := range targets {
			if i >= 50 {
				break
			}
			t := toMap(raw)
			name := asString(t["name"])
			if name == "" {
				continue
			}
			_, _ = s.DB.Exec(`INSERT INTO service_targets(node_id,name,status,last_action,last_action_at,last_result,updated_at)
				VALUES($1,$2,$3,$4,$5,$6,now())
				ON CONFLICT(node_id,name) DO UPDATE SET status=excluded.status,last_action=excluded.last_action,
					last_action_at=excluded.last_action_at,last_result=excluded.last_result,updated_at=now()`,
				nodeID, name, asString(t["status"]), asString(t["last_action"]),
				int64(toIntVal(t["last_action_at"], 0)), asString(t["last_result"]))
		}
	}
	if roots, ok := body["allowed_roots"].([]any); ok && len(roots) > 0 {
		list := make([]string, 0, len(roots))
		for _, raw := range roots {
			if r := strings.TrimSpace(asString(raw)); r != "" {
				list = append(list, r)
			}
		}
		if data, err := json.Marshal(list); err == nil {
			_, _ = s.DB.Exec(`UPDATE nodes SET allowed_roots=$1 WHERE id=$2`, string(data), nodeID)
		}
	}
	if hashes, ok := body["config_hashes"].(map[string]any); ok {
		for path, rawActual := range hashes {
			actual := asString(rawActual)
			var desired string
			if err := s.DB.QueryRow(`SELECT sha256 FROM config_files WHERE node_id=$1 AND path=$2`, nodeID, path).Scan(&desired); err == nil {
				status := "drift"
				if actual == desired {
					status = "applied"
				} else if actual == "missing" {
					status = "missing"
				}
				_, _ = s.DB.Exec(`UPDATE config_files SET status=$1,updated_at=now() WHERE node_id=$2 AND path=$3`, status, nodeID, path)
			}
		}
	}
	cfg, version, cfgHash, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	alertCfg := toMap(cfg["alert"])
	cpu, mem, disk := asFloat(metrics["cpu_pct"]), asFloat(metrics["mem_pct"]), asFloat(metrics["disk_pct"])
	name := asString(node["name"])
	if cpu >= asFloat(alertCfg["cpu_pct"]) {
		s.ensureAlert(nodeID, "cpu_high", "warning", fmt.Sprintf("%s CPU 使用率 %.0f%% 超过阈值", name, cpu))
	} else {
		s.resolveAlert(nodeID, "cpu_high")
	}
	if mem >= asFloat(alertCfg["mem_pct"]) {
		s.ensureAlert(nodeID, "mem_high", "warning", fmt.Sprintf("%s 内存使用率 %.0f%% 超过阈值", name, mem))
	} else {
		s.resolveAlert(nodeID, "mem_high")
	}
	if disk >= asFloat(alertCfg["disk_pct"]) {
		s.ensureAlert(nodeID, "disk_high", "warning", fmt.Sprintf("%s 磁盘使用率 %.0f%% 超过阈值", name, disk))
	} else {
		s.resolveAlert(nodeID, "disk_high")
	}
	s.resolveAlert(nodeID, "node_offline")
	hbInterval := toIntVal(toMap(cfg["agent"])["heartbeat_interval_sec"], 2)
	metricsInterval := toIntVal(toMap(cfg["metrics"])["interval_sec"], 2)
	managedCfg, err := s.NodeManagedConfig(nodeID)
	if err != nil {
		return nil, err
	}
	programCfg, err := s.NodeProgramsConfig(nodeID)
	if err != nil {
		return nil, err
	}
	s.HeartbeatPrograms(nodeID, body["programs"])
	return map[string]any{
		"protocol_version": 1, "schema_version": PolicySchemaVersion,
		"policy_version": version, "policy_hash": cfgHash, "policy": cfg,
		"heartbeat_interval_sec": hbInterval, "metrics_interval_sec": metricsInterval,
		"managed_services": map[string]any{
			"auto_reconcile": managedCfg.AutoReconcile,
			"interval_sec":   managedCfg.IntervalSec,
			"manage":         managedCfg.Manage,
		},
		"managed_programs": map[string]any{
			"auto_reconcile": programCfg.AutoReconcile,
			"interval_sec":   programCfg.IntervalSec,
			"manage":         programCfg.Manage,
		},
	}, nil
}

func (s *Store) AgentTasks(nodeID string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if st := asString(node["status"]); st == "pending" || st == "rejected" || st == "disabled" {
		return nil, Err(403, "NODE_"+strings.ToUpper(st), "节点不可接收任务")
	}
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	rows, err := tx.Query(`SELECT id,kind,payload FROM tasks WHERE node_id=$1 AND status='pending' ORDER BY id LIMIT 10`, nodeID)
	if err != nil {
		return nil, err
	}
	list, err := queryMaps(rows)
	if err != nil {
		return nil, err
	}
	out := make([]map[string]any, 0, len(list))
	for _, r := range list {
		if _, err := tx.Exec(`UPDATE tasks SET status='dispatched',dispatched_at=now() WHERE id=$1`, r["id"]); err != nil {
			return nil, err
		}
		var payload any
		_ = json.Unmarshal([]byte(asString(r["payload"])), &payload)
		out = append(out, map[string]any{"task_id": r["id"], "kind": r["kind"], "payload": payload})
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return map[string]any{"tasks": out}, nil
}

func (s *Store) CommandOutput(nodeID string, body map[string]any) (map[string]any, error) {
	cmdID := asString(body["command_id"])
	chunk := asString(body["chunk"])
	row, err := queryOneMap(s.DB, `SELECT id,node_id,status,output,output_bytes,truncated FROM commands WHERE id=$1 AND node_id=$2`, cmdID, nodeID)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "COMMAND_NOT_FOUND", "命令不存在")
	}
	switch asString(row["status"]) {
	case "canceled", "succeeded", "failed", "timeout":
		return map[string]any{"ok": true, "ignored": true}, nil
	}
	cfg, _, _, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	maxBytes := toIntVal(toMap(cfg["command"])["output_max_bytes"], 2097152)
	cur := asString(row["output"])
	newLen := toIntVal(row["output_bytes"], 0) + len([]byte(chunk))
	truncated := row["truncated"] == true
	if newLen <= maxBytes {
		cur += chunk
	} else {
		truncated = true
	}
	_, err = s.DB.Exec(`UPDATE commands SET status='running',started_at=COALESCE(started_at,now()),
		output=$1,output_bytes=$2,truncated=$3 WHERE id=$4 AND node_id=$5`, cur, newLen, truncated, cmdID, nodeID)
	if err != nil {
		return nil, err
	}
	return map[string]any{"ok": true}, nil
}

func (s *Store) CommandResult(nodeID string, body map[string]any) (map[string]any, error) {
	cmdID := asString(body["command_id"])
	exitCode := toIntVal(body["exit_code"], 1)
	row, err := queryOneMap(s.DB, `SELECT status,node_id FROM commands WHERE id=$1 AND node_id=$2`, cmdID, nodeID)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "COMMAND_NOT_FOUND", "命令不存在")
	}
	if asString(row["status"]) == "canceled" {
		return map[string]any{"ok": true, "ignored": true}, nil
	}
	status := "succeeded"
	if exitCode != 0 {
		status = "failed"
	}
	if _, err := s.DB.Exec(`UPDATE commands SET status=$1,exit_code=$2,finished_at=now() WHERE id=$3 AND node_id=$4`, status, exitCode, cmdID, nodeID); err != nil {
		return nil, err
	}
	s.auditBestEffort("agent:"+asString(row["node_id"]), "command.result", cmdID, status, fmt.Sprintf("exit_code=%d", exitCode))
	return map[string]any{"ok": true, "status": status}, nil
}

func (s *Store) CommandStatus(cmdID, nodeID string) (map[string]any, error) {
	row, err := queryOneMap(s.DB, `SELECT status,cancel_requested,node_id FROM commands WHERE id=$1`, cmdID)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "COMMAND_NOT_FOUND", "命令不存在")
	}
	if nodeID != "" && asString(row["node_id"]) != nodeID {
		return nil, Err(403, "FORBIDDEN", "命令不属于该节点")
	}
	return map[string]any{"status": row["status"], "cancel_requested": row["cancel_requested"]}, nil
}

func (s *Store) ServiceState(body map[string]any) (map[string]any, error) {
	nodeID, name, status := asString(body["node_id"]), asString(body["name"]), asString(body["status"])
	switch status {
	case "running", "stopped", "failed", "unknown":
	default:
		return nil, Err(400, "BAD_REQUEST", "非法服务状态")
	}
	node, err := queryOneMap(s.DB, `SELECT name FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	_, err = s.DB.Exec(`INSERT INTO services(node_id,name,status,updated_at) VALUES($1,$2,$3,now())
		ON CONFLICT(node_id,name) DO UPDATE SET status=excluded.status,updated_at=now()`, nodeID, name, status)
	if err != nil {
		return nil, err
	}
	s.auditBestEffort("agent:"+asString(node["name"]), "service.state", asString(node["name"])+"/"+name, status, "")
	return map[string]any{"ok": true}, nil
}

func (s *Store) TaskGet(taskID int64) (map[string]any, error) {
	row, err := queryOneMap(s.DB, `SELECT id,node_id,kind,status,result,created_at,dispatched_at FROM tasks WHERE id=$1`, taskID)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "TASK_NOT_FOUND", "任务不存在")
	}
	// 配置读取结果正文落库在 config_observed，tasks.result 仅保留元数据；
	// 查询任务时按需回填正文，既避免 tasks 表膨胀又不改变前端协议。
	if asString(row["kind"]) == "config_read" && asString(row["status"]) == "succeeded" {
		if res := asString(row["result"]); strings.Contains(res, `"content_omitted":true`) {
			var meta map[string]any
			if json.Unmarshal([]byte(res), &meta) == nil {
				var content, sha string
				if err := s.DB.QueryRow(`SELECT content,sha256 FROM config_observed WHERE node_id=$1 AND path=$2`,
					asString(row["node_id"]), asString(meta["path"])).Scan(&content, &sha); err == nil {
					meta["content"] = content
					if sha != "" {
						meta["sha256"] = sha
					}
					if b, err := json.Marshal(meta); err == nil {
						row["result"] = string(b)
					}
				}
			}
		}
	}
	return map[string]any{"task": row}, nil
}

func (s *Store) TaskResult(nodeID string, body map[string]any) (map[string]any, error) {
	taskID := toIntVal(body["task_id"], 0)
	status := asString(body["status"])
	if status == "" {
		status = "succeeded"
	}
	detail := asString(body["detail"])
	var kind, payloadJSON string
	err := s.DB.QueryRow(`SELECT kind,payload FROM tasks WHERE id=$1 AND node_id=$2`, taskID, nodeID).Scan(&kind, &payloadJSON)
	if err == sql.ErrNoRows {
		return nil, Err(404, "TASK_NOT_FOUND", "任务不存在")
	}
	if err != nil {
		return nil, err
	}
	if kind == "power_action" {
		var p map[string]any
		if json.Unmarshal([]byte(payloadJSON), &p) == nil {
			if eventID := toIntVal(p["event_id"], 0); eventID > 0 {
				_, _ = s.DB.Exec(`UPDATE power_events SET status=$1,detail=$2 WHERE id=$3`, status, detail, eventID)
			}
		}
	}
	if kind == "config_read" && status == "succeeded" {
		s.recordConfigReadResult(nodeID, payloadJSON, detail)
		// 正文已写入 config_observed，tasks.result 仅保留摘要元数据，防止任务表无限膨胀 (INT-06)
		if detail != "" {
			var meta map[string]any
			if json.Unmarshal([]byte(detail), &meta) == nil {
				if _, has := meta["content"]; has {
					delete(meta, "content")
					meta["content_omitted"] = true
					if b, err := json.Marshal(meta); err == nil {
						detail = string(b)
					}
				}
			}
		}
	}
	if _, err := s.DB.Exec(`UPDATE tasks SET status=$1,result=$2 WHERE id=$3 AND node_id=$4`, status, detail, taskID, nodeID); err != nil {
		return nil, err
	}
	return map[string]any{"ok": true}, nil
}

func (s *Store) ConfigReport(body map[string]any) (map[string]any, error) {
	nodeID, path, status := asString(body["node_id"]), asString(body["path"]), asString(body["status"])
	switch status {
	case "applied", "failed", "missing", "drift", "rolled_back":
	default:
		return nil, Err(400, "BAD_REQUEST", "非法配置状态")
	}
	res, err := s.DB.Exec(`UPDATE config_files SET status=$1,updated_at=now() WHERE node_id=$2 AND path=$3`, status, nodeID, path)
	if err != nil {
		return nil, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return nil, Err(404, "CONFIG_NOT_FOUND", "配置记录不存在")
	}
	return map[string]any{"ok": true}, nil
}

func (s *Store) CreateCommand(body map[string]any, user map[string]any, idemKey string) (map[string]any, int, error) {
	return s.CreateCommandWithPolicy(body, user, idemKey, true)
}

// CreateCommandWithPolicy 在策略校验基础上追加高危命令门禁；dangerConfirmed 由服务端按权限点与二次确认计算。
func (s *Store) CreateCommandWithPolicy(body map[string]any, user map[string]any, idemKey string, dangerConfirmed bool) (map[string]any, int, error) {
	content := strings.TrimSpace(asString(body["content"]))
	shell := asString(body["shell"])
	if shell == "" {
		shell = "bash"
	}
	timeout := toIntVal(body["timeout_sec"], 60)
	nodeIDsRaw, _ := body["node_ids"].([]any)
	if len(nodeIDsRaw) == 0 || content == "" {
		return nil, 0, Err(400, "BAD_REQUEST", "node_ids 与 content 必填")
	}
	if len(nodeIDsRaw) > 200 {
		return nil, 0, Err(400, "TOO_MANY_NODES", "单次最多下发 200 个节点")
	}
	if len(content) > 16384 {
		return nil, 0, Err(400, "COMMAND_TOO_LONG", "命令内容上限 16 KB")
	}
	if len(shell) > 32 {
		return nil, 0, Err(400, "BAD_SHELL", "非法 shell")
	}
	if idemKey != "" {
		row, _ := queryOneMap(s.DB, `SELECT response FROM idempotency WHERE scope='commands' AND key=$1`, idemKey)
		if row != nil {
			var resp map[string]any
			_ = json.Unmarshal([]byte(asString(row["response"])), &resp)
			return resp, 200, nil
		}
	}
	nodeIDs := make([]string, 0, len(nodeIDsRaw))
	dangerByNode := map[string]bool{}
	for _, raw := range nodeIDsRaw {
		nid := asString(raw)
		node, err := queryOneMap(s.DB, `SELECT id,name,status FROM nodes WHERE id=$1`, nid)
		if err != nil {
			return nil, 0, err
		}
		if node == nil {
			return nil, 0, Err(404, "NODE_NOT_FOUND", "节点不存在: "+nid)
		}
		if asString(node["status"]) != "online" {
			return nil, 0, Err(409, "NODE_OFFLINE", fmt.Sprintf("节点不可用: %s (%s)", asString(node["name"]), asString(node["status"])))
		}
		cfg, _, _, err := s.EffectivePolicy(nid)
		if err != nil {
			return nil, 0, err
		}
		if enabled, ok := toMap(cfg["downlink"])["enabled"].(bool); ok && !enabled {
			return nil, 0, Err(409, "DOWNLINK_DISABLED", "节点下行已关闭: "+asString(node["name"]))
		}
		allowed := false
		for _, sRaw := range toList(toMap(cfg["command"])["shell_allow"]) {
			if asString(sRaw) == shell {
				allowed = true
				break
			}
		}
		if !allowed {
			return nil, 0, Err(400, "SHELL_NOT_ALLOWED", "shell 不在白名单: "+shell)
		}
		maxTimeout := toIntVal(toMap(cfg["command"])["timeout_sec_max"], 3600)
		if timeout < 1 || timeout > maxTimeout {
			return nil, 0, Err(400, "BAD_TIMEOUT", fmt.Sprintf("timeout_sec 超出 1–%d", maxTimeout))
		}
		dangerApproved := false
		danger, err := IsDangerCommand(content, cfg)
		if err != nil {
			return nil, 0, Err(400, "BAD_DANGER_PATTERN", "高危命令正则配置非法")
		}
		if danger {
			needConfirm := true
			if v, ok := toMap(cfg["command"])["danger_confirm_required"].(bool); ok {
				needConfirm = v
			}
			if needConfirm && !dangerConfirmed {
				s.auditBestEffort(asString(user["username"]), "command.denied", nid, "denied", "danger command without confirmation")
				return nil, 0, Err(403, "DANGER_COMMAND_DENIED", "命中高危命令黑名单，需 cmd.exec_danger 权限并二次确认")
			}
			dangerApproved = true
		}
		nodeIDs = append(nodeIDs, nid)
		dangerByNode[nid] = dangerApproved
	}
	batchID := randomID("batch", 5)
	traceID := randomID("trace", 6)
	created := make([]map[string]any, 0, len(nodeIDs))
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, 0, err
	}
	defer tx.Rollback()
	for _, nid := range nodeIDs {
		cmdID := randomID("cmd", 5)
		if _, err := tx.Exec(`INSERT INTO commands(id,batch_id,trace_id,node_id,shell,content,timeout_sec,status,output,output_bytes,truncated,cancel_requested,created_by,created_at)
			VALUES($1,$2,$3,$4,$5,$6,$7,'pending','',0,false,false,$8,now())`,
			cmdID, batchID, traceID, nid, shell, content, timeout, asString(user["username"])); err != nil {
			return nil, 0, err
		}
		payload, _ := json.Marshal(map[string]any{"command_id": cmdID, "shell": shell, "content": content,
			"timeout_sec": timeout, "danger_confirmed": dangerByNode[nid]})
		if _, err := tx.Exec(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'command',$2,now())`, nid, string(payload)); err != nil {
			return nil, 0, err
		}
		created = append(created, map[string]any{"command_id": cmdID, "node_id": nid, "status": "pending"})
	}
	resp := map[string]any{"batch_id": batchID, "trace_id": traceID, "commands": created}
	if _, err := s.auditTx(tx, asString(user["username"]), "command.create", batchID, "ok",
		fmt.Sprintf("nodes=%d content=%.80s", len(created), content)); err != nil {
		return nil, 0, err
	}
	if idemKey != "" {
		if _, err := tx.Exec(`INSERT INTO idempotency(scope,key,response,created_at) VALUES('commands',$1,$2,now())`, idemKey, mustJSON(resp)); err != nil {
			return nil, 0, err
		}
	}
	if err := tx.Commit(); err != nil {
		return nil, 0, err
	}
	return resp, 201, nil
}

func (s *Store) CommandsList(limit int) (map[string]any, error) {
	rows, err := queryMapsDB(s.DB, `SELECT id,batch_id,trace_id,node_id,shell,content,status,exit_code,created_by,created_at,started_at,finished_at
		FROM commands ORDER BY created_at DESC LIMIT $1`, limit)
	if err != nil {
		return nil, err
	}
	return map[string]any{"commands": rows}, nil
}

func (s *Store) CommandDetail(id string) (map[string]any, error) {
	row, err := queryOneMap(s.DB, `SELECT * FROM commands WHERE id=$1`, id)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "COMMAND_NOT_FOUND", "命令不存在")
	}
	return map[string]any{"command": row}, nil
}

func (s *Store) CancelCommand(id, actor string) (map[string]any, error) {
	row, err := queryOneMap(s.DB, `SELECT status FROM commands WHERE id=$1`, id)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "COMMAND_NOT_FOUND", "命令不存在")
	}
	switch asString(row["status"]) {
	case "succeeded", "failed", "canceled", "timeout":
		return nil, Err(409, "ALREADY_TERMINAL", "命令已处于终态: "+asString(row["status"]))
	}
	if _, err := s.DB.Exec(`UPDATE commands SET status='canceled',cancel_requested=true,finished_at=now() WHERE id=$1`, id); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "command.cancel", id, "ok", "")
	return map[string]any{"command_id": id, "status": "canceled"}, nil
}

func (s *Store) ServiceAction(nodeID, name, action, actor string) (map[string]any, error) {
	if action != "start" && action != "stop" && action != "restart" {
		return nil, Err(400, "BAD_REQUEST", "action 必须是 start/stop/restart")
	}
	if !serviceNameRe.MatchString(name) {
		return nil, Err(400, "BAD_SERVICE_NAME", "非法服务名")
	}
	node, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if asString(node["status"]) != "online" {
		return nil, Err(409, "NODE_OFFLINE", "节点不可用")
	}
	cfg, _, _, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	if downlinkDisabled(cfg) {
		return nil, Err(409, "DOWNLINK_DISABLED", "节点下行已关闭: "+asString(node["name"]))
	}
	if ProtectedServices[name] {
		s.auditBestEffort(actor, "service.denied", asString(node["name"])+"/"+name, "denied", "保护名单拦截")
		return nil, Err(403, "PROTECTED_SERVICE", "保护名单内的服务禁止操作")
	}
	var exists int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM services WHERE node_id=$1 AND name=$2`, nodeID, name).Scan(&exists)
	if exists == 0 && !s.managedServiceNames(nodeID)[name] {
		return nil, Err(404, "SERVICE_NOT_FOUND", "服务不存在")
	}
	traceID := randomID("trace", 6)
	payload, _ := json.Marshal(map[string]any{"service": name, "action": action})
	var taskID int64
	if err := s.DB.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'service_action',$2,now()) RETURNING id`, nodeID, string(payload)).Scan(&taskID); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "service.action", asString(node["name"])+"/"+name, "ok", fmt.Sprintf("action=%s trace=%s", action, traceID))
	return map[string]any{"task_id": taskID, "trace_id": traceID, "status": "dispatched"}, nil
}

// ServiceReconcile 下发一次受管服务立即纠正任务。
func (s *Store) ServiceReconcile(nodeID, actor string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if asString(node["status"]) != "online" {
		return nil, Err(409, "NODE_OFFLINE", "节点不可用")
	}
	cfg, _, _, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	if downlinkDisabled(cfg) {
		return nil, Err(409, "DOWNLINK_DISABLED", "节点下行已关闭: "+asString(node["name"]))
	}
	managedCfg, err := s.NodeManagedConfig(nodeID)
	if err != nil {
		return nil, err
	}
	if len(managedCfg.Manage) == 0 {
		return nil, Err(409, "NO_MANAGED_SERVICE", "该节点没有配置受管服务清单")
	}
	var taskID int64
	if err := s.DB.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'service_reconcile','{}',now()) RETURNING id`, nodeID).Scan(&taskID); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "service.reconcile", asString(node["name"]), "ok", fmt.Sprintf("managed=%d", len(managedCfg.Manage)))
	return map[string]any{"task_id": taskID, "managed": len(managedCfg.Manage), "status": "dispatched"}, nil
}

func (s *Store) ProcessKill(nodeID string, pid int, force bool, actor string) (map[string]any, error) {
	if pid <= 0 {
		return nil, Err(400, "BAD_PID", "非法 PID")
	}
	node, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if asString(node["status"]) != "online" {
		return nil, Err(409, "NODE_OFFLINE", "节点不可用")
	}
	cfg, _, _, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	if downlinkDisabled(cfg) {
		return nil, Err(409, "DOWNLINK_DISABLED", "节点下行已关闭: "+asString(node["name"]))
	}
	pname := ""
	row, _ := queryOneMap(s.DB, `SELECT name FROM processes WHERE node_id=$1 AND pid=$2 LIMIT 1`, nodeID, pid)
	if row != nil {
		pname = strings.ToLower(asString(row["name"]))
	}
	if ProtectedProcesses[pname] {
		s.auditBestEffort(actor, "process.denied", fmt.Sprintf("%s/%d", asString(node["name"]), pid), "denied", pname)
		return nil, Err(403, "PROTECTED_PROCESS", "保护名单内的进程禁止结束")
	}
	traceID := randomID("trace", 6)
	payload, _ := json.Marshal(map[string]any{"pid": pid, "force": force, "name": pname})
	var taskID int64
	if err := s.DB.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'process_kill',$2,now()) RETURNING id`, nodeID, string(payload)).Scan(&taskID); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "process.kill", fmt.Sprintf("%s/%d", asString(node["name"]), pid), "ok",
		fmt.Sprintf("name=%s force=%v trace=%s", pname, force, traceID))
	return map[string]any{"task_id": taskID, "trace_id": traceID, "status": "dispatched"}, nil
}

func (s *Store) ConfigsList(nodeID string) (map[string]any, error) {
	// 合并「下发记录」与「节点现状（读取基线）」，输出统一的配置清单与漂移标记。
	type cfgEntry struct {
		nodeID, path, nodeName   string
		hasApplied, hasObserved  bool
		desiredSha, status       string
		updatedBy, obsBy, obsSha string
		version                  int
		obsSize                  int64
		updatedAt, obsAt         float64
	}
	merged := map[string]*cfgEntry{}
	get := func(nid, p, name string) *cfgEntry {
		key := nid + "\x00" + p
		e, ok := merged[key]
		if !ok {
			e = &cfgEntry{nodeID: nid, path: p, nodeName: name}
			merged[key] = e
		}
		if e.nodeName == "" {
			e.nodeName = name
		}
		return e
	}
	sqlFiles := `SELECT c.node_id,c.path,c.sha256,c.version,c.status,c.updated_by,c.updated_at,n.name AS node_name
		FROM config_files c LEFT JOIN nodes n ON n.id=c.node_id WHERE c.node_id=$1 ORDER BY c.updated_at DESC`
	sqlObs := `SELECT o.node_id,o.path,o.sha256 AS observed_sha256,o.size AS observed_size,o.observed_by,o.observed_at,n.name AS node_name
		FROM config_observed o LEFT JOIN nodes n ON n.id=o.node_id WHERE o.node_id=$1 ORDER BY o.observed_at DESC`
	var args []any
	if nodeID != "" {
		args = []any{nodeID}
	} else {
		sqlFiles = `SELECT c.node_id,c.path,c.sha256,c.version,c.status,c.updated_by,c.updated_at,n.name AS node_name
			FROM config_files c LEFT JOIN nodes n ON n.id=c.node_id ORDER BY c.updated_at DESC LIMIT 200`
		sqlObs = `SELECT o.node_id,o.path,o.sha256 AS observed_sha256,o.size AS observed_size,o.observed_by,o.observed_at,n.name AS node_name
			FROM config_observed o LEFT JOIN nodes n ON n.id=o.node_id ORDER BY o.observed_at DESC LIMIT 200`
	}
	fileRows, err := queryMapsDB(s.DB, sqlFiles, args...)
	if err != nil {
		return nil, err
	}
	for _, r := range fileRows {
		e := get(asString(r["node_id"]), asString(r["path"]), asString(r["node_name"]))
		e.hasApplied = true
		e.desiredSha = asString(r["sha256"])
		e.status = asString(r["status"])
		e.updatedBy = asString(r["updated_by"])
		e.version = toIntVal(r["version"], 0)
		e.updatedAt = asFloat(r["updated_at"])
	}
	obsRows, err := queryMapsDB(s.DB, sqlObs, args...)
	if err != nil {
		return nil, err
	}
	for _, r := range obsRows {
		e := get(asString(r["node_id"]), asString(r["path"]), asString(r["node_name"]))
		e.hasObserved = true
		e.obsSha = asString(r["observed_sha256"])
		e.obsSize = int64(asFloat(r["observed_size"]))
		e.obsBy = asString(r["observed_by"])
		e.obsAt = asFloat(r["observed_at"])
	}
	list := make([]*cfgEntry, 0, len(merged))
	for _, e := range merged {
		list = append(list, e)
	}
	sort.Slice(list, func(i, j int) bool {
		ti, tj := list[i].updatedAt, list[j].updatedAt
		if list[i].obsAt > ti {
			ti = list[i].obsAt
		}
		if list[j].obsAt > tj {
			tj = list[j].obsAt
		}
		return ti > tj
	})
	out := make([]map[string]any, 0, len(list))
	for _, e := range list {
		drift := e.hasApplied && e.hasObserved && e.desiredSha != "" && e.obsSha != "" && e.desiredSha != e.obsSha
		status := e.status
		if drift {
			status = "drift"
		} else if !e.hasApplied && e.hasObserved {
			status = "observed"
		}
		if status == "" {
			status = "observed"
		}
		out = append(out, map[string]any{
			"node_id": e.nodeID, "node_name": e.nodeName, "path": e.path,
			"has_applied": e.hasApplied, "has_observed": e.hasObserved, "drift": drift,
			"status": status, "sha256": e.desiredSha, "version": e.version,
			"updated_by": e.updatedBy, "updated_at": e.updatedAt,
			"observed_sha256": e.obsSha, "observed_size": e.obsSize,
			"observed_by": e.obsBy, "observed_at": e.obsAt,
		})
	}
	return map[string]any{"configs": out}, nil
}

func (s *Store) ConfigReadCreate(nodeID string, body map[string]any, actor string) (map[string]any, error) {
	path := strings.TrimSpace(asString(body["path"]))
	if path == "" || strings.ContainsRune(path, 0) || len(path) > 512 {
		return nil, Err(400, "BAD_PATH", "path 必填且长度不超过 512")
	}
	node, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	switch asString(node["status"]) {
	case "online":
	case "disabled", "rejected", "pending":
		return nil, Err(409, "NODE_UNAVAILABLE", "节点不可用")
	default:
		return nil, Err(409, "NODE_OFFLINE", "节点不在线，无法读取配置")
	}
	traceID := randomID("trace", 6)
	payload, _ := json.Marshal(map[string]any{"path": path, "requested_by": actor})
	var taskID int64
	if err := s.DB.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'config_read',$2,now()) RETURNING id`,
		nodeID, string(payload)).Scan(&taskID); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "config.read", asString(node["name"])+":"+path, "ok", fmt.Sprintf("trace=%s", traceID))
	return map[string]any{"task_id": taskID, "trace_id": traceID, "node_id": nodeID,
		"path": path, "status": "pending"}, nil
}

const configVersionRetention = 50

func (s *Store) ConfigApply(nodeID string, body map[string]any, actor string, isAdmin bool) (map[string]any, error) {
	path := strings.TrimSpace(asString(body["path"]))
	contentRaw, exists := body["content"]
	content, ok := contentRaw.(string)
	if path == "" || !exists || !ok {
		return nil, Err(400, "BAD_REQUEST", "path 与 content 必填")
	}
	if strings.ContainsRune(path, 0) || len(path) > 512 {
		return nil, Err(400, "BAD_PATH", "非法路径")
	}
	if len([]byte(content)) > 1024*1024 {
		return nil, Err(400, "TOO_LARGE", "单文件配置上限 1 MB")
	}
	dangerous := IsDangerousConfigPath(path)
	if dangerous && !isAdmin {
		return nil, Err(403, "DANGEROUS_PATH", "系统敏感路径仅管理员可修改")
	}
	restartService := strings.TrimSpace(asString(body["restart_service"]))
	if restartService != "" {
		if !serviceNameRe.MatchString(restartService) {
			return nil, Err(400, "BAD_SERVICE_NAME", "非法服务名")
		}
		if ProtectedServices[restartService] {
			return nil, Err(403, "PROTECTED_SERVICE", "保护名单内的服务禁止操作")
		}
	}
	node, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if st := asString(node["status"]); st == "disabled" || st == "rejected" {
		return nil, Err(409, "NODE_DISABLED", "节点不可用")
	}
	cfg, _, _, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	if downlinkDisabled(cfg) {
		return nil, Err(409, "DOWNLINK_DISABLED", "节点下行已关闭: "+asString(node["name"]))
	}
	// 路径级授权：策略 configpush.operator_path_prefixes 非空时，operator 仅能改动授权前缀内路径 (INT-07)
	if !isAdmin {
		prefixes := toList(toMap(cfg["configpush"])["operator_path_prefixes"])
		if len(prefixes) > 0 {
			cleaned := cleanSlashPath(path)
			allowed := false
			for _, raw := range prefixes {
				prefix := cleanSlashPath(asString(raw))
				if prefix == "" {
					continue
				}
				if prefix == "/" || cleaned == prefix || strings.HasPrefix(cleaned, prefix+"/") {
					allowed = true
					break
				}
			}
			if !allowed {
				return nil, Err(403, "PATH_NOT_AUTHORIZED", "当前策略未授权操作该路径")
			}
		}
	}
	// 同一路径同时只允许一个在途下发任务
	var pending bool
	if err := s.DB.QueryRow(`SELECT EXISTS(SELECT 1 FROM tasks WHERE node_id=$1 AND kind='config_apply'
		AND status IN ('pending','dispatched') AND json_extract(payload,'$.path')=$2)`, nodeID, path).Scan(&pending); err == nil && pending {
		return nil, Err(409, "CONFIG_BUSY", "该配置有正在下发的任务，请稍候再试")
	}
	baseSha := strings.TrimSpace(asString(body["base_sha256"]))
	version := 1
	var oldVer int
	var oldSha string
	rowErr := s.DB.QueryRow(`SELECT version, sha256 FROM config_files WHERE node_id=$1 AND path=$2`, nodeID, path).Scan(&oldVer, &oldSha)
	if rowErr == nil {
		if baseSha != "" && baseSha != oldSha {
			return nil, Err(409, "CONFIG_CONFLICT", "配置已被其他操作更新，请重新读取后再保存")
		}
		version = oldVer + 1
	} else if rowErr != sql.ErrNoRows {
		return nil, rowErr
	} else if baseSha != "" {
		// 尚无下发记录：仅当读取基线与 base_sha256 一致时允许保存
		var obsSha string
		if err := s.DB.QueryRow(`SELECT sha256 FROM config_observed WHERE node_id=$1 AND path=$2`, nodeID, path).Scan(&obsSha); err != nil {
			return nil, Err(409, "CONFIG_CONFLICT", "该文件尚无下发记录且基线已变化，请重新读取后再保存")
		}
		if obsSha != baseSha {
			return nil, Err(409, "CONFIG_CONFLICT", "配置已被其他操作更新，请重新读取后再保存")
		}
	}
	backupKeep := toIntVal(toMap(cfg["configpush"])["backup_keep"], 3)
	digest := sha256Text(content)
	warnings := s.ConfigLinkWarnings(nodeID, path, content)
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	_, err = tx.Exec(`INSERT INTO config_files(node_id,path,content,sha256,version,status,updated_by,updated_at)
		VALUES($1,$2,$3,$4,$5,'pending',$6,now())
		ON CONFLICT(node_id,path) DO UPDATE SET content=excluded.content,sha256=excluded.sha256,
		version=excluded.version,status='pending',updated_by=excluded.updated_by,updated_at=now()`,
		nodeID, path, content, digest, version, actor)
	if err != nil {
		return nil, err
	}
	if _, err := tx.Exec(`INSERT INTO config_versions(node_id,path,content,sha256,version,created_by,created_at)
		VALUES($1,$2,$3,$4,$5,$6,now())`, nodeID, path, content, digest, version, actor); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(`DELETE FROM config_versions WHERE node_id=$1 AND path=$2 AND id NOT IN (
		SELECT id FROM config_versions WHERE node_id=$1 AND path=$2 ORDER BY version DESC, id DESC LIMIT $3)`,
		nodeID, path, configVersionRetention); err != nil {
		return nil, err
	}
	payloadMap := map[string]any{"path": path, "content": content, "sha256": digest, "backup_keep": backupKeep}
	if restartService != "" {
		payloadMap["restart_service"] = restartService
	}
	if dangerous {
		// 仅管理员可触达：授权 Agent 写入系统敏感路径（如 systemd unit）
		payloadMap["allow_system_files"] = true
	}
	payload, _ := json.Marshal(payloadMap)
	var taskID int64
	if err := tx.QueryRow(`INSERT INTO tasks(node_id,kind,payload,created_at) VALUES($1,'config_apply',$2,now()) RETURNING id`, nodeID, string(payload)).Scan(&taskID); err != nil {
		return nil, err
	}
	traceID := randomID("trace", 6)
	auditDetail := fmt.Sprintf("v%d sha256=%s trace=%s", version, digest, traceID)
	if restartService != "" {
		auditDetail += " restart=" + restartService
	}
	if dangerous {
		auditDetail += " dangerous_path=admin"
	}
	if _, err := s.auditTx(tx, actor, "config.apply", asString(node["name"])+":"+path, "ok", auditDetail); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return map[string]any{"task_id": taskID, "trace_id": traceID, "node_id": nodeID,
		"path": path, "version": version, "sha256": digest, "status": "pending",
		"restart_service": restartService, "warnings": warnings}, nil
}

// ConfigVersions 返回某节点某配置文件的历史版本，最新在前。
func (s *Store) ConfigVersions(nodeID, path string) (map[string]any, error) {
	path = strings.TrimSpace(path)
	if nodeID == "" || path == "" || strings.ContainsRune(path, 0) || len(path) > 512 {
		return nil, Err(400, "BAD_PATH", "node_id 与 path 必填且 path 长度不超过 512")
	}
	node, err := queryOneMap(s.DB, `SELECT name FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	rows, err := queryMapsDB(s.DB, `SELECT version,sha256,length(content) AS size,created_by,created_at
		FROM config_versions WHERE node_id=$1 AND path=$2 ORDER BY version DESC, id DESC LIMIT $3`,
		nodeID, path, configVersionRetention)
	if err != nil {
		return nil, err
	}
	return map[string]any{"node_id": nodeID, "path": path, "versions": rows}, nil
}

// ConfigVersionGet 返回指定历史版本的完整内容，供回滚前差异预览。
func (s *Store) ConfigVersionGet(nodeID, path string, version int) (map[string]any, error) {
	path = strings.TrimSpace(path)
	if nodeID == "" || path == "" || strings.ContainsRune(path, 0) || len(path) > 512 {
		return nil, Err(400, "BAD_PATH", "node_id 与 path 必填且 path 长度不超过 512")
	}
	if version <= 0 {
		return nil, Err(400, "BAD_VERSION", "version 必须是正整数")
	}
	var content, sha, creator string
	var createdAt any
	err := s.DB.QueryRow(`SELECT content,sha256,created_by,created_at FROM config_versions
		WHERE node_id=$1 AND path=$2 AND version=$3 ORDER BY id DESC LIMIT 1`,
		nodeID, path, version).Scan(&content, &sha, &creator, &createdAt)
	if err == sql.ErrNoRows {
		return nil, Err(404, "VERSION_NOT_FOUND", "历史版本不存在")
	}
	if err != nil {
		return nil, err
	}
	return map[string]any{"node_id": nodeID, "path": path, "version": version, "content": content,
		"sha256": sha, "size": len([]byte(content)), "created_by": creator, "created_at": createdAt}, nil
}

// ConfigRollback 用历史版本内容重新下发配置，走与正常保存一致的备份、校验与任务链路。
func (s *Store) ConfigRollback(nodeID, path string, version int, restartService, actor string, isAdmin bool) (map[string]any, error) {
	path = strings.TrimSpace(path)
	if nodeID == "" || path == "" || strings.ContainsRune(path, 0) || len(path) > 512 {
		return nil, Err(400, "BAD_PATH", "node_id 与 path 必填且 path 长度不超过 512")
	}
	if version <= 0 {
		return nil, Err(400, "BAD_VERSION", "version 必须是正整数")
	}
	restartService = strings.TrimSpace(restartService)
	if restartService != "" {
		if !serviceNameRe.MatchString(restartService) {
			return nil, Err(400, "BAD_SERVICE_NAME", "非法服务名")
		}
		if ProtectedServices[restartService] {
			return nil, Err(403, "PROTECTED_SERVICE", "保护名单内的服务禁止操作")
		}
	}
	var content string
	err := s.DB.QueryRow(`SELECT content FROM config_versions WHERE node_id=$1 AND path=$2 AND version=$3
		ORDER BY id DESC LIMIT 1`, nodeID, path, version).Scan(&content)
	if err == sql.ErrNoRows {
		return nil, Err(404, "VERSION_NOT_FOUND", "历史版本不存在")
	}
	if err != nil {
		return nil, err
	}
	body := map[string]any{"path": path, "content": content}
	if restartService != "" {
		body["restart_service"] = restartService
	}
	resp, err := s.ConfigApply(nodeID, body, actor, isAdmin)
	if err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "config.rollback", path, "ok",
		fmt.Sprintf("from=v%d to=v%v sha256=%v", version, resp["version"], resp["sha256"]))
	resp["rolled_back_from"] = version
	return resp, nil
}

// ConfigObservedGet 返回节点某配置文件最近一次读取到的现状快照。
func (s *Store) ConfigObservedGet(nodeID, path string) (map[string]any, error) {
	path = strings.TrimSpace(path)
	if nodeID == "" || path == "" || strings.ContainsRune(path, 0) || len(path) > 512 {
		return nil, Err(400, "BAD_PATH", "node_id 与 path 必填且 path 长度不超过 512")
	}
	row, err := queryOneMap(s.DB, `SELECT node_id,path,content,sha256,size,observed_by,observed_at
		FROM config_observed WHERE node_id=$1 AND path=$2`, nodeID, path)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "OBSERVED_NOT_FOUND", "暂无该文件的读取快照")
	}
	return map[string]any{"observed": row}, nil
}

func (s *Store) PoliciesGet() (map[string]any, error) {
	rows, err := queryMapsDB(s.DB, `SELECT scope_type,scope_id,schema_version,config,version,updated_by,updated_at FROM policies ORDER BY scope_type,scope_id`)
	if err != nil {
		return nil, err
	}
	out := map[string]any{"schema_version": PolicySchemaVersion, "global": nil, "groups": []any{}, "nodes": []any{}, "versions": []any{}}
	groups := []any{}
	nodes := []any{}
	for _, r := range rows {
		var cfg any
		_ = json.Unmarshal([]byte(asString(r["config"])), &cfg)
		if asString(r["scope_type"]) == "global" {
			if m, ok := cfg.(map[string]any); ok {
				cfg = DeepMerge(DefaultPolicy, m)
			}
		}
		item := map[string]any{"scope_type": r["scope_type"], "scope_id": r["scope_id"],
			"version": r["version"], "schema_version": r["schema_version"], "config": cfg,
			"updated_by": r["updated_by"], "updated_at": r["updated_at"]}
		switch asString(r["scope_type"]) {
		case "global":
			out["global"] = item
		case "group":
			groups = append(groups, item)
		case "node":
			nodes = append(nodes, item)
		}
	}
	out["groups"] = groups
	out["nodes"] = nodes
	allVersions, err := queryMapsDB(s.DB, `SELECT scope_type,scope_id,version,schema_version,sha256,created_by,created_at
		FROM policy_versions ORDER BY scope_type,scope_id,version DESC, id DESC`)
	byScope := map[string][]any{}
	if err == nil {
		for _, v := range allVersions {
			key := asString(v["scope_type"]) + "/" + asString(v["scope_id"])
			if len(byScope[key]) < 10 {
				byScope[key] = append(byScope[key], v)
			}
		}
	}
	out["versions_by_scope"] = byScope
	if gv, ok := byScope["global/global"]; ok {
		out["versions"] = gv
	}
	return out, nil
}

func (s *Store) PolicyPut(scopeType, scopeID string, body map[string]any, actor string) (map[string]any, error) {
	scopeType = strings.TrimSpace(scopeType)
	scopeID = strings.TrimSpace(scopeID)
	if scopeType != "global" && scopeType != "group" && scopeType != "node" {
		return nil, Err(400, "BAD_SCOPE", "作用域必须是 global、group 或 node")
	}
	if scopeType == "global" && scopeID != "global" {
		return nil, Err(400, "BAD_SCOPE", "全局作用域 ID 必须是 global")
	}
	if scopeID == "" || len(scopeID) > 128 {
		return nil, Err(400, "BAD_SCOPE", "作用域 ID 必填且不超过 128 字符")
	}
	cfg, ok := body["config"].(map[string]any)
	if !ok {
		return nil, Err(400, "INVALID_POLICY", "策略必须是 JSON 对象")
	}
	if err := ValidatePolicy(cfg); err != nil {
		return nil, Err(400, "INVALID_POLICY", err.Error())
	}
	baseVersion := toIntVal(body["base_version"], -1)
	row, err := queryOneMap(s.DB, `SELECT version,schema_version,config FROM policies WHERE scope_type=$1 AND scope_id=$2`, scopeType, scopeID)
	if err != nil {
		return nil, err
	}
	if row == nil {
		// 分组/节点级策略支持首次创建覆盖片段，版本从 1 开始。
		if err := s.validatePolicyScopeTarget(scopeType, scopeID); err != nil {
			return nil, err
		}
		if baseVersion != 0 && baseVersion != -1 {
			return nil, Err(409, "VERSION_CONFLICT", "策略覆盖尚未创建，base_version 应为 0")
		}
		cfgText := mustJSON(cfg)
		tx, err := s.DB.Begin()
		if err != nil {
			return nil, err
		}
		defer tx.Rollback()
		res, err := tx.Exec(`INSERT INTO policies(scope_type,scope_id,schema_version,config,version,updated_by,updated_at)
			VALUES($1,$2,$3,$4,1,$5,now()) ON CONFLICT (scope_type,scope_id) DO NOTHING`,
			scopeType, scopeID, PolicySchemaVersion, cfgText, actor)
		if err != nil {
			return nil, err
		}
		if n, _ := res.RowsAffected(); n == 0 {
			return nil, Err(409, "VERSION_CONFLICT", "策略覆盖已被其他会话创建，请刷新后重试")
		}
		if _, err := tx.Exec(`INSERT INTO policy_versions(scope_type,scope_id,version,schema_version,config,sha256,created_by,created_at)
			VALUES($1,$2,1,$3,$4,$5,$6,now())`, scopeType, scopeID, PolicySchemaVersion, cfgText, PolicySHA256(cfgText), actor); err != nil {
			return nil, err
		}
		if _, err := s.auditTx(tx, actor, "policy.update", scopeType+"/"+scopeID, "ok", "v0 -> v1（新建覆盖）"); err != nil {
			return nil, err
		}
		if err := tx.Commit(); err != nil {
			return nil, err
		}
		return map[string]any{"scope_type": scopeType, "scope_id": scopeID, "version": 1,
			"schema_version": PolicySchemaVersion, "config": cfg, "sha256": PolicySHA256(cfgText)}, nil
	}
	curVersion := toIntVal(row["version"], 0)
	if baseVersion != curVersion {
		var curCfg any
		_ = json.Unmarshal([]byte(asString(row["config"])), &curCfg)
		return nil, &ConflictError{Current: map[string]any{"version": row["version"], "schema_version": row["schema_version"], "config": curCfg}}
	}
	newVersion := curVersion + 1
	cfgText := mustJSON(cfg)
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	// 2026-12-23 审查：版本校验必须与写入在同一原子操作内完成（原校验在事务外，
	// 并发 PUT 都能通过校验后互相覆盖）。带 version 谓词的 UPDATE + RowsAffected
	// 判定，冲突时返回最新版本供前端刷新。
	res, err := tx.Exec(`UPDATE policies SET config=$1,version=$2,schema_version=$3,updated_by=$4,updated_at=now()
		WHERE scope_type=$5 AND scope_id=$6 AND version=$7`, cfgText, newVersion, PolicySchemaVersion, actor, scopeType, scopeID, curVersion)
	if err != nil {
		return nil, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		_ = tx.Rollback()
		if fresh, ferr := queryOneMap(s.DB, `SELECT version,schema_version,config FROM policies WHERE scope_type=$1 AND scope_id=$2`, scopeType, scopeID); ferr == nil && fresh != nil {
			var fc any
			_ = json.Unmarshal([]byte(asString(fresh["config"])), &fc)
			return nil, &ConflictError{Current: map[string]any{"version": fresh["version"], "schema_version": fresh["schema_version"], "config": fc}}
		}
		var curCfg any
		_ = json.Unmarshal([]byte(asString(row["config"])), &curCfg)
		return nil, &ConflictError{Current: map[string]any{"version": row["version"], "schema_version": row["schema_version"], "config": curCfg}}
	}
	if _, err := tx.Exec(`INSERT INTO policy_versions(scope_type,scope_id,version,schema_version,config,sha256,created_by,created_at)
		VALUES($1,$2,$3,$4,$5,$6,$7,now())`, scopeType, scopeID, newVersion, PolicySchemaVersion, cfgText, PolicySHA256(cfgText), actor); err != nil {
		return nil, err
	}
	if _, err := s.auditTx(tx, actor, "policy.update", scopeType+"/"+scopeID, "ok", fmt.Sprintf("v%d -> v%d", curVersion, newVersion)); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return map[string]any{"scope_type": scopeType, "scope_id": scopeID, "version": newVersion,
		"schema_version": PolicySchemaVersion, "config": cfg, "sha256": PolicySHA256(cfgText)}, nil
}

type ConflictError struct {
	Current map[string]any
}

func (e *ConflictError) Error() string { return "VERSION_CONFLICT" }

func (s *Store) PolicyRollback(scopeType, scopeID string, targetVersion int, actor string) (map[string]any, error) {
	cur, err := queryOneMap(s.DB, `SELECT version FROM policies WHERE scope_type=$1 AND scope_id=$2`, scopeType, scopeID)
	if err != nil {
		return nil, err
	}
	if cur == nil {
		return nil, Err(404, "POLICY_NOT_FOUND", "策略不存在")
	}
	old, err := queryOneMap(s.DB, `SELECT config FROM policy_versions WHERE scope_type=$1 AND scope_id=$2 AND version=$3`, scopeType, scopeID, targetVersion)
	if err != nil {
		return nil, err
	}
	if old == nil {
		return nil, Err(404, "VERSION_NOT_FOUND", "目标版本不存在")
	}
	curVersion := toIntVal(cur["version"], 0)
	newVersion := curVersion + 1
	cfgText := asString(old["config"])
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	// 带版本谓词的更新，防止与并发更新/回滚互相覆盖（2026-12-23 审查）
	res, err := tx.Exec(`UPDATE policies SET config=$1,version=$2,updated_by=$3,updated_at=now() WHERE scope_type=$4 AND scope_id=$5 AND version=$6`,
		cfgText, newVersion, actor, scopeType, scopeID, curVersion)
	if err != nil {
		return nil, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return nil, Err(409, "VERSION_CONFLICT", "策略已被其他会话修改，请刷新后重试")
	}
	if _, err := tx.Exec(`INSERT INTO policy_versions(scope_type,scope_id,version,schema_version,config,sha256,created_by,created_at)
		VALUES($1,$2,$3,$4,$5,$6,$7,now())`, scopeType, scopeID, newVersion, PolicySchemaVersion, cfgText, PolicySHA256(cfgText), actor); err != nil {
		return nil, err
	}
	if _, err := s.auditTx(tx, actor, "policy.rollback", scopeType+"/"+scopeID, "ok",
		fmt.Sprintf("v%d -> restore v%d", toIntVal(cur["version"], 0), targetVersion)); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	var cfg any
	_ = json.Unmarshal([]byte(cfgText), &cfg)
	return map[string]any{"scope_type": scopeType, "scope_id": scopeID, "version": newVersion,
		"schema_version": PolicySchemaVersion, "config": cfg}, nil
}

// validatePolicyScopeTarget 校验分组/节点作用域目标真实存在，避免拼写错误产生孤儿策略。
func (s *Store) validatePolicyScopeTarget(scopeType, scopeID string) error {
	switch scopeType {
	case "node":
		node, err := queryOneMap(s.DB, `SELECT id FROM nodes WHERE id=$1`, scopeID)
		if err != nil {
			return err
		}
		if node == nil {
			return Err(404, "NODE_NOT_FOUND", "节点不存在")
		}
	case "group":
		var cnt int
		if err := s.DB.QueryRow(`SELECT COUNT(*) FROM nodes WHERE group_name=$1`, scopeID).Scan(&cnt); err != nil {
			return err
		}
		if cnt == 0 {
			return Err(404, "GROUP_NOT_FOUND", "分组不存在")
		}
	}
	return nil
}

// PolicyDelete 移除分组或节点级策略覆盖，使该作用域恢复继承上级策略。
func (s *Store) PolicyDelete(scopeType, scopeID, actor string) (map[string]any, error) {
	scopeType = strings.TrimSpace(scopeType)
	scopeID = strings.TrimSpace(scopeID)
	if scopeType == "global" {
		return nil, Err(400, "BAD_SCOPE", "全局策略不可删除")
	}
	if scopeType != "group" && scopeType != "node" {
		return nil, Err(400, "BAD_SCOPE", "作用域必须是 group 或 node")
	}
	if scopeID == "" {
		return nil, Err(400, "BAD_SCOPE", "作用域 ID 必填")
	}
	row, err := queryOneMap(s.DB, `SELECT version FROM policies WHERE scope_type=$1 AND scope_id=$2`, scopeType, scopeID)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "POLICY_NOT_FOUND", "策略覆盖不存在")
	}
	oldVersion := toIntVal(row["version"], 0)
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	if _, err := tx.Exec(`DELETE FROM policies WHERE scope_type=$1 AND scope_id=$2`, scopeType, scopeID); err != nil {
		return nil, err
	}
	if _, err := tx.Exec(`DELETE FROM policy_versions WHERE scope_type=$1 AND scope_id=$2`, scopeType, scopeID); err != nil {
		return nil, err
	}
	if _, err := s.auditTx(tx, actor, "policy.delete", scopeType+"/"+scopeID, "ok",
		fmt.Sprintf("删除覆盖 v%d，恢复继承", oldVersion)); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return map[string]any{"scope_type": scopeType, "scope_id": scopeID, "deleted": true}, nil
}

func (s *Store) AlertsList() (map[string]any, error) {
	rows, err := queryMapsDB(s.DB, `SELECT a.*, n.name AS node_name FROM alerts a LEFT JOIN nodes n ON n.id=a.node_id
		ORDER BY a.created_at DESC LIMIT 100`)
	if err != nil {
		return nil, err
	}
	return map[string]any{"alerts": rows}, nil
}

func (s *Store) AlertAck(id, actor string) (map[string]any, error) {
	row, err := queryOneMap(s.DB, `SELECT status,title FROM alerts WHERE id=$1`, id)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "ALERT_NOT_FOUND", "告警不存在")
	}
	if asString(row["status"]) != "firing" {
		return nil, Err(409, "ALREADY_HANDLED", "告警状态为 "+asString(row["status"]))
	}
	_, err = s.DB.Exec(`UPDATE alerts SET status='acked',acked_by=$1,acked_at=now(),updated_at=now() WHERE id=$2`, actor, id)
	if err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "alert.ack", id, "ok", asString(row["title"]))
	return map[string]any{"id": id, "status": "acked"}, nil
}

func (s *Store) Overview() (map[string]any, error) {
	var total, online, pending, firing int
	if err := s.DB.QueryRow(`SELECT COUNT(*) FROM nodes`).Scan(&total); err != nil {
		return nil, err
	}
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM nodes WHERE status='online'`).Scan(&online)
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM nodes WHERE status='pending'`).Scan(&pending)
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM alerts WHERE status='firing'`).Scan(&firing)
	audit, _ := queryMapsDB(s.DB, `SELECT id,ts,actor,action,target,result FROM audit_logs ORDER BY id DESC LIMIT 6`)
	alerts, _ := queryMapsDB(s.DB, `SELECT a.*, n.name AS node_name FROM alerts a LEFT JOIN nodes n ON n.id=a.node_id
		WHERE a.status='firing' ORDER BY a.created_at DESC LIMIT 6`)
	var policyVer int
	_ = s.DB.QueryRow(`SELECT version FROM policies WHERE scope_type='global' AND scope_id='global'`).Scan(&policyVer)
	return map[string]any{
		"nodes_total": total, "nodes_online": online, "nodes_offline": total - online - pending,
		"nodes_pending": pending, "alerts_firing": firing, "policy_version": policyVer,
		"recent_audit": audit, "firing_alerts": alerts, "server_version": "0.3.0",
	}, nil
}

func (s *Store) MetricsSummary() (map[string]float64, error) {
	out := map[string]float64{}
	var online, total, firing, auditCount int
	if err := s.DB.QueryRow(`SELECT COUNT(*) FROM nodes WHERE status='online'`).Scan(&online); err != nil {
		return nil, err
	}
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM nodes`).Scan(&total)
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM alerts WHERE status='firing'`).Scan(&firing)
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM audit_logs`).Scan(&auditCount)
	out["nodes_online"] = float64(online)
	out["nodes_total"] = float64(total)
	out["alerts_firing"] = float64(firing)
	out["audit_records"] = float64(auditCount)
	return out, nil
}

func (s *Store) OfflineWatchdog() {
	rows, err := queryMapsDB(s.DB, `SELECT id,name,last_seen FROM nodes WHERE status='online'`)
	if err != nil {
		return
	}
	for _, node := range rows {
		id := asString(node["id"])
		cfg, _, _, err := s.EffectivePolicy(id)
		if err != nil {
			continue
		}
		timeout := asFloat(toMap(cfg["agent"])["heartbeat_timeout_sec"])
		if timeout <= 0 {
			timeout = 15
		}
		last := asFloat(node["last_seen"])
		if nowEpoch()-last > timeout {
			_, _ = s.DB.Exec(`UPDATE nodes SET status='offline' WHERE id=$1`, id)
			s.auditBestEffort("system", "node.offline", id, "ok", asString(node["name"]))
			s.ensureAlert(id, "node_offline", "critical", fmt.Sprintf("%s 离线超过 %d s", asString(node["name"]), int(timeout)))
		}
	}
}
