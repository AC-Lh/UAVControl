package store

import (
	"encoding/json"
	"fmt"
	"strings"
)

// 受管服务按节点独立配置，不随策略继承，确保多台机器之间的服务清单互不混淆。

const (
	managedServiceMaxItems        = 50
	managedServiceDefaultInterval = 15
	managedServiceMinInterval     = 5
	managedServiceMaxInterval     = 300
)

// ManagedService 是某个节点上一条受管服务声明。
type ManagedService struct {
	Name          string `json:"name"`
	Label         string `json:"label"`
	Desired       string `json:"desired"`
	RestartPolicy string `json:"restart_policy"`
}

// ManagedServiceConfig 是节点的受管服务配置集合。
type ManagedServiceConfig struct {
	AutoReconcile bool
	IntervalSec   int
	Manage        []ManagedService
}

// NodeManagedConfig 读取节点的受管服务配置，无记录时返回默认值。
func (s *Store) NodeManagedConfig(nodeID string) (ManagedServiceConfig, error) {
	out := ManagedServiceConfig{AutoReconcile: true, IntervalSec: managedServiceDefaultInterval, Manage: []ManagedService{}}
	var auto bool
	var interval int
	err := s.DB.QueryRow(`SELECT auto_reconcile,interval_sec FROM node_service_config WHERE node_id=$1`, nodeID).Scan(&auto, &interval)
	if err == nil {
		out.AutoReconcile = auto
		out.IntervalSec = clampInterval(interval)
	}
	rows, err := queryMapsDB(s.DB, `SELECT name,label,desired,restart_policy FROM managed_services WHERE node_id=$1 ORDER BY name`, nodeID)
	if err != nil {
		return out, err
	}
	for _, r := range rows {
		out.Manage = append(out.Manage, ManagedService{
			Name:          asString(r["name"]),
			Label:         asString(r["label"]),
			Desired:       normalizeDesired(asString(r["desired"])),
			RestartPolicy: normalizeRestartPolicy(asString(r["restart_policy"])),
		})
	}
	return out, nil
}

func clampInterval(n int) int {
	if n < managedServiceMinInterval {
		return managedServiceMinInterval
	}
	if n > managedServiceMaxInterval {
		return managedServiceMaxInterval
	}
	return n
}

func normalizeDesired(s string) string {
	if s == "stopped" {
		return "stopped"
	}
	return "running"
}

func normalizeRestartPolicy(s string) string {
	if s == "on-failure" || s == "never" {
		return s
	}
	return "always"
}

