package agent

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// downloadArtifact 携带节点专属令牌从服务端下载上传制品（exe 字节流）。
func (a *Agent) downloadArtifact(ctx context.Context, sha string) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, a.baseURL+"/api/v1/agent/artifacts/"+sha, nil)
	if err != nil {
		return nil, err
	}
	a.mu.RLock()
	token := a.agentToken
	a.mu.RUnlock()
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	client := &http.Client{Transport: a.client.Transport, Timeout: 5 * time.Minute}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 4096))
		msg := strings.TrimSpace(string(body))
		if msg == "" {
			msg = fmt.Sprintf("HTTP %d", resp.StatusCode)
		}
		return nil, fmt.Errorf("下载制品失败: %s", msg)
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, (200<<20)+1))
	if err != nil {
		return nil, err
	}
	if len(data) > 200<<20 {
		return nil, fmt.Errorf("制品超过 200 MB 上限")
	}
	return data, nil
}

// handleProgramInstall 处理服务端下发的 program_install 任务：
// 下载制品并校验 SHA-256，原子写入目标路径（必须在 allowed_roots 内）。
func (a *Agent) handleProgramInstall(ctx context.Context, taskID int64, payload map[string]any) {
	report := func(status, detail string) {
		_, _ = a.doJSON(ctx, http.MethodPost, "/api/v1/agent/task-result", map[string]any{
			"task_id": taskID, "status": status, "detail": detail,
		}, nil)
	}
	dest := strings.TrimSpace(fmt.Sprint(payload["dest_path"]))
	sha := strings.ToLower(strings.TrimSpace(fmt.Sprint(payload["artifact_sha256"])))
	name := strings.TrimSpace(fmt.Sprint(payload["name"]))
	if dest == "" || dest == "<nil>" || sha == "" || sha == "<nil>" {
		report("failed", "缺少目标路径或制品摘要")
		return
	}
	if !strings.HasSuffix(strings.ToLower(dest), ".exe") {
		report("failed", "目标文件必须是 .exe")
		return
	}
	real, ok := a.pathAllowed(dest)
	if !ok {
		report("failed", "目标路径不在 allowed_file_roots 内")
		return
	}
	data, err := a.downloadArtifact(ctx, sha)
	if err != nil {
		report("failed", err.Error())
		return
	}
	sum := sha256.Sum256(data)
	if hex.EncodeToString(sum[:]) != sha {
		report("failed", "制品 SHA-256 校验不一致")
		return
	}
	if info, err := os.Lstat(real); err == nil && info.Mode()&os.ModeSymlink != 0 {
		report("failed", "拒绝写入符号链接")
		return
	}
	if err := os.MkdirAll(filepath.Dir(real), 0o755); err != nil {
		report("failed", err.Error())
		return
	}
	if err := writeFileAtomic(real, data, 0o755); err != nil {
		report("failed", err.Error())
		return
	}
	report("succeeded", fmt.Sprintf("程序 %s 已安装到 %s（%d 字节）", name, dest, len(data)))
}
