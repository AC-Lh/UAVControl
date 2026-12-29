package store

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"regexp"
	"sort"
	"strings"
	"time"
)

//go:embed schema.sql
var schemaSQL string

//go:embed migrations/*.sql
var migrationFS embed.FS

var (
	nodeNameRe    = regexp.MustCompile(`^[A-Za-z0-9_.-]{1,64}$`)
	serviceNameRe = regexp.MustCompile(`^[A-Za-z0-9_.@-]{1,128}$`)
)

// boolColumns 是存储为 SQLite INTEGER 0/1 的布尔列，扫描时还原为 Go bool。
var boolColumns = map[string]bool{
	"auto_approve":     true,
	"revoked":          true,
	"truncated":        true,
	"cancel_requested": true,
	"auto_reconcile":   true,
}

var ProtectedServices = map[string]bool{
	"hwm-agent": true, "HWM Agent": true, "hwm-agent.exe": true,
}

var ProtectedProcesses = map[string]bool{
	"system": true, "idle": true, "registry": true, "memory compression": true,
	"csrss.exe": true, "wininit.exe": true, "lsass.exe": true, "smss.exe": true,
	"services.exe": true, "winlogon.exe": true, "hwm-agent": true, "hwm-agent.exe": true,
}

type APIError struct {
	Status  int
	Code    string
	Message string
}

func (e *APIError) Error() string { return e.Code + ": " + e.Message }

func Err(status int, code, msg string) error {
	return &APIError{Status: status, Code: code, Message: msg}
}

type Store struct {
	DB *sql.DB
	// AuditKey 非空时审计链使用 HMAC-SHA256（防有 DB 权限者重算哈希链）；
	// 为空时保留旧 SHA-256 链以兼容既有数据库。
	AuditKey []byte
}

func Open(dsn string) (*Store, error) {
	if dsn == "" {
		dsn = "hwm.db"
	}
	if strings.HasPrefix(dsn, "postgres://") || strings.HasPrefix(dsn, "postgresql://") || strings.Contains(dsn, "host=") {
		return nil, fmt.Errorf("数据库已迁移到 SQLite：请将 DSN 改为本地文件路径（如 hwm.db），不再支持 PostgreSQL: %s", dsn)
	}
	db, err := sql.Open("hwm-sqlite", sqliteURI(dsn))
	if err != nil {
		return nil, err
	}
	// SQLite 单写者：限制单连接，规避并发写锁竞争；本服务的写入频率下无吞吐影响
	db.SetMaxOpenConns(1)
	db.SetMaxIdleConns(1)
	if err := db.Ping(); err != nil {
		db.Close()
		return nil, err
	}
	s := &Store{DB: db}
	if key := os.Getenv("HWM_AUDIT_HMAC_KEY"); key != "" {
		s.AuditKey = []byte(key)
	} else {
		fmt.Fprintln(os.Stderr, "[hwm-store] 警告: 未设置 HWM_AUDIT_HMAC_KEY，审计链使用无密钥 SHA-256（建议生产配置）")
	}
	if err := s.migrate(); err != nil {
		db.Close()
		return nil, err
	}
	if err := s.Seed(); err != nil {
		db.Close()
		return nil, err
	}
	return s, nil
}

func (s *Store) Close() error { return s.DB.Close() }

