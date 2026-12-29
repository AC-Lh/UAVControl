package store

import (
	"path/filepath"
	"testing"
)

func TestMigrationsVersioned(t *testing.T) {
	dsn := filepath.Join(t.TempDir(), "migrate_test.db")
	st, err := Open(dsn)
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	rows, err := queryMapsDB(st.DB, `SELECT version FROM schema_migrations ORDER BY version`)
	if err != nil {
		t.Fatalf("query schema_migrations: %v", err)
	}
	if len(rows) != 4 {
		t.Fatalf("unexpected migration versions: %v", rows)
	}
	for i, r := range rows {
		if int(r["version"].(int64)) != i+1 {
			t.Fatalf("unexpected migration versions: %v", rows)
		}
	}
	// 重复打开必须幂等，不重复执行迁移
	if err := st.Close(); err != nil {
		t.Fatal(err)
	}
	st2, err := Open(dsn)
	if err != nil {
		t.Fatalf("reopen: %v", err)
	}
	defer st2.Close()
	rows2, err := queryMapsDB(st2.DB, `SELECT version FROM schema_migrations ORDER BY version`)
	if err != nil || len(rows2) != 4 {
		t.Fatalf("migrations not idempotent: %v err=%v", rows2, err)
	}
}

func TestPasswordAndSessionLifecycle(t *testing.T) {
	st, err := Open(filepath.Join(t.TempDir(), "auth_test.db"))
	if err != nil {
		t.Fatalf("open: %v", err)
	}
	defer st.Close()

	created, plain, err := st.EnsureAdmin("")
	if err != nil || !created || plain == "" {
		t.Fatalf("ensure admin: created=%v plain=%q err=%v", created, plain, err)
	}
	if _, again, err := st.EnsureAdmin("other-pass"); err != nil || again != "" {
		t.Fatalf("ensure admin should not overwrite: %v %q", err, again)
	}
	u, err := st.Authenticate("admin", plain)
	if err != nil || u == nil || u.Role != "admin" || !u.MustChangePassword {
		t.Fatalf("authenticate admin failed: %v %+v", err, u)
	}
	if _, err := st.Authenticate("admin", "wrong-pass"); err == nil {
		t.Fatal("wrong password should be rejected")
	}
	token, err := st.CreateSession(u.ID)
	if err != nil {
		t.Fatal(err)
	}
	valid, err := st.ValidateSession(token)
	if err != nil || valid == nil || valid.Username != "admin" {
		t.Fatalf("session validation failed: %v %+v", err, valid)
	}
	if err := st.ChangePassword(u.ID, plain, "new-strong-password"); err != nil {
		t.Fatalf("change password: %v", err)
	}
	if _, err := st.Authenticate("admin", plain); err == nil {
		t.Fatal("old password should fail after change")
	}
	if _, err := st.Authenticate("admin", "new-strong-password"); err != nil {
		t.Fatalf("new password should succeed: %v", err)
	}
	if err := st.CreateUser("viewer1", "viewer-pass-123", "只读", "viewer"); err != nil {
		t.Fatalf("create user: %v", err)
	}
	if err := st.CreateUser("viewer1", "viewer-pass-123", "重复", "viewer"); err == nil {
		t.Fatal("duplicate username should fail")
	}
	users, err := st.ListUsers()
	if err != nil || len(users) != 2 {
		t.Fatalf("list users: %d %v", len(users), err)
	}
	if err := st.SetUserStatus(u.ID, "disabled", ""); err != nil {
		t.Fatal(err)
	}
	if valid, err := st.ValidateSession(token); err != nil || valid != nil {
		t.Fatalf("disabled user session should be invalid: %v %+v", err, valid)
	}
}
