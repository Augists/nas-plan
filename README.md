# NAS Plan

基于 CachyOS 的家用 NAS 实践。一块 ext4 数据盘可以单独读取，mergerfs 提供统一目录，SnapRAID 定期更新校验。手机照片经 Immich 上传，由 Phone 脚本分类，原图分别复制到两家云盘。

| 想做的事 | 从这里开始 |
|---|---|
| 了解哪些数据受保护、哪些需要另备份 | [存储与备份设计](PLAN-v2.md) |
| 配置磁盘、共享、容器和主机服务 | [部署手册](docs/setup.md) |
| 调整照片分类、相册和标签 | [Phone](PHOTO-ARCHIVE.md) |
| 查看定时任务、日志和失败告警 | [运行手册](10-schedule.md) |
| 迁移、换盘、恢复和验收 | [恢复手册](docs/recovery.md) |
| 公开前检查 | [安全说明](SECURITY.md) |

## 使用边界

仓库是部署参考。先查看 [配置模板](configs/) 和 [单元文件](systemd/)，按本机用户、设备及网络逐项调整。不要直接覆盖系统的 fstab 或批量启用所有定时器。已有 NAS 如果从工作区直接运行脚本，移动目录会影响下一次任务。

- [scripts/](scripts/) 保存运维工具。[deploy/](deploy/) 按 Docker Compose 项目分组。
- `baseline/` 只留在本机，存放盘点、演练与历史资料。Git 忽略规则不保护直接打包的目录。
- 系统级服务与用户级服务分开管理。Restic 和 OSS 是可选工具，不属于默认双云备份流程。