func (s *Store) migrate() error {
	// 编号迁移基线：schema_migrations 已存在，版本号按升序执行，禁止散落 ALTER。
	if _, err := s.DB.Exec(`CREATE TABLE IF NOT EXISTS schema_migrations (
		version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)`); err != nil {
		return fmt.Errorf("migrate schema_migrations: %w", err)
	}
	// v1：基础表结构（CREATE IF NOT EXISTS 幂等，兼容已有库文件）
	for _, stmt := range strings.Split(schemaSQL, ";") {
		stmt = strings.TrimSpace(stmt)
		if stmt == "" {
			continue
		}
		if _, err := s.DB.Exec(stmt); err != nil {
			return fmt.Errorf("migrate v1: %w", err)
		}
	}
	// 兼容旧库的两处历史列补齐（新库已内置，重复添加时忽略）
	if _, err := s.DB.Exec(`ALTER TABLE nodes ADD COLUMN agent_token_hash TEXT NOT NULL DEFAULT ''`); err != nil && !strings.Contains(err.Error(), "duplicate column") {
		return fmt.Errorf("migrate alter nodes: %w", err)
	}
	if _, err := s.DB.Exec(`ALTER TABLE nodes ADD COLUMN allowed_roots TEXT NOT NULL DEFAULT '[]'`); err != nil && !strings.Contains(err.Error(), "duplicate column") {
		return fmt.Errorf("migrate alter nodes allowed_roots: %w", err)
	}
	if _, err := s.DB.Exec(`CREATE INDEX IF NOT EXISTS idx_nodes_agent_token ON nodes(agent_token_hash)`); err != nil {
		return fmt.Errorf("migrate index nodes: %w", err)
	}
	if _, err := s.DB.Exec(`INSERT OR IGNORE INTO schema_migrations(version, applied_at) VALUES(1, now())`); err != nil {
		return fmt.Errorf("migrate record v1: %w", err)
	}
	entries, err := migrationFS.ReadDir("migrations")
	if err != nil {
		return fmt.Errorf("migrate read dir: %w", err)
	}
	names := make([]string, 0, len(entries))
	for _, e := range entries {
		if !e.IsDir() && strings.HasSuffix(e.Name(), ".sql") {
			names = append(names, e.Name())
		}
	}
	sort.Strings(names)
	for _, name := range names {
		var version int
		if _, err := fmt.Sscanf(name, "%d_", &version); err != nil || version <= 1 {
			return fmt.Errorf("migrate invalid version filename %s", name)
		}
		var applied int
		if err := s.DB.QueryRow(`SELECT COUNT(1) FROM schema_migrations WHERE version=$1`, version).Scan(&applied); err != nil {
			return fmt.Errorf("migrate check version %d: %w", version, err)
		}
		if applied > 0 {
			continue
		}
		data, err := migrationFS.ReadFile("migrations/" + name)
		if err != nil {
			return fmt.Errorf("migrate read %s: %w", name, err)
		}
		tx, err := s.DB.Begin()
		if err != nil {
			return err
		}
		for _, stmt := range strings.Split(string(data), ";") {
			stmt = strings.TrimSpace(stmt)
			if stmt == "" {
				continue
			}
			if _, err := tx.Exec(stmt); err != nil {
				_ = tx.Rollback()
				return fmt.Errorf("migrate v%d (%s): %w", version, name, err)
			}
		}
		if _, err := tx.Exec(`INSERT INTO schema_migrations(version, applied_at) VALUES($1, now())`, version); err != nil {
			_ = tx.Rollback()
			return fmt.Errorf("migrate record v%d: %w", version, err)
		}
		if err := tx.Commit(); err != nil {
			return fmt.Errorf("migrate commit v%d: %w", version, err)
		}
	}
	if err := s.cleanupLegacyPolicyServices(); err != nil {
		return err
	}
	return nil
}

// cleanupLegacyPolicyServices 清理旧版策略中残留的 services 段。
// 受管服务已改为按节点独立配置，不再从策略继承，避免多台机器的服务清单互相混淆。
func (s *Store) cleanupLegacyPolicyServices() error {
	rows, err := s.DB.Query(`SELECT scope_type, scope_id, config FROM policies WHERE config LIKE '%"services"%'`)
	if err != nil {
		return nil
	}
	type policyRow struct{ scopeType, scopeID, config string }
	var items []policyRow
	for rows.Next() {
		var it policyRow
		if rows.Scan(&it.scopeType, &it.scopeID, &it.config) == nil {
			items = append(items, it)
		}
	}
	rows.Close()
	for _, it := range items {
		var m map[string]any
		if json.Unmarshal([]byte(it.config), &m) != nil {
			continue
		}
		if _, ok := m["services"]; !ok {
			continue
		}
		delete(m, "services")
		b, err := json.Marshal(m)
		if err != nil {
			continue
		}
		if _, err := s.DB.Exec(`UPDATE policies SET config=$1 WHERE scope_type=$2 AND scope_id=$3`,
			string(b), it.scopeType, it.scopeID); err != nil {
			return fmt.Errorf("migrate cleanup policy services: %w", err)
		}
	}
	return nil
}

func (s *Store) Seed() error {
	if _, err := s.DB.Exec(`INSERT INTO policies(scope_type,scope_id,schema_version,config,version,updated_by,updated_at)
		VALUES('global','global',$1,$2,1,'system',now()) ON CONFLICT (scope_type,scope_id) DO NOTHING`,
		PolicySchemaVersion, mustJSON(DefaultPolicy)); err != nil {
		return err
	}
	return nil
}

