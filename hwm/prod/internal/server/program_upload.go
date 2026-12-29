package server

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"hwm/internal/store"
)

const maxProgramUploadBytes = 200 << 20 // 单程序上传上限 200 MB

func isHexSHA256(s string) bool {
	if len(s) != 64 {
		return false
	}
	for i := 0; i < len(s); i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	return true
}

// handleProgramUpload 接收 multipart 上传的挂载程序 exe：
// 校验字段与目标路径 -> 内容按 SHA-256 存入服务端制品库 -> 登记挂载程序并创建 program_install 任务。
func (s *Server) handleProgramUpload(w http.ResponseWriter, r *http.Request, nodeID, username string) (map[string]any, error) {
	r.Body = http.MaxBytesReader(w, r.Body, maxProgramUploadBytes)
	if err := r.ParseMultipartForm(16 << 20); err != nil {
		return nil, store.Err(400, "BAD_UPLOAD", "上传内容解析失败，或文件超过 200 MB 上限")
	}
	defer func() {
		if r.MultipartForm != nil {
			_ = r.MultipartForm.RemoveAll()
		}
	}()
	field := func(k string) string {
		if r.MultipartForm == nil {
			return ""
		}
		if v := r.MultipartForm.Value[k]; len(v) > 0 {
			return v[0]
		}
		return ""
	}
	name := strings.TrimSpace(field("name"))
	file, header, err := r.FormFile("file")
	if err != nil {
		return nil, store.Err(400, "BAD_UPLOAD", "缺少上传文件字段 file")
	}
	defer file.Close()
	fileName := filepath.Base(strings.ReplaceAll(header.Filename, "\\", "/"))
	if name == "" {
		name = defaultProgramName(fileName)
	}
	target, err := s.store.ProgramUploadTarget(nodeID, name, fileName)
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(s.cfg.ArtifactDir, 0o750); err != nil {
		return nil, err
	}
	tmp, err := os.CreateTemp(s.cfg.ArtifactDir, "upload-*.tmp")
	if err != nil {
		return nil, err
	}
	hasher := sha256.New()
	written, copyErr := io.Copy(io.MultiWriter(tmp, hasher), io.LimitReader(file, maxProgramUploadBytes+1))
	closeErr := tmp.Close()
	cleanup := func() { _ = os.Remove(tmp.Name()) }
	if copyErr != nil || closeErr != nil {
		cleanup()
		return nil, store.Err(400, "BAD_UPLOAD", "读取上传文件失败")
	}
	if written <= 0 {
		cleanup()
		return nil, store.Err(400, "BAD_UPLOAD", "上传文件为空")
	}
	if written > maxProgramUploadBytes {
		cleanup()
		return nil, store.Err(413, "TOO_LARGE", "上传文件超过 200 MB 上限")
	}
	digest := hex.EncodeToString(hasher.Sum(nil))
	finalPath := filepath.Join(s.cfg.ArtifactDir, digest+".exe")
	if _, err := os.Stat(finalPath); err == nil {
		cleanup()
	} else if err := os.Rename(tmp.Name(), finalPath); err != nil {
		cleanup()
		return nil, err
	}
	// 零配置部署默认值：工作目录=程序所在目录、配置文件=程序目录\config.ini、默认运行且异常自动重启。
	workDir := strings.TrimSpace(field("work_dir"))
	configPath := strings.TrimSpace(field("config_path"))
	if parent := parentDir(target); parent != "" {
		if workDir == "" {
			workDir = parent
		}
		if configPath == "" {
			configPath = parent + `\config.ini`
		}
	}
	desired := strings.TrimSpace(field("desired"))
	if desired == "" {
		desired = "running"
	}
	restartPolicy := strings.TrimSpace(field("restart_policy"))
	if restartPolicy == "" {
		restartPolicy = "always"
	}
	label := strings.TrimSpace(field("label"))
	if label == "" {
		label = name
	}
	meta := map[string]any{
		"name": name, "label": label, "args": field("args"),
		"work_dir": workDir, "config_path": configPath,
		"desired": desired, "restart_policy": restartPolicy,
		"exe": target,
	}
	resp, err := s.store.ProgramInstall(nodeID, meta, digest, username)
	if err != nil {
		return nil, err
	}
	resp["file_name"] = fileName
	resp["size"] = written
	resp["work_dir"] = workDir
	resp["config_path"] = configPath
	resp["desired"] = desired
	resp["restart_policy"] = restartPolicy
	return resp, nil
}

// defaultProgramName 从上传文件名推导程序标识（保留字母/数字/._@-，替换其他字符）。
func defaultProgramName(fileName string) string {
	base := strings.TrimSuffix(fileName, filepath.Ext(fileName))
	var b strings.Builder
	for _, r := range base {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') ||
			r == '_' || r == '.' || r == '@' || r == '-' {
			b.WriteRune(r)
		} else {
			b.WriteByte('_')
		}
	}
	name := strings.Trim(b.String(), "_")
	if name == "" {
		name = "app"
	}
	if len(name) > 64 {
		name = name[:64]
	}
	return name
}

func parentDir(p string) string {
	idx := strings.LastIndexAny(p, `\/`)
	if idx <= 0 {
		return ""
	}
	return p[:idx]
}
