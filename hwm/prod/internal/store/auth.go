package store

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/binary"
	"encoding/hex"
	"fmt"
	"strings"
	"time"
)

const (
	pbkdf2Iterations = 200000
	pbkdf2KeyLen     = 32
	sessionTTL       = 12 * time.Hour
	maxFailedLogins  = 5
	lockDuration     = 5 * time.Minute
)

// User 是经服务端鉴权后的操作者身份。
type User struct {
	ID                 string `json:"id"`
	Username           string `json:"username"`
	DisplayName        string `json:"display_name"`
	Role               string `json:"role"`
	Status             string `json:"status"`
	MustChangePassword bool   `json:"must_change_password"`
}

// pbkdf2SHA256 用标准库实现 PBKDF2-HMAC-SHA256，避免引入额外加密依赖。
func pbkdf2SHA256(password, salt []byte, iter, keyLen int) []byte {
	mac := hmac.New(sha256.New, password)
	hashLen := mac.Size()
	numBlocks := (keyLen + hashLen - 1) / hashLen
	dk := make([]byte, 0, numBlocks*hashLen)
	var blockIdx [4]byte
	for block := 1; block <= numBlocks; block++ {
		binary.BigEndian.PutUint32(blockIdx[:], uint32(block))
		mac.Reset()
		mac.Write(salt)
		mac.Write(blockIdx[:])
		u := mac.Sum(nil)
		t := make([]byte, hashLen)
		copy(t, u)
		for i := 1; i < iter; i++ {
			mac.Reset()
			mac.Write(u)
			u = mac.Sum(nil)
			for j := range t {
				t[j] ^= u[j]
			}
		}
		dk = append(dk, t...)
	}
	return dk[:keyLen]
}

func hashPassword(plain string) string {
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		panic(fmt.Sprintf("crypto/rand unavailable: %v", err))
	}
	dk := pbkdf2SHA256([]byte(plain), salt, pbkdf2Iterations, pbkdf2KeyLen)
	return fmt.Sprintf("pbkdf2$%d$%s$%s", pbkdf2Iterations, hex.EncodeToString(salt), hex.EncodeToString(dk))
}

func verifyPassword(encoded, plain string) bool {
	parts := strings.Split(encoded, "$")
	if len(parts) != 4 || parts[0] != "pbkdf2" {
		return false
	}
	var iter int
	if _, err := fmt.Sscanf(parts[1], "%d", &iter); err != nil || iter < 10000 || iter > 1000000 {
		return false
	}
	salt, err := hex.DecodeString(parts[2])
	if err != nil {
		return false
	}
	want, err := hex.DecodeString(parts[3])
	if err != nil {
		return false
	}
	got := pbkdf2SHA256([]byte(plain), salt, iter, len(want))
	return subtle.ConstantTimeCompare(got, want) == 1
}

// EnsureAdmin 在用户表为空时创建初始管理员，口令由 HWM_ADMIN_PASSWORD 或随机值提供。
// 返回 (是否新建, 明文初始口令, 错误)，明文口令仅在新建时用于启动日志一次性提示。
func (s *Store) EnsureAdmin(password string) (bool, string, error) {
	var count int
	if err := s.DB.QueryRow(`SELECT COUNT(1) FROM users`).Scan(&count); err != nil {
		return false, "", err
	}
	if count > 0 {
		return false, "", nil
	}
	if password == "" {
		password = "adm-" + randomToken(18)
	}
	_, err := s.DB.Exec(`INSERT INTO users(id,username,password_hash,display_name,role,status,must_change_password,created_at,updated_at)
		VALUES($1,$2,$3,$4,'admin','active',1,now(),now())`,
		randomID("usr", 8), "admin", hashPassword(password), "系统管理员")
	if err != nil {
		return false, "", err
	}
	return true, password, nil
}

func scanUser(row interface{ Scan(...any) error }) (*User, error) {
	var u User
	var mustChange int
	if err := row.Scan(&u.ID, &u.Username, &u.DisplayName, &u.Role, &u.Status, &mustChange); err != nil {
		if err == sql.ErrNoRows {
			return nil, nil
		}
		return nil, err
	}
	u.MustChangePassword = mustChange != 0
	return &u, nil
}

// Authenticate 校验口令并处理失败锁定。
func (s *Store) Authenticate(username, password string) (*User, error) {
	var id, hash, status, role, displayName, lockedUntil string
	var failed int
	err := s.DB.QueryRow(`SELECT id,password_hash,display_name,role,status,failed_attempts,COALESCE(locked_until,'')
		FROM users WHERE username=$1`, username).
		Scan(&id, &hash, &displayName, &role, &status, &failed, &lockedUntil)
	if err == sql.ErrNoRows {
		return nil, Err(401, "BAD_CREDENTIALS", "用户名或口令错误")
	}
	if err != nil {
		return nil, err
	}
	if status != "active" {
		return nil, Err(403, "USER_DISABLED", "账号已禁用")
	}
	if lockedUntil != "" {
		if until, err := time.Parse(time.RFC3339, lockedUntil); err == nil && time.Now().UTC().Before(until) {
			return nil, Err(429, "USER_LOCKED", "登录失败次数过多，请稍后再试")
		}
	}
	if !verifyPassword(hash, password) {
		failed++
		lock := ""
		if failed >= maxFailedLogins {
			lock = time.Now().UTC().Add(lockDuration).Format(time.RFC3339)
		}
		_, _ = s.DB.Exec(`UPDATE users SET failed_attempts=$1, locked_until=$2, updated_at=now() WHERE id=$3`, failed, lock, id)
		return nil, Err(401, "BAD_CREDENTIALS", "用户名或口令错误")
	}
	if _, err := s.DB.Exec(`UPDATE users SET failed_attempts=0, locked_until='', updated_at=now() WHERE id=$1`, id); err != nil {
		return nil, err
	}
	var mustChange int
	if err := s.DB.QueryRow(`SELECT must_change_password FROM users WHERE id=$1`, id).Scan(&mustChange); err != nil {
		return nil, err
	}
	return &User{ID: id, Username: username, DisplayName: displayName, Role: role, Status: status, MustChangePassword: mustChange != 0}, nil
}