func mustJSON(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

func nowEpoch() float64 {
	return float64(time.Now().UnixNano()) / 1e9
}

func tokenHash(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

func randomToken(n int) string {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		// 安全随机源不可用时必须硬失败：回退时间戳等可预测值会让会话/注册/节点令牌被猜中。
		panic(fmt.Sprintf("crypto/rand unavailable: %v", err))
	}
	return base64.RawURLEncoding.EncodeToString(b)
}

func randomID(prefix string, n int) string {
	return prefix + "-" + hex.EncodeToString([]byte(randomToken(n)))[:10]
}

func queryMaps(rows *sql.Rows) ([]map[string]any, error) {
	defer rows.Close()
	cols, err := rows.Columns()
	if err != nil {
		return nil, err
	}
	out := make([]map[string]any, 0)
	for rows.Next() {
		vals := make([]any, len(cols))
		ptrs := make([]any, len(cols))
		for i := range vals {
			ptrs[i] = &vals[i]
		}
		if err := rows.Scan(ptrs...); err != nil {
			return nil, err
		}
		m := make(map[string]any, len(cols))
		for i, c := range cols {
			switch v := vals[i].(type) {
			case []byte:
				m[c] = string(v)
			case time.Time:
				m[c] = math.Round(float64(v.UnixNano())/1e6) / 1000
			case string:
				// SQLite 时间列以 dbTimeLayout TEXT 存储，解析回毫秒数保持 API JSON 形状不变
				if t, ok := parseDBTime(v); ok {
					m[c] = math.Round(float64(t.UnixNano())/1e6) / 1000
				} else {
					m[c] = v
				}
			default:
				m[c] = v
			}
			// SQLite 无 BOOLEAN 类型：0/1 还原为布尔，保持 API JSON 形状不变
			if boolColumns[c] {
				if n, ok := m[c].(int64); ok {
					m[c] = n == 1
				}
			}
		}
		out = append(out, m)
	}
	return out, rows.Err()
}

func queryMapsDB(db *sql.DB, query string, args ...any) ([]map[string]any, error) {
	rows, err := db.Query(query, args...)
	if err != nil {
		return nil, err
	}
	return queryMaps(rows)
}

func queryOneMap(db *sql.DB, query string, args ...any) (map[string]any, error) {
	rows, err := db.Query(query, args...)
	if err != nil {
		return nil, err
	}
	list, err := queryMaps(rows)
	if err != nil {
		return nil, err
	}
	if len(list) == 0 {
		return nil, nil
	}
	return list[0], nil
}

func asFloat(v any) float64 {
	switch n := v.(type) {
	case float64:
		return n
	case float32:
		return float64(n)
	case int64:
		return float64(n)
	case int:
		return float64(n)
	case nil:
		return 0
	default:
		return 0
	}
}

func asString(v any) string {
	if v == nil {
		return ""
	}
	if s, ok := v.(string); ok {
		return s
	}
	return fmt.Sprint(v)
}

// ---------------- 审计 ----------------
func (s *Store) auditTx(tx *sql.Tx, actor, action, target, result, detail string) (string, error) {
	prev := "GENESIS"
	var last sql.NullString
	if err := tx.QueryRow(`SELECT record_hash FROM audit_logs ORDER BY id DESC LIMIT 1`).Scan(&last); err == nil && last.Valid {
		prev = last.String
	}
	now := time.Now()
	// 先取整到毫秒，哈希与存储文本都从同一取整值派生，保证 VerifyAudit 重算一致
	tsMs := math.Round(float64(now.UnixNano()) / 1e6)
	ts := tsMs / 1000
	payload, _ := json.Marshal(map[string]any{
		"ts": ts, "actor": actor, "action": action, "target": target, "result": result, "detail": detail,
	})
	recHash := s.auditHash(prev, payload)
	if _, err := tx.Exec(`INSERT INTO audit_logs(ts,actor,action,target,result,detail,prev_hash,record_hash)
		VALUES($1,$2,$3,$4,$5,$6,$7,$8)`,
		time.UnixMilli(int64(tsMs)).UTC().Format(dbTimeLayout), actor, action, target, result, detail, prev, recHash); err != nil {
		return "", err
	}
	return recHash, nil
}

// auditHash 计算链式记录哈希：配置了 AuditKey 时用 HMAC-SHA256，否则回退 SHA-256。
func (s *Store) auditHash(prev string, payload []byte) string {
	if len(s.AuditKey) > 0 {
		mac := hmac.New(sha256.New, s.AuditKey)
		mac.Write([]byte(prev))
		mac.Write(payload)
		return hex.EncodeToString(mac.Sum(nil))
	}
	sum := sha256.Sum256(append([]byte(prev), payload...))
	return hex.EncodeToString(sum[:])
}

// AuditBestEffort 写审计失败时记录到 stderr，避免静默丢失（鉴权/权限拦截等跨包调用入口）。
func (s *Store) AuditBestEffort(actor, action, target, result, detail string) {
	if err := s.Audit(actor, action, target, result, detail); err != nil {
		fmt.Fprintf(os.Stderr, "[hwm-store] 审计写入失败 action=%s target=%s: %v\n", action, target, err)
	}
}

// auditBestEffort 写审计失败时记录到 stderr，避免静默丢失（原 `_ = s.Audit`）。
func (s *Store) auditBestEffort(actor, action, target, result, detail string) {
	s.AuditBestEffort(actor, action, target, result, detail)
}

func (s *Store) Audit(actor, action, target, result, detail string) error {
	tx, err := s.DB.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if _, err := s.auditTx(tx, actor, action, target, result, detail); err != nil {
		return err
	}
	return tx.Commit()
}

func (s *Store) VerifyAudit() (map[string]any, error) {
	// 流式校验：逐行扫描，不把整张审计表加载进内存（H13）
	rows, err := s.DB.Query(`SELECT id,ts,actor,action,target,result,detail,prev_hash,record_hash FROM audit_logs ORDER BY id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	prev := "GENESIS"
	count := 0
	for rows.Next() {
		var id any
		var tsStr string
		var actor, action, target, result, detail, prevHash, recordHash string
		if err := rows.Scan(&id, &tsStr, &actor, &action, &target, &result, &detail, &prevHash, &recordHash); err != nil {
			return nil, err
		}
		tsTime, ok := parseDBTime(tsStr)
		if !ok {
			return map[string]any{"ok": false, "count": count, "broken_id": id,
				"expected": "", "actual": recordHash}, nil
		}
		ts := math.Round(float64(tsTime.UnixNano())/1e6) / 1000
		count++
		payload, _ := json.Marshal(map[string]any{
			"ts": ts, "actor": actor, "action": action,
			"target": target, "result": result, "detail": detail,
		})
		expected := s.auditHash(prev, payload)
		if expected != recordHash || prev != prevHash {
			return map[string]any{"ok": false, "count": count, "broken_id": id,
				"expected": expected, "actual": recordHash}, nil
		}
		prev = recordHash
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return map[string]any{"ok": true, "count": count, "head_hash": prev}, nil
}

func (s *Store) AuditList(limit int) (map[string]any, error) {
	list, err := queryMapsDB(s.DB, `SELECT id,ts,actor,action,target,result,detail,prev_hash,record_hash
		FROM audit_logs ORDER BY id DESC LIMIT $1`, limit)
	if err != nil {
		return nil, err
	}
	return map[string]any{"logs": list}, nil
}

func (s *Store) AuditAnchors(limit int) (map[string]any, error) {
	list, err := queryMapsDB(s.DB, `SELECT id,ts,head_hash,count FROM audit_anchors ORDER BY id DESC LIMIT $1`, limit)
	if err != nil {
		return nil, err
	}
	return map[string]any{"anchors": list}, nil
}

func (s *Store) WriteAnchor() error {
	head := "GENESIS"
	var last sql.NullString
	_ = s.DB.QueryRow(`SELECT record_hash FROM audit_logs ORDER BY id DESC LIMIT 1`).Scan(&last)
	if last.Valid {
		head = last.String
	}
	var count int
	if err := s.DB.QueryRow(`SELECT COUNT(*) FROM audit_logs`).Scan(&count); err != nil {
		return err
	}
	_, err := s.DB.Exec(`INSERT INTO audit_anchors(ts,head_hash,count) VALUES(now(),$1,$2)`, head, count)
	return err
}

func csvSafe(v any) string {
	text := asString(v)
	if text != "" {
		switch text[0] {
		case '=', '+', '-', '@', '\t', '\r':
			return "'" + text
		}
	}
	return text
}

func (s *Store) AuditExport(format string) (string, string, error) {
	// 流式导出：逐行读取并按目标格式增量拼接，避免整表进内存（H13）
	rows, err := s.DB.Query(`SELECT id,ts,actor,action,target,result,detail,record_hash FROM audit_logs ORDER BY id`)
	if err != nil {
		return "", "", err
	}
	defer rows.Close()
	var b strings.Builder
	isJSON := format == "json"
	if isJSON {
		b.WriteString("{\n  \"logs\": [")
	} else {
		b.WriteString("id,ts,time,actor,action,target,result,detail,record_hash\n")
	}
	first := true
	for rows.Next() {
		var id any
		var tsStr string
		var actor, action, target, result, detail, recordHash string
		if err := rows.Scan(&id, &tsStr, &actor, &action, &target, &result, &detail, &recordHash); err != nil {
			return "", "", err
		}
		tsTime, ok := parseDBTime(tsStr)
		if !ok {
			return "", "", fmt.Errorf("审计时间戳格式异常: %s", tsStr)
		}
		ts := math.Round(float64(tsTime.UnixNano())/1e6) / 1000
		if isJSON {
			entry, _ := json.Marshal(map[string]any{
				"id": id, "ts": ts, "actor": actor, "action": action,
				"target": target, "result": result, "detail": detail,
				"record_hash": recordHash,
			})
			if !first {
				b.WriteString(",")
			}
			b.WriteString("\n    ")
			b.Write(entry)
			first = false
			continue
		}
		tstr := time.Unix(int64(ts), 0).Format("2006-01-02 15:04:05")
		row := []string{
			asString(id), fmt.Sprintf("%.3f", ts), tstr,
			csvSafe(actor), csvSafe(action), csvSafe(target),
			csvSafe(result), csvSafe(detail), recordHash,
		}
		for i := range row {
			row[i] = `"` + strings.ReplaceAll(row[i], `"`, `""`) + `"`
		}
		b.WriteString(strings.Join(row, ",") + "\n")
	}
	if err := rows.Err(); err != nil {
		return "", "", err
	}
	if isJSON {
		if !first {
			b.WriteString("\n  ")
		}
		b.WriteString("]\n}")
		return "application/json; charset=utf-8", b.String(), nil
	}
	return "text/csv; charset=utf-8", b.String(), nil
}

