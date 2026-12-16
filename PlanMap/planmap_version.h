/*
 * PlanMap 版本号的唯一来源。
 *
 * 规则：改版本只改这一个文件，禁止在 .rc / 脚本 / 文档里再写一份字面量。
 * 消费方：
 *   · PlanMap.rc        —— 编译期嵌入 VERSIONINFO（资源管理器"属性→详细信息"可见）
 *   · tools/version.ps1 —— 发布前比对"文件里的版本"与"exe 里的版本"
 *   · tools/common.ps1  —— 写 build-info.txt 时带上 version 字段
 *   · CI                —— 归档版本信息，便于追溯发布产物
 *
 * 版本格式：MAJOR.MINOR.PATCH（三段十进制）；VERSIONINFO 的第四段固定 0。
 * 需要预发布后缀（如 -rc1）时另加宏，不要改 PRODUCTVERSION 的数字段。
 */
#ifndef PLANMAP_VERSION_H
#define PLANMAP_VERSION_H

#define PLANMAP_VERSION_MAJOR 0
#define PLANMAP_VERSION_MINOR 9
#define PLANMAP_VERSION_PATCH 0

/* 字符串化：保证 VERSIONINFO 里的 "FileVersion" 与上面的数字永远一致 */
#define PLANMAP_VERSION_STRINGIFY_(x) #x
#define PLANMAP_VERSION_STRINGIFY(x)  PLANMAP_VERSION_STRINGIFY_(x)
#define PLANMAP_VERSION_STR \
    PLANMAP_VERSION_STRINGIFY(PLANMAP_VERSION_MAJOR) "." \
    PLANMAP_VERSION_STRINGIFY(PLANMAP_VERSION_MINOR) "." \
    PLANMAP_VERSION_STRINGIFY(PLANMAP_VERSION_PATCH)

#endif /* PLANMAP_VERSION_H */
