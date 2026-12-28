package store

import (
	"encoding/json"
	"strconv"
	"strings"
)

// recordConfigReadResult 把 Agent 读取到的文件现状落库为基线快照，
// 并同步已有下发记录的漂移状态（读取结果不再只停留在 tasks.result 里）。
func (s *Store) recordConfigReadResult(nodeID, payloadJSON, detail string) {
	var payload struct {
		Path        string `json:"path"`
		RequestedBy string `json:"requested_by"`
	}
	_ = json.Unmarshal([]byte(payloadJSON), &payload)
	var res struct {
		Path    string `json:"path"`
		Content string `json:"content"`
		Sha256  string `json:"sha256"`
		Size    int    `json:"size"`
	}
	if err := json.Unmarshal([]byte(detail), &res); err != nil {
		return
	}
	path := strings.TrimSpace(res.Path)
	if path == "" {
		path = strings.TrimSpace(payload.Path)
	}
	if path == "" || res.Content == "" {
		return
	}
	sha := strings.TrimSpace(res.Sha256)
	if sha == "" {
		sha = sha256Text(res.Content)
	}
	size := res.Size
	if size <= 0 {
		size = len([]byte(res.Content))
	}
	_, err := s.DB.Exec(`INSERT INTO config_observed(node_id,path,content,sha256,size,observed_by,observed_at)
		VALUES($1,$2,$3,$4,$5,$6,now())
		ON CONFLICT(node_id,path) DO UPDATE SET content=excluded.content,sha256=excluded.sha256,
		size=excluded.size,observed_by=excluded.observed_by,observed_at=now()`,
		nodeID, path, res.Content, sha, size, payload.RequestedBy)
	if err != nil {
		return
	}
	var desired, curStatus string
	if err := s.DB.QueryRow(`SELECT sha256,status FROM config_files WHERE node_id=$1 AND path=$2`, nodeID, path).Scan(&desired, &curStatus); err != nil {
		return
	}
	if curStatus == "pending" {
		return
	}
	newStatus := "applied"
	if desired != sha {
		newStatus = "drift"
	}
	if newStatus != curStatus {
		_, _ = s.DB.Exec(`UPDATE config_files SET status=$1 WHERE node_id=$2 AND path=$3`, newStatus, nodeID, path)
	}
	actor := strings.TrimSpace(payload.RequestedBy)
	if actor == "" {
		actor = "agent"
	}
	s.auditBestEffort(actor, "config.read.result", nodeID+":"+path, "ok",
		"sha256="+sha+" size="+strconv.Itoa(size))
}