// ---------------- 注册令牌 ----------------
func (s *Store) TokenCreate(group, nodeType, note string, ttlMinutes int, auto bool, actor string) (map[string]any, error) {
	if ttlMinutes < 1 {
		ttlMinutes = 30
	}
	if ttlMinutes > 1440 {
		ttlMinutes = 1440
	}
	if group == "" {
		group = "未分组"
	}
	if nodeType != "host" && nodeType != "workstation" {
		nodeType = "host"
	}
	plain := "enr-" + randomToken(24)
	tid := randomID("tok", 5)
	expires := time.Now().Add(time.Duration(ttlMinutes) * time.Minute)
	if _, err := s.DB.Exec(`INSERT INTO enrollment_tokens(id,token_hash,group_name,node_type,note,auto_approve,created_by,created_at,expires_at)
		VALUES($1,$2,$3,$4,$5,$6,$7,now(),$8)`, tid, tokenHash(plain), group, nodeType, note, auto, actor, expires); err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "enroll_token.create", tid, "ok", fmt.Sprintf("ttl=%dm auto=%v", ttlMinutes, auto))
	return map[string]any{"id": tid, "token": plain, "group_name": group, "node_type": nodeType,
		"expires_at": float64(expires.UnixNano()) / 1e9, "auto_approve": auto}, nil
}

