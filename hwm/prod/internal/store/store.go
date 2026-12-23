package store

import (
	"crypto/hmac"
	"crypto/pbkdf2"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"regexp"
	"strings"
	"time"

	_ "github.com/lib/pq"
)

//go:embed schema.sql
var schemaSQL string

const PBKDF2Iter = 200000

var (
	usernameRe    = regexp.MustCompile(`^[A-Za-z0-9_.-]{3,32}$`)
	nodeNameRe    = regexp.MustCompile(`^[A-Za-z0-9_.-]{1,64}$`)
	serviceNameRe = regexp.MustCompile(`^[A-Za-z0-9_.@-]{1,128}$`)
)

var RoleNames = map[string]string{
	"admin":    "超级管理员",
	"operator": "运维操作员",
	"viewer":   "只读观察员",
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
	DB         *sql.DB
	SessionTTL time.Duration
	// AuditKey 非空时审计链使用 HMAC-SHA256（防有 DB 权限者重算哈希链）；
	// 为空时保留旧 SHA-256 链以兼容既有数据库。
	AuditKey []byte
}

func Open(dsn string) (*Store, error) {
	db, err := sql.Open("postgres", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(25)
	db.SetMaxIdleConns(10)
	db.SetConnMaxLifetime(30 * time.Minute)
	if err := db.Ping(); err != nil {
		db.Close()
		return nil, err
	}
	s := &Store{DB: db, SessionTTL: 12 * time.Hour}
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
	for _, stmt := range strings.Split(schemaSQL, ";") {
		stmt = strings.TrimSpace(stmt)
		if stmt == "" {
			continue
		}
		if _, err := s.DB.Exec(stmt); err != nil {
			return fmt.Errorf("migrate: %w", err)
		}
	}
	if _, err := s.DB.Exec(`ALTER TABLE nodes ADD COLUMN IF NOT EXISTS agent_token_hash TEXT NOT NULL DEFAULT ''`); err != nil {
		return fmt.Errorf("migrate alter nodes: %w", err)
	}
	if _, err := s.DB.Exec(`CREATE INDEX IF NOT EXISTS idx_nodes_agent_token ON nodes(agent_token_hash)`); err != nil {
		return fmt.Errorf("migrate index nodes: %w", err)
	}
	if err := s.cleanupLegacyPolicyServices(); err != nil {
		return err
	}
	return nil
}

// cleanupLegacyPolicyServices 清理旧版策略中残留的 services 段。
// 受管服务已改为按节点独立配置，不再从策略继承，避免多台机器的服务清单互相混淆。
func (s *Store) cleanupLegacyPolicyServices() error {
	rows, err := s.DB.Query(`SELECT scope_type, scope_id, config FROM policies WHERE config::text LIKE '%"services"%'`)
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
	if _, err := s.DB.Exec(`INSERT INTO policies(scope_type,scope_id,schema_version,config,version,updated_by)
		VALUES('global','global',$1,$2,1,'system') ON CONFLICT (scope_type,scope_id) DO NOTHING`,
		PolicySchemaVersion, mustJSON(DefaultPolicy)); err != nil {
		return err
	}
	var userCount int
	if err := s.DB.QueryRow(`SELECT COUNT(*) FROM users`).Scan(&userCount); err != nil {
		return err
	}
	if userCount == 0 {
		// 2026-12-23 审查：不再内置 admin123 等固定默认口令。
		// 未通过环境变量预设时生成随机口令，并只在首次初始化时打印一次。
		defaults := []struct {
			user, role, env string
		}{
			{"admin", "admin", "HWM_ADMIN_PASSWORD"},
			{"operator", "operator", "HWM_OPERATOR_PASSWORD"},
			{"viewer", "viewer", "HWM_VIEWER_PASSWORD"},
		}
		for _, d := range defaults {
			pass := os.Getenv(d.env)
			if pass == "" {
				pass = randomInitialPassword()
				fmt.Printf("[hwm-server] 未设置 %s，已为账号 %s 生成随机初始口令：%s （仅本次显示，请登录后立即修改）\n",
					d.env, d.user, pass)
			}
			salt, hash, err := hashPassword(pass)
			if err != nil {
				return err
			}
			if _, err := s.DB.Exec(`INSERT INTO users(username,password_hash,salt,role,status)
				VALUES($1,$2,$3,$4,'active') ON CONFLICT (username) DO NOTHING`, d.user, hash, salt, d.role); err != nil {
				return err
			}
		}
		s.auditBestEffort("system", "user.seed", "admin/operator/viewer", "ok", "初始账号")
	}
	return nil
}

// randomInitialPassword 生成 16 位十六进制随机初始口令（crypto/rand）。
func randomInitialPassword() string {
	raw := make([]byte, 8)
	if _, err := rand.Read(raw); err != nil {
		return fmt.Sprintf("hwm-%d", time.Now().UnixNano())
	}
	return hex.EncodeToString(raw)
}

func mustJSON(v any) string {
	b, _ := json.Marshal(v)
	return string(b)
}

func nowEpoch() float64 {
	return float64(time.Now().UnixNano()) / 1e9
}

func hashPassword(password string) (salt, hash string, err error) {
	raw := make([]byte, 16)
	if _, err = rand.Read(raw); err != nil {
		return "", "", err
	}
	salt = hex.EncodeToString(raw)
	saltBytes, _ := hex.DecodeString(salt)
	dk, err := pbkdf2.Key(sha256.New, password, saltBytes, PBKDF2Iter, 32)
	if err != nil {
		return "", "", err
	}
	return salt, hex.EncodeToString(dk), nil
}

func verifyPassword(password, salt, expected string) bool {
	saltBytes, err := hex.DecodeString(salt)
	if err != nil {
		return false
	}
	dk, err := pbkdf2.Key(sha256.New, password, saltBytes, PBKDF2Iter, 32)
	if err != nil {
		return false
	}
	got := hex.EncodeToString(dk)
	return subtle.ConstantTimeCompare([]byte(got), []byte(expected)) == 1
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
			default:
				m[c] = v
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
	if _, err := tx.Exec(`SELECT pg_advisory_xact_lock(77112233)`); err != nil {
		return "", err
	}
	prev := "GENESIS"
	var last sql.NullString
	if err := tx.QueryRow(`SELECT record_hash FROM audit_logs ORDER BY id DESC LIMIT 1`).Scan(&last); err == nil && last.Valid {
		prev = last.String
	}
	ts := math.Round(nowEpoch()*1000) / 1000
	payload, _ := json.Marshal(map[string]any{
		"ts": ts, "actor": actor, "action": action, "target": target, "result": result, "detail": detail,
	})
	recHash := s.auditHash(prev, payload)
	if _, err := tx.Exec(`INSERT INTO audit_logs(ts,actor,action,target,result,detail,prev_hash,record_hash)
		VALUES(to_timestamp($1),$2,$3,$4,$5,$6,$7,$8)`,
		ts, actor, action, target, result, detail, prev, recHash); err != nil {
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

// auditBestEffort 写审计失败时记录到 stderr，避免静默丢失（原 `_ = s.Audit`）。
func (s *Store) auditBestEffort(actor, action, target, result, detail string) {
	if err := s.Audit(actor, action, target, result, detail); err != nil {
		fmt.Fprintf(os.Stderr, "[hwm-store] 审计写入失败 action=%s target=%s: %v\n", action, target, err)
	}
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
		var tsTime time.Time
		var actor, action, target, result, detail, prevHash, recordHash string
		if err := rows.Scan(&id, &tsTime, &actor, &action, &target, &result, &detail, &prevHash, &recordHash); err != nil {
			return nil, err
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
	_, err := s.DB.Exec(`INSERT INTO audit_anchors(head_hash,count) VALUES($1,$2)`, head, count)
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
		var tsTime time.Time
		var actor, action, target, result, detail, recordHash string
		if err := rows.Scan(&id, &tsTime, &actor, &action, &target, &result, &detail, &recordHash); err != nil {
			return "", "", err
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

// ---------------- 认证与用户 ----------------
func (s *Store) Login(username, password string) (map[string]any, error) {
	row, err := queryOneMap(s.DB, `SELECT id,username,password_hash,salt,role,status FROM users WHERE username=$1`, username)
	if err != nil {
		return nil, err
	}
	if row == nil || asString(row["status"]) != "active" ||
		!verifyPassword(password, asString(row["salt"]), asString(row["password_hash"])) {
		s.auditBestEffort(username, "auth.login", username, "denied", "用户名或口令错误")
		return nil, Err(401, "AUTH_FAILED", "用户名或口令错误")
	}
	token := randomToken(32)
	expires := time.Now().Add(s.SessionTTL)
	if _, err := s.DB.Exec(`DELETE FROM sessions WHERE expires_at < now()`); err != nil {
		return nil, err
	}
	if _, err := s.DB.Exec(`INSERT INTO sessions(token_hash,user_id,expires_at) VALUES($1,$2,$3)`,
		tokenHash(token), row["id"], expires); err != nil {
		return nil, err
	}
	_, _ = s.DB.Exec(`UPDATE users SET last_login=now() WHERE id=$1`, row["id"])
	s.auditBestEffort(username, "auth.login", username, "ok", "role="+asString(row["role"]))
	return map[string]any{
		"token": token,
		"user": map[string]any{
			"id": row["id"], "username": row["username"], "role": row["role"],
			"role_name": RoleNames[asString(row["role"])],
		},
	}, nil
}

func (s *Store) Authenticate(token string) (map[string]any, error) {
	if token == "" {
		return nil, nil
	}
	row, err := queryOneMap(s.DB, `SELECT u.id,u.username,u.role,u.status FROM sessions s
		JOIN users u ON u.id=s.user_id WHERE s.token_hash=$1 AND s.expires_at > now()`, tokenHash(token))
	if err != nil {
		return nil, err
	}
	if row == nil || asString(row["status"]) != "active" {
		return nil, nil
	}
	role := asString(row["role"])
	return map[string]any{"id": row["id"], "username": row["username"], "role": role, "role_name": RoleNames[role]}, nil
}

func (s *Store) Logout(token, username string) error {
	if _, err := s.DB.Exec(`DELETE FROM sessions WHERE token_hash=$1`, tokenHash(token)); err != nil {
		return err
	}
	return s.Audit(username, "auth.logout", username, "ok", "")
}

func (s *Store) ChangePassword(userID any, username, oldPass, newPass string) error {
	if len(newPass) < 8 || len(newPass) > 128 {
		return Err(400, "WEAK_PASSWORD", "新口令长度需为 8–128 位")
	}
	row, err := queryOneMap(s.DB, `SELECT password_hash,salt FROM users WHERE id=$1`, userID)
	if err != nil {
		return err
	}
	if row == nil || !verifyPassword(oldPass, asString(row["salt"]), asString(row["password_hash"])) {
		return Err(400, "BAD_PASSWORD", "原口令错误")
	}
	salt, hash, err := hashPassword(newPass)
	if err != nil {
		return err
	}
	if _, err := s.DB.Exec(`UPDATE users SET password_hash=$1,salt=$2 WHERE id=$3`, hash, salt, userID); err != nil {
		return err
	}
	if _, err := s.DB.Exec(`DELETE FROM sessions WHERE user_id=$1`, userID); err != nil {
		return err
	}
	return s.Audit(username, "user.change_password", username, "ok", "")
}

func (s *Store) UsersList() (map[string]any, error) {
	rows, err := queryMapsDB(s.DB, `SELECT id,username,role,status,created_at,last_login FROM users ORDER BY id`)
	if err != nil {
		return nil, err
	}
	for _, u := range rows {
		u["role_name"] = RoleNames[asString(u["role"])]
	}
	return map[string]any{"users": rows}, nil
}

func (s *Store) UserCreate(username, password, role, actor string) (map[string]any, error) {
	if !usernameRe.MatchString(username) {
		return nil, Err(400, "BAD_USERNAME", "用户名需为 3–32 位字母/数字/._-")
	}
	if len(password) < 8 || len(password) > 128 {
		return nil, Err(400, "WEAK_PASSWORD", "口令长度需为 8–128 位")
	}
	if _, ok := RoleNames[role]; !ok {
		return nil, Err(400, "BAD_ROLE", "角色必须是 admin/operator/viewer")
	}
	salt, hash, err := hashPassword(password)
	if err != nil {
		return nil, err
	}
	var id int64
	err = s.DB.QueryRow(`INSERT INTO users(username,password_hash,salt,role,status)
		VALUES($1,$2,$3,$4,'active') RETURNING id`, username, hash, salt, role).Scan(&id)
	if err != nil {
		if strings.Contains(err.Error(), "duplicate") {
			return nil, Err(409, "USER_EXISTS", "用户名已存在")
		}
		return nil, err
	}
	s.auditBestEffort(actor, "user.create", username, "ok", "role="+role)
	return map[string]any{"id": id, "username": username, "role": role, "role_name": RoleNames[role], "status": "active"}, nil
}

func (s *Store) UserUpdate(userID int64, role, status, password, actor string) error {
	row, err := queryOneMap(s.DB, `SELECT username,role,status FROM users WHERE id=$1`, userID)
	if err != nil {
		return err
	}
	if row == nil {
		return Err(404, "USER_NOT_FOUND", "用户不存在")
	}
	if role == "" {
		role = asString(row["role"])
	}
	if status == "" {
		status = asString(row["status"])
	}
	if _, ok := RoleNames[role]; !ok {
		return Err(400, "BAD_ROLE", "非法角色")
	}
	if status != "active" && status != "disabled" {
		return Err(400, "BAD_STATUS", "非法状态")
	}
	if asString(row["role"]) == "admin" && (role != "admin" || status != "active") {
		var admins int
		_ = s.DB.QueryRow(`SELECT COUNT(*) FROM users WHERE role='admin' AND status='active'`).Scan(&admins)
		if admins <= 1 {
			return Err(409, "LAST_ADMIN", "至少保留一个启用的管理员")
		}
	}
	if _, err := s.DB.Exec(`UPDATE users SET role=$1,status=$2 WHERE id=$3`, role, status, userID); err != nil {
		return err
	}
	if password != "" {
		if len(password) < 8 || len(password) > 128 {
			return Err(400, "WEAK_PASSWORD", "口令长度需为 8–128 位")
		}
		salt, hash, err := hashPassword(password)
		if err != nil {
			return err
		}
		if _, err := s.DB.Exec(`UPDATE users SET password_hash=$1,salt=$2 WHERE id=$3`, hash, salt, userID); err != nil {
			return err
		}
		_, _ = s.DB.Exec(`DELETE FROM sessions WHERE user_id=$1`, userID)
	}
	if status == "disabled" {
		_, _ = s.DB.Exec(`DELETE FROM sessions WHERE user_id=$1`, userID)
	}
	return s.Audit(actor, "user.update", asString(row["username"]), "ok", "role="+role+" status="+status)
}

func (s *Store) UserDelete(userID int64, actorID any, actor string) error {
	row, err := queryOneMap(s.DB, `SELECT username,role FROM users WHERE id=$1`, userID)
	if err != nil {
		return err
	}
	if row == nil {
		return Err(404, "USER_NOT_FOUND", "用户不存在")
	}
	if fmt.Sprint(actorID) == fmt.Sprint(userID) {
		return Err(409, "SELF_DELETE", "不能删除当前登录用户")
	}
	if asString(row["role"]) == "admin" {
		var admins int
		_ = s.DB.QueryRow(`SELECT COUNT(*) FROM users WHERE role='admin' AND status='active'`).Scan(&admins)
		if admins <= 1 {
			return Err(409, "LAST_ADMIN", "至少保留一个启用的管理员")
		}
	}
	if _, err := s.DB.Exec(`DELETE FROM users WHERE id=$1`, userID); err != nil {
		return err
	}
	return s.Audit(actor, "user.delete", asString(row["username"]), "ok", "")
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
	if _, err := s.DB.Exec(`INSERT INTO enrollment_tokens(id,token_hash,group_name,node_type,note,auto_approve,created_by,expires_at)
		VALUES($1,$2,$3,$4,$5,$6,$7,$8)`, tid, tokenHash(plain), group, nodeType, note, auto, actor, expires); err != nil {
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
	plain := asString(body["token"])
	name := sanitizeText(asString(body["name"]), 64)
	if !nodeNameRe.MatchString(name) {
		return nil, Err(400, "BAD_NAME", "节点名需为 1–64 位字母/数字/._-")
	}
	labels := sanitizeText(asString(body["labels"]), 256)
	groupReq := sanitizeText(asString(body["group"]), 64)
	var tokID, tokGroup, tokType string
	var auto, revoked bool
	var usedAt sql.NullTime
	var expires time.Time
	err := s.DB.QueryRow(`SELECT id,group_name,node_type,auto_approve,revoked,used_at,expires_at
		FROM enrollment_tokens WHERE token_hash=$1`, tokenHash(plain)).Scan(&tokID, &tokGroup, &tokType, &auto, &revoked, &usedAt, &expires)
	if err != nil || revoked || usedAt.Valid || expires.Before(time.Now()) {
		// 无效令牌不写审计：避免攻击者刷审计日志（H14，限流在 server 层）
		return nil, Err(403, "ENROLL_DENIED", "注册令牌无效、已使用或已过期")
	}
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
	if _, err := tx.Exec(`INSERT INTO nodes(id,name,type,group_name,labels,status,agent_version,os,ip,last_seen,approved_at,approved_by,agent_token_hash)
		VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,now(),$10,$11,$12)`,
		nodeID, name, nodeType, group, labels, status, version, sanitizeText(asString(body["os"]), 64), ip, approvedAt, approvedBy, tokenHash(agentToken)); err != nil {
		if strings.Contains(err.Error(), "duplicate") {
			return nil, Err(409, "NODE_EXISTS", "节点名已存在")
		}
		return nil, err
	}
	services := []string{"hwm-agent", "vision_service", "mediamtx", "srt-relay"}
	if nodeType == "workstation" {
		services = []string{"HWM Agent", "PlanMap", "Spooler"}
	}
	for _, svc := range services {
		_, _ = tx.Exec(`INSERT INTO services(node_id,name,status) VALUES($1,$2,'running') ON CONFLICT DO NOTHING`, nodeID, svc)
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
		       n.last_seen, n.enrolled_at, n.approved_at, n.approved_by, n.policy_version, n.policy_hash,
		       m.cpu_pct, m.mem_pct, m.disk_pct, m.net_rx_bps, m.net_tx_bps, m.ts AS metric_ts
		FROM nodes n LEFT JOIN LATERAL (
			SELECT cpu_pct,mem_pct,disk_pct,net_rx_bps,net_tx_bps,ts FROM metrics
			WHERE node_id=n.id ORDER BY ts DESC LIMIT 1
		) m ON true ORDER BY n.name`)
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
		enrolled_at,approved_at,approved_by,policy_version,policy_hash FROM nodes WHERE id=$1`, nodeID)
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