// CreateSession 生成一次性展示的会话令牌，库中只保存 SHA-256 哈希。
func (s *Store) CreateSession(userID string) (string, error) {
	token := "ses-" + randomToken(32)
	now := time.Now().UTC()
	_, err := s.DB.Exec(`INSERT INTO sessions(token_hash,user_id,created_at,expires_at,last_seen_at)
		VALUES($1,$2,$3,$4,$5)`, tokenHash(token), userID, now.Format(time.RFC3339),
		now.Add(sessionTTL).Format(time.RFC3339), now.Format(time.RFC3339))
	if err != nil {
		return "", err
	}
	return token, nil
}

// ValidateSession 校验会话有效性与账号状态。
func (s *Store) ValidateSession(token string) (*User, error) {
	if token == "" {
		return nil, nil
	}
	var userID, expiresAt string
	err := s.DB.QueryRow(`SELECT user_id,expires_at FROM sessions WHERE token_hash=$1`, tokenHash(token)).
		Scan(&userID, &expiresAt)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if until, err := time.Parse(time.RFC3339, expiresAt); err != nil || time.Now().UTC().After(until) {
		_, _ = s.DB.Exec(`DELETE FROM sessions WHERE token_hash=$1`, tokenHash(token))
		return nil, nil
	}
	u, err := scanUser(s.DB.QueryRow(`SELECT id,username,display_name,role,status,must_change_password FROM users WHERE id=$1`, userID))
	if err != nil {
		return nil, err
	}
	if u == nil || u.Status != "active" {
		return nil, nil
	}
	_, _ = s.DB.Exec(`UPDATE sessions SET last_seen_at=$1 WHERE token_hash=$2`, time.Now().UTC().Format(time.RFC3339), tokenHash(token))
	return u, nil
}

func (s *Store) DeleteSession(token string) error {
	_, err := s.DB.Exec(`DELETE FROM sessions WHERE token_hash=$1`, tokenHash(token))
	return err
}

func (s *Store) ChangePassword(userID, oldPass, newPass string) error {
	var hash string
	if err := s.DB.QueryRow(`SELECT password_hash FROM users WHERE id=$1`, userID).Scan(&hash); err != nil {
		return err
	}
	if !verifyPassword(hash, oldPass) {
		return Err(400, "BAD_OLD_PASSWORD", "原口令不正确")
	}
	if len(newPass) < 10 {
		return Err(400, "WEAK_PASSWORD", "新口令长度不得少于 10 位")
	}
	_, err := s.DB.Exec(`UPDATE users SET password_hash=$1, must_change_password=0, updated_at=now() WHERE id=$2`, hashPassword(newPass), userID)
	if err != nil {
		return err
	}
	s.auditBestEffort(userID, "auth.change_password", userID, "ok", "")
	return nil
}

func (s *Store) ListUsers() ([]map[string]any, error) {
	return queryMapsDB(s.DB, `SELECT id,username,display_name,role,status,must_change_password,created_at,updated_at FROM users ORDER BY username`)
}

func (s *Store) CreateUser(username, password, displayName, role string) error {
	if !validRole(role) {
		return Err(400, "BAD_ROLE", "角色必须是 viewer/operator/admin")
	}
	if len(password) < 10 {
		return Err(400, "WEAK_PASSWORD", "口令长度不得少于 10 位")
	}
	if !nodeNameRe.MatchString(username) {
		return Err(400, "BAD_USERNAME", "用户名仅允许字母数字与 . _ -，长度 1-64")
	}
	_, err := s.DB.Exec(`INSERT INTO users(id,username,password_hash,display_name,role,status,created_at,updated_at)
		VALUES($1,$2,$3,$4,$5,'active',now(),now())`,
		randomID("usr", 8), username, hashPassword(password), displayName, role)
	if err != nil {
		if strings.Contains(err.Error(), "UNIQUE") {
			return Err(409, "USER_EXISTS", "用户名已存在")
		}
		return err
	}
	return nil
}

func (s *Store) SetUserStatus(userID, status, role string) error {
	if status != "active" && status != "disabled" {
		return Err(400, "BAD_STATUS", "状态必须是 active/disabled")
	}
	if role != "" && !validRole(role) {
		return Err(400, "BAD_ROLE", "角色必须是 viewer/operator/admin")
	}
	if role == "" {
		_, err := s.DB.Exec(`UPDATE users SET status=$1, updated_at=now() WHERE id=$2`, status, userID)
		return err
	}
	_, err := s.DB.Exec(`UPDATE users SET status=$1, role=$2, updated_at=now() WHERE id=$3`, status, role, userID)
	if err != nil {
		return err
	}
	if status == "disabled" {
		_, _ = s.DB.Exec(`DELETE FROM sessions WHERE user_id=$1`, userID)
	}
	return nil
}

func validRole(role string) bool {
	return role == "viewer" || role == "operator" || role == "admin"
}