func (s *Store) TokenList() (map[string]any, error) {
	rows, err := queryMapsDB(s.DB, `SELECT id,group_name,node_type,note,auto_approve,created_by,created_at,expires_at,used_at,used_by,revoked
		FROM enrollment_tokens ORDER BY created_at DESC LIMIT 100`)
	if err != nil {
		return nil, err
	}
	return map[string]any{"tokens": rows}, nil
}

func (s *Store) TokenRevoke(id, actor string) error {
	res, err := s.DB.Exec(`UPDATE enrollment_tokens SET revoked=true WHERE id=$1`, id)
	if err != nil {
		return err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return Err(404, "TOKEN_NOT_FOUND", "令牌不存在")
	}
	return s.Audit(actor, "enroll_token.revoke", id, "ok", "")
}

// ---------------- 节点 ----------------
func (s *Store) Enroll(body map[string]any) (map[string]any, error) {
	if osName := strings.ToLower(asString(body["os"])); strings.Contains(osName, "linux") || strings.Contains(osName, "darwin") {
		return nil, Err(400, "WINDOWS_ONLY", "该管理端仅支持 Windows 主机，拒绝非 Windows Agent 注册")
	}
	plain := asString(body["token"])
	name := sanitizeText(asString(body["name"]), 64)
	if !nodeNameRe.MatchString(name) {
		return nil, Err(400, "BAD_NAME", "节点名需为 1–64 位字母/数字/._-")
	}
	labels := sanitizeText(asString(body["labels"]), 256)
	groupReq := sanitizeText(asString(body["group"]), 64)
	var tokID, tokGroup, tokType string
	var autoInt, revokedInt int64
	var usedAtStr sql.NullString
	var expiresStr string
	err := s.DB.QueryRow(`SELECT id,group_name,node_type,auto_approve,revoked,used_at,expires_at
		FROM enrollment_tokens WHERE token_hash=$1`, tokenHash(plain)).Scan(&tokID, &tokGroup, &tokType, &autoInt, &revokedInt, &usedAtStr, &expiresStr)
	if err != nil || revokedInt == 1 || usedAtStr.Valid {
		// 无效令牌不写审计：避免攻击者刷审计日志（H14，限流在 server 层）
		return nil, Err(403, "ENROLL_DENIED", "注册令牌无效、已使用或已过期")
	}
	expires, expiresOK := parseDBTime(expiresStr)
	if !expiresOK || expires.Before(time.Now()) {
		return nil, Err(403, "ENROLL_DENIED", "注册令牌无效、已使用或已过期")
	}
	auto := autoInt == 1
	var exists int
	_ = s.DB.QueryRow(`SELECT COUNT(*) FROM nodes WHERE name=$1`, name).Scan(&exists)
	if exists > 0 {
		return nil, Err(409, "NODE_EXISTS", "节点名已存在")
	}
	nodeID := randomID("node", 5)
	agentToken := "agt-" + randomToken(32)
	status := "pending"
	var approvedAt any
	approvedBy := any(nil)
	if auto {
		status = "offline"
		approvedAt = time.Now()
		approvedBy = "token:auto"
	}
	group := groupReq
	if group == "" {
		group = tokGroup
	}
	if group == "" {
		group = "未分组"
	}
	nodeType := asString(body["type"])
	if nodeType != "host" && nodeType != "workstation" {
		nodeType = tokType
	}
	version := sanitizeText(asString(body["version"]), 32)
	if version == "" {
		version = "0.0.0"
	}
	ip := asString(body["ip"])
	if ip == "" {
		ip = "127.0.0.1"
	}
	tx, err := s.DB.Begin()
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	res, err := tx.Exec(`UPDATE enrollment_tokens SET used_at=now(),used_by=$1
		WHERE id=$2 AND used_at IS NULL AND revoked=false AND expires_at>now()`, nodeID, tokID)
	if err != nil {
		return nil, err
	}
	if n, _ := res.RowsAffected(); n == 0 {
		return nil, Err(403, "ENROLL_DENIED", "注册令牌无效、已使用或已过期")
	}
	if _, err := tx.Exec(`INSERT INTO nodes(id,name,type,group_name,labels,status,agent_version,os,ip,last_seen,enrolled_at,approved_at,approved_by,agent_token_hash)
		VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,now(),now(),$10,$11,$12)`,
		nodeID, name, nodeType, group, labels, status, version, sanitizeText(asString(body["os"]), 64), ip, approvedAt, approvedBy, tokenHash(agentToken)); err != nil {
		msg := strings.ToLower(err.Error())
		if strings.Contains(msg, "duplicate") || strings.Contains(msg, "unique constraint") {
			return nil, Err(409, "NODE_EXISTS", "节点名已存在")
		}
		return nil, err
	}
	services := []string{"hwm-agent", "vision_service", "mediamtx", "srt-relay"}
	if nodeType == "workstation" {
		services = []string{"HWM Agent", "PlanMap", "Spooler"}
	}
	for _, svc := range services {
		_, _ = tx.Exec(`INSERT INTO services(node_id,name,status,updated_at) VALUES($1,$2,'running',now()) ON CONFLICT DO NOTHING`, nodeID, svc)
	}
	if _, err := s.auditTx(tx, "agent:"+name, "node.enroll", nodeID, "ok", "group="+group+" status="+status); err != nil {
		return nil, err
	}
	if err := tx.Commit(); err != nil {
		return nil, err
	}
	return map[string]any{"node_id": nodeID, "agent_token": agentToken, "status": status, "protocol_version": 1,
		"schema_version": PolicySchemaVersion, "heartbeat_interval_sec": 2, "metrics_interval_sec": 2}, nil
}

