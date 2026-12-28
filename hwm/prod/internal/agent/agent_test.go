package agent

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestPathAllowedAndConfigApply(t *testing.T) {
	root := t.TempDir()
	dataDir := t.TempDir()
	var mu sync.Mutex
	reports := []map[string]any{}
	results := []map[string]any{}
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var m map[string]any
		_ = json.Unmarshal(body, &m)
		mu.Lock()
		switch r.URL.Path {
		case "/api/v1/agent/config-report":
			reports = append(reports, m)
		case "/api/v1/agent/task-result":
			results = append(results, m)
		}
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer ts.Close()

	ag, err := New(Config{
		Server: ts.URL, Name: "test-agent", Type: "host",
		DataDir: dataDir, AllowedRoots: []string{root}, Interval: time.Second,
	}, nil)
	if err != nil {
		t.Fatalf("new agent: %v", err)
	}
	ag.nodeID = "node-test"

	target := filepath.Join(root, "conf", "app.conf")
	content := "mode=prod\n"
	sum := sha256.Sum256([]byte(content))
	digest := hex.EncodeToString(sum[:])
	ag.handleConfig(context.Background(), 1, map[string]any{
		"path": target, "content": content, "sha256": digest, "backup_keep": 2,
	})
	data, err := os.ReadFile(target)
	if err != nil || string(data) != content {
		t.Fatalf("config not written: %v %q", err, string(data))
	}
	mu.Lock()
	if len(reports) != 1 || reports[0]["status"] != "applied" {
		t.Fatalf("unexpected reports: %v", reports)
	}
	if len(results) != 1 || results[0]["status"] != "succeeded" {
		t.Fatalf("unexpected results: %v", results)
	}
	mu.Unlock()

	// 二次下发应产生备份（落在 Agent 专用 backups 目录，不污染目标目录）
	content2 := "mode=stage\n"
	sum2 := sha256.Sum256([]byte(content2))
	ag.handleConfig(context.Background(), 2, map[string]any{
		"path": target, "content": content2, "sha256": hex.EncodeToString(sum2[:]), "backup_keep": 2,
	})
	if _, err := os.Stat(ag.backupFile(target, 1)); err != nil {
		t.Fatalf("backup not created: %v", err)
	}
	if _, err := os.Stat(target + ".hwm.bak.1"); err == nil {
		t.Fatal("backup should not be written next to target file")
	}
	hashes := ag.configHashes()
	if hashes[target] != hex.EncodeToString(sum2[:]) {
		t.Fatalf("config hash mismatch: %v", hashes)
	}

	// 越权路径应被拒绝
	outside := filepath.Join(t.TempDir(), "evil.conf")
	ag.handleConfig(context.Background(), 3, map[string]any{
		"path": outside, "content": "x", "sha256": "", "backup_keep": 2,
	})
	if _, err := os.Stat(outside); err == nil {
		t.Fatal("outside path should not be written")
	}
	mu.Lock()
	last := reports[len(reports)-1]
	if last["status"] != "failed" {
		t.Fatalf("outside path report should be failed: %v", last)
	}
	mu.Unlock()

	// 父目录符号链接应被拒绝（系统允许创建符号链接时）
	outsideDir := t.TempDir()
	linkDir := filepath.Join(root, "linkdir")
	if err := os.Symlink(outsideDir, linkDir); err == nil {
		if _, ok := ag.pathAllowed(filepath.Join(linkDir, "evil.conf")); ok {
			t.Fatal("symlink parent should not be allowed")
		}
		// 临时文件为符号链接时不应写入外部目标
		tmpLink := filepath.Join(root, "tmp-target.conf.hwm.tmp")
		outsideTmp := filepath.Join(outsideDir, "outside.tmp")
		if err := os.Symlink(outsideTmp, tmpLink); err == nil {
			ag.handleConfig(context.Background(), 4, map[string]any{
				"path": filepath.Join(root, "tmp-target.conf"), "content": "safe\n", "sha256": "", "backup_keep": 2,
			})
			if _, err := os.Stat(outsideTmp); err == nil {
				t.Fatal("symlink temp file should not be written")
			}
			if data, err := os.ReadFile(filepath.Join(root, "tmp-target.conf")); err != nil || string(data) != "safe\n" {
				t.Fatalf("config not written via safe temp: %v %q", err, string(data))
			}
		}
	}
}