// ManagedServicesPut 整体替换某节点的受管服务清单，并记录审计。
func (s *Store) ManagedServicesPut(nodeID string, body map[string]any, actor string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT name FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	auto := body["auto_reconcile"] != false
	interval := toIntVal(body["interval_sec"], managedServiceDefaultInterval)
	if interval < managedServiceMinInterval || interval > managedServiceMaxInterval {
		return nil, Err(400, "BAD_INTERVAL", fmt.Sprintf("巡检周期必须在 %d–%d 秒之间", managedServiceMinInterval, managedServiceMaxInterval))
	}
	rawList, ok := body["manage"].([]any)
	if !ok && body["manage"] != nil {
		return nil, Err(400, "BAD_MANAGE", "manage 必须是对象数组")
	}
	if len(rawList) > managedServiceMaxItems {
		return nil, Err(400, "TOO_MANY_SERVICES", fmt.Sprintf("受管服务最多 %d 个", managedServiceMaxItems))
	}
	items := make([]ManagedService, 0, len(rawList))
	seen := make(map[string]bool, len(rawList))
	for idx, raw := range rawList {
		m, ok := raw.(map[string]any)
		if !ok {
			return nil, Err(400, "BAD_MANAGE", fmt.Sprintf("第 %d 项必须是对象", idx+1))
		}
		name := strings.TrimSpace(asString(m["name"]))
		if !serviceNameRe.MatchString(name) {
			return nil, Err(400, "BAD_SERVICE_NAME", fmt.Sprintf("第 %d 项服务名不合法", idx+1))
		}
		if ProtectedServices[name] {
			return nil, Err(403, "PROTECTED_SERVICE", fmt.Sprintf("第 %d 项为保护名单服务，不可托管", idx+1))
		}
		if seen[name] {
			return nil, Err(400, "DUPLICATE_SERVICE", "服务重复: "+name)
		}
		seen[name] = true
		desired := asString(m["desired"])
		if desired != "running" && desired != "stopped" {
			return nil, Err(400, "BAD_DESIRED", fmt.Sprintf("第 %d 项期望状态必须是 running/stopped", idx+1))
		}
		policy := asString(m["restart_policy"])
		if policy != "always" && policy != "on-failure" && policy != "never" {
			return nil, Err(400, "BAD_RESTART_POLICY", fmt.Sprintf("第 %d 项重启策略必须是 always/on-failure/never", idx+1))
		}
		label := sanitizeText(strings.TrimSpace(asString(m["label"])), 64)
		if label == "" {
			label = name
		}
		items = append(items, ManagedService{Name: name, Label: label, Desired: desired, RestartPolicy: policy})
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
	if _, err := tx.Exec(`DELETE FROM managed_services WHERE node_id=$1`, nodeID); err != nil {
		return nil, err
	}
	for _, item := range items {
		if _, err := tx.Exec(`INSERT INTO managed_services(node_id,name,label,desired,restart_policy,updated_at)
			VALUES($1,$2,$3,$4,$5,now())`, nodeID, item.Name, item.Label, item.Desired, item.RestartPolicy); err != nil {
			return nil, err
		}
	}
	if _, err := tx.Exec(`DELETE FROM service_targets WHERE node_id=$1 AND NOT (name = ANY($2))`,
		nodeID, managedNamesArray(items)); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	detail, _ := json.Marshal(map[string]any{"auto_reconcile": auto, "interval_sec": interval, "count": len(items)})
	s.auditBestEffort(actor, "service.config", asString(node["name"]), "ok", string(detail))
	return map[string]any{
		"ok":             true,
		"node_id":        nodeID,
		"auto_reconcile": auto,
		"interval_sec":   interval,
		"count":          len(items),
	}, nil
}

// managedNamesArray 生成 pg 文本数组字面量，供 NOT (name = ANY(...)) 清理已移除的服务状态。
func managedNamesArray(items []ManagedService) string {
	if len(items) == 0 {
		return "{}"
	}
	quoted := make([]string, 0, len(items))
	for _, item := range items {
		quoted = append(quoted, `"`+strings.ReplaceAll(item.Name, `"`, `\"`)+`"`)
	}
	return "{" + strings.Join(quoted, ",") + "}"
}

// managedServiceNames 返回节点受管服务名索引。
func (s *Store) managedServiceNames(nodeID string) map[string]bool {
	cfg, err := s.NodeManagedConfig(nodeID)
	if err != nil {
		return map[string]bool{}
	}
	out := make(map[string]bool, len(cfg.Manage))
	for _, item := range cfg.Manage {
		out[item.Name] = true
	}
	return out
}

// mergeServiceTargets 以节点受管清单为准合并期望态与最近一次纠正结果。
func mergeServiceTargets(cfg ManagedServiceConfig, rows []map[string]any) []map[string]any {
	actual := make(map[string]map[string]any, len(rows))
	for _, r := range rows {
		actual[asString(r["name"])] = r
	}
	out := make([]map[string]any, 0, len(cfg.Manage))
	for _, item := range cfg.Manage {
		row := actual[item.Name]
		status, lastAction, lastResult := "unknown", "", ""
		var lastActionAt int64
		if row != nil {
			status = asString(row["status"])
			lastAction = asString(row["last_action"])
			lastResult = asString(row["last_result"])
			lastActionAt = int64(toIntVal(row["last_action_at"], 0))
		}
		label := item.Label
		if label == "" {
			label = item.Name
		}
		out = append(out, map[string]any{
			"name":           item.Name,
			"label":          label,
			"desired":        item.Desired,
			"restart_policy": item.RestartPolicy,
			"status":         status,
			"last_action":    lastAction,
			"last_action_at": lastActionAt,
			"last_result":    lastResult,
			"drifted":        status != "unknown" && status != item.Desired,
		})
	}
	return out
}