// AuthenticateAgent 校验节点 Agent 令牌，返回节点 id/name/status。
func (s *Store) AuthenticateAgent(token string) (map[string]any, error) {
	if token == "" {
		return nil, nil
	}
	row, err := queryOneMap(s.DB, `SELECT id,name,status FROM nodes WHERE agent_token_hash=$1`, tokenHash(token))
	if err != nil {
		return nil, err
	}
	return row, nil
}

func (s *Store) NodeAction(nodeID, action, actor string) (map[string]any, error) {
	row, err := queryOneMap(s.DB, `SELECT name,status FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if row == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	name := asString(row["name"])
	status := asString(row["status"])
	switch action {
	case "approve":
		if status != "pending" {
			return nil, Err(409, "BAD_STATE", "仅待审批节点可批准")
		}
		_, err = s.DB.Exec(`UPDATE nodes SET status='offline',approved_at=now(),approved_by=$1 WHERE id=$2`, actor, nodeID)
	case "reject":
		if status != "pending" {
			return nil, Err(409, "BAD_STATE", "仅待审批节点可拒绝")
		}
		_, err = s.DB.Exec(`UPDATE nodes SET status='rejected' WHERE id=$1`, nodeID)
	case "disable":
		_, err = s.DB.Exec(`UPDATE nodes SET status='disabled' WHERE id=$1`, nodeID)
	case "enable":
		_, err = s.DB.Exec(`UPDATE nodes SET status='offline' WHERE id=$1`, nodeID)
	case "delete":
		_, err = s.DB.Exec(`DELETE FROM nodes WHERE id=$1`, nodeID)
	default:
		return nil, Err(400, "BAD_ACTION", "未知动作")
	}
	if err != nil {
		return nil, err
	}
	s.auditBestEffort(actor, "node."+action, nodeID, "ok", name)
	if action == "delete" {
		return map[string]any{"ok": true, "status": "deleted"}, nil
	}
	var newStatus string
	_ = s.DB.QueryRow(`SELECT status FROM nodes WHERE id=$1`, nodeID).Scan(&newStatus)
	return map[string]any{"ok": true, "status": newStatus}, nil
}

func (s *Store) NodeUpdate(nodeID, name, group, labels string, actor string) error {
	row, err := queryOneMap(s.DB, `SELECT name,group_name,labels FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return err
	}
	if row == nil {
		return Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	if name == "" {
		name = asString(row["name"])
	}
	if !nodeNameRe.MatchString(name) {
		return Err(400, "BAD_NAME", "节点名需为 1–64 位字母/数字/._-")
	}
	if name != asString(row["name"]) {
		var n int
		_ = s.DB.QueryRow(`SELECT COUNT(*) FROM nodes WHERE name=$1`, name).Scan(&n)
		if n > 0 {
			return Err(409, "NODE_EXISTS", "节点名已存在")
		}
	}
	if group == "" {
		group = asString(row["group_name"])
	}
	if labels == "" {
		labels = asString(row["labels"])
	}
	if _, err := s.DB.Exec(`UPDATE nodes SET name=$1,group_name=$2,labels=$3 WHERE id=$4`, name, group, labels, nodeID); err != nil {
		return err
	}
	return s.Audit(actor, "node.update", nodeID, "ok", "name="+name)
}

func (s *Store) NodesList() (map[string]any, error) {
	rows, err := queryMapsDB(s.DB, `
		SELECT n.id, n.name, n.type, n.group_name, n.labels, n.status, n.agent_version, n.os, n.ip,
		       n.mac, n.wol_enabled, n.power_state,
		       n.last_seen, n.enrolled_at, n.approved_at, n.approved_by, n.policy_version, n.policy_hash,
		       m.cpu_pct, m.mem_pct, m.disk_pct, m.net_rx_bps, m.net_tx_bps, m.ts AS metric_ts
		FROM nodes n LEFT JOIN metrics m ON m.rowid = (
			SELECT rowid FROM metrics WHERE node_id=n.id ORDER BY ts DESC LIMIT 1
		) ORDER BY n.name`)
	if err != nil {
		return nil, err
	}
	for _, node := range rows {
		cfg, ver, hash, err := s.EffectivePolicy(asString(node["id"]))
		if err == nil {
			_ = cfg
			node["policy_effective_version"] = ver
			node["policy_synced"] = asString(node["policy_hash"]) != "" && asString(node["policy_hash"]) == hash
		}
	}
	return map[string]any{"nodes": rows}, nil
}

func (s *Store) NodeDetail(nodeID string) (map[string]any, error) {
	node, err := queryOneMap(s.DB, `SELECT id,name,type,group_name,labels,status,agent_version,os,ip,last_seen,
		mac,wol_enabled,power_state,
		enrolled_at,approved_at,approved_by,policy_version,policy_hash,allowed_roots FROM nodes WHERE id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	if node == nil {
		return nil, Err(404, "NODE_NOT_FOUND", "节点不存在")
	}
	metrics, err := queryMapsDB(s.DB, `SELECT node_id,ts,cpu_pct,mem_pct,disk_pct,net_rx_bps,net_tx_bps,load1
		FROM metrics WHERE node_id=$1 ORDER BY ts DESC LIMIT 60`, nodeID)
	if err != nil {
		return nil, err
	}
	for i, j := 0, len(metrics)-1; i < j; i, j = i+1, j-1 {
		metrics[i], metrics[j] = metrics[j], metrics[i]
	}
	procs, err := queryMapsDB(s.DB, `SELECT pid,name,exe,cmdline,cpu_pct,mem_mb,username AS user
		FROM processes WHERE node_id=$1 ORDER BY cpu_pct DESC`, nodeID)
	if err != nil {
		return nil, err
	}
	services, err := queryMapsDB(s.DB, `SELECT name,status,updated_at FROM services WHERE node_id=$1 ORDER BY name`, nodeID)
	if err != nil {
		return nil, err
	}
	targets, err := queryMapsDB(s.DB, `SELECT name,status,last_action,last_action_at,last_result FROM service_targets WHERE node_id=$1`, nodeID)
	if err != nil {
		return nil, err
	}
	configs, err := queryMapsDB(s.DB, `SELECT path,sha256,version,status,updated_by,updated_at FROM config_files WHERE node_id=$1 ORDER BY path`, nodeID)
	if err != nil {
		return nil, err
	}
	cfg, ver, hash, err := s.EffectivePolicy(nodeID)
	if err != nil {
		return nil, err
	}
	managedCfg, err := s.NodeManagedConfig(nodeID)
	if err != nil {
		return nil, err
	}
	programCfg, err := s.NodeProgramsConfig(nodeID)
	if err != nil {
		return nil, err
	}
	var allowedRoots []string
	if rawRoots := asString(node["allowed_roots"]); rawRoots != "" {
		_ = json.Unmarshal([]byte(rawRoots), &allowedRoots)
	}
	if allowedRoots == nil {
		allowedRoots = []string{}
	}
	node["allowed_roots"] = allowedRoots
	node["metrics"] = metrics
	node["processes"] = procs
	node["services"] = services
	node["configs"] = configs
	node["policy_effective_version"] = ver
	node["policy_effective_hash"] = hash
	node["policy_synced"] = asString(node["policy_hash"]) != "" && asString(node["policy_hash"]) == hash
	node["effective_policy"] = cfg
	node["service_targets"] = mergeServiceTargets(managedCfg, targets)
	node["services_auto_reconcile"] = managedCfg.AutoReconcile
	node["services_interval_sec"] = managedCfg.IntervalSec
	node["programs"] = programCfg.Manage
	node["programs_auto_reconcile"] = programCfg.AutoReconcile
	node["programs_interval_sec"] = programCfg.IntervalSec
	return map[string]any{"node": node}, nil
}

func sanitizeText(v string, max int) string {
	v = strings.Map(func(r rune) rune {
		if r < 0x20 && r != '\t' && r != '\n' && r != '\r' {
			return -1
		}
		return r
	}, v)
	v = strings.TrimSpace(v)
	runes := []rune(v)
	if len(runes) > max {
		v = string(runes[:max])
	}
	return v
}

func sanitizeTextBytes(b []byte, max int) string { return sanitizeText(string(b), max) }

func isNoRows(err error) bool { return errors.Is(err, sql.ErrNoRows) }