func TestConfigWritePreservesFileMode(t *testing.T) {
	root := t.TempDir()
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer ts.Close()
	ag, err := New(Config{
		Server: ts.URL, Name: "test-agent", Type: "host",
		DataDir: t.TempDir(), AllowedRoots: []string{root}, Interval: time.Second,
	}, nil)
	if err != nil {
		t.Fatalf("new agent: %v", err)
	}
	ag.nodeID = "node-test"
	target := filepath.Join(root, "secret.env")
	if err := os.WriteFile(target, []byte("TOKEN=old\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	before, err := os.Stat(target)
	if err != nil {
		t.Fatal(err)
	}
	wantMode := before.Mode().Perm()
	content := "TOKEN=new\n"
	sum := sha256.Sum256([]byte(content))
	ag.handleConfig(context.Background(), 7, map[string]any{
		"path": target, "content": content, "sha256": hex.EncodeToString(sum[:]), "backup_keep": 2,
	})
	info, err := os.Stat(target)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != wantMode {
		t.Fatalf("target mode changed: want %o got %o", wantMode, info.Mode().Perm())
	}
	if data, err := os.ReadFile(target); err != nil || string(data) != content {
		t.Fatalf("content mismatch: %v %q", err, string(data))
	}
	binfo, err := os.Stat(ag.backupFile(target, 1))
	if err != nil {
		t.Fatalf("backup missing: %v", err)
	}
	if binfo.Mode().Perm() != wantMode {
		t.Fatalf("backup mode mismatch: want %o got %o", wantMode, binfo.Mode().Perm())
	}
}

func TestDangerousSystemPathHelpers(t *testing.T) {
	if !isDangerousSystemPath("/etc/systemd/system/vision.service") {
		t.Fatal("unit path should be dangerous")
	}
	if !isDangerousSystemPath("/etc/sudoers.d/x") || !isDangerousSystemPath("/var/spool/cron/root") {
		t.Fatal("sudoers/cron should be dangerous")
	}
	if isDangerousSystemPath("/etc/default/vision") || isDangerousSystemPath("/home/zf/mediamtx.yml") {
		t.Fatal("normal config path should not be dangerous")
	}
	if !isSystemdUnitPath("/lib/systemd/system/foo.service") {
		t.Fatal("systemd unit dir should be detected")
	}
	if isSystemdUnitPath("/etc/default/srt-relay") {
		t.Fatal("env file should not be systemd unit path")
	}
}

func TestConfigHashMismatchRollsBack(t *testing.T) {
	root := t.TempDir()
	dataDir := t.TempDir()
	var mu sync.Mutex
	reports := []map[string]any{}
	results := []map[string]any{}
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var m map[string]any
		_ = json.Unmarshal(body, &m)
		mu.Lock()
		switch r.URL.Path {
		case "/api/v1/agent/config-report":
			reports = append(reports, m)
		case "/api/v1/agent/task-result":
			results = append(results, m)
		}
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer ts.Close()
	ag, err := New(Config{
		Server: ts.URL, Name: "test-agent", Type: "host",
		DataDir: dataDir, AllowedRoots: []string{root}, Interval: time.Second,
	}, nil)
	if err != nil {
		t.Fatalf("new agent: %v", err)
	}
	ag.nodeID = "node-test"
	target := filepath.Join(root, "app.conf")
	if err := os.WriteFile(target, []byte("old=1\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	ag.handleConfig(context.Background(), 9, map[string]any{
		"path": target, "content": "new=2\n", "sha256": strings.Repeat("0", 64), "backup_keep": 2,
	})
	if data, err := os.ReadFile(target); err != nil || string(data) != "old=1\n" {
		t.Fatalf("config should roll back to old content: %v %q", err, string(data))
	}
	mu.Lock()
	if len(results) != 1 || results[0]["status"] != "failed" {
		t.Fatalf("unexpected results: %v", results)
	}
	if len(reports) != 1 || reports[0]["status"] != "failed" {
		t.Fatalf("unexpected reports: %v", reports)
	}
	mu.Unlock()
}

func TestHandleCommandCompletesAndTimeout(t *testing.T) {
	var mu sync.Mutex
	chunks := map[string]string{}
	results := make(chan map[string]any, 4)
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		var m map[string]any
		_ = json.Unmarshal(body, &m)
		mu.Lock()
		switch r.URL.Path {
		case "/api/v1/agent/command-output":
			cmdID := m["command_id"].(string)
			chunks[cmdID] += m["chunk"].(string)
		case "/api/v1/agent/command-result":
			results <- m
		}
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		if r.URL.Path == "/api/v1/agent/command-status" {
			_, _ = w.Write([]byte(`{"status":"running","cancel_requested":false}`))
			return
		}
		_, _ = w.Write([]byte(`{"ok":true}`))
	}))
	defer ts.Close()

	ag, err := New(Config{
		Server: ts.URL, Name: "test-agent", Type: "host",
		DataDir: t.TempDir(), AllowedRoots: []string{t.TempDir()}, Interval: time.Second,
	}, nil)
	if err != nil {
		t.Fatalf("new agent: %v", err)
	}
	ag.mu.Lock()
	ag.nodeID = "node-test"
	ag.mu.Unlock()

	shell, content := "bash", "echo hello"
	if runtime.GOOS == "windows" {
		shell, content = "cmd", "echo hello"
	}
	start := time.Now()
	ag.handleCommand(context.Background(), 1, map[string]any{
		"command_id": "cmd-ok", "shell": shell, "content": content, "timeout_sec": 10,
	})
	elapsed := time.Since(start)
	if elapsed > 5*time.Second {
		t.Fatalf("command should finish quickly, took %v", elapsed)
	}
	var res map[string]any
	select {
	case res = <-results:
	case <-time.After(time.Second):
		t.Fatal("no command result received")
	}
	if int(res["exit_code"].(float64)) != 0 {
		t.Fatalf("expected exit 0, got %v", res["exit_code"])
	}
	mu.Lock()
	out := chunks["cmd-ok"]
	mu.Unlock()
	if !strings.Contains(out, "hello") {
		t.Fatalf("unexpected output: %q", out)
	}

	timeoutShell, timeoutContent := "bash", "sleep 30"
	if runtime.GOOS == "windows" {
		timeoutShell, timeoutContent = "cmd", "ping -n 30 127.0.0.1"
	}
	start = time.Now()
	ag.handleCommand(context.Background(), 2, map[string]any{
		"command_id": "cmd-timeout", "shell": timeoutShell, "content": timeoutContent, "timeout_sec": 1,
	})
	elapsed = time.Since(start)
	if elapsed > 6*time.Second {
		t.Fatalf("timeout command took too long: %v", elapsed)
	}
	select {
	case res = <-results:
	case <-time.After(time.Second):
		t.Fatal("no timeout result received")
	}
	if int(res["exit_code"].(float64)) != 124 {
		t.Fatalf("expected timeout exit 124, got %v", res["exit_code"])
	}
}
