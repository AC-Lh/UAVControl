-- v4：挂载程序配置文件路径绑定 + 进程树资源占用上报（cpu_pct/mem_mb）
ALTER TABLE managed_programs ADD COLUMN config_path TEXT NOT NULL DEFAULT '';
ALTER TABLE managed_programs ADD COLUMN cpu_pct REAL NOT NULL DEFAULT 0;
ALTER TABLE managed_programs ADD COLUMN mem_mb REAL NOT NULL DEFAULT 0;
