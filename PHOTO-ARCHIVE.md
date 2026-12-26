# Phone

Immich 保存手机上传的原件。[分类脚本](scripts/photo-archive.cjs) 按指定账户的托管时间线、当地拍摄时间、地点和间隔分组，关联实况视频，跳过外部库、回收站和隐藏内容。连续多日的异地照片可能合并为行程。时间、位置缺失或冲突时需要人工复核。

生成的 /mnt/disk1/Phone 包含相对软链接、可搜索的 index.html 和 items.csv。不要将 Phone 加入外部库或当作另一份备份。删除原图会使链接失效。下次执行会移除清单中已不在时间线的链接。保留 `~/.local/state/nas-photo-archive/links.json`，不要在生成目录存放原件。

## 本机配置

配置目录默认为 `~/.config/cachyos/nas-plan/`。以下文件仅保留在本机，权限 600。

- photo-archive.env 中设置 IMMICH_ARCHIVE_OWNER 为目标账户 UUID。
- photo-rules.json 可选。locations 映射地点名称，homeRegions 列出不判为旅行的地区，events 用“日期 空格 地点”映射事件标题。缺失时会使用空规则，迁移后先核对预览。
- immich-api-key 可选，单行专用密钥。可用 [phone-connect](scripts/phone-connect) 交互验证账户并保存。未提供时只维护 NAS 视图。

```json
{
  "locations": {"Example City": "示例市"},
  "homeRegions": ["示例省"],
  "events": {"2025-01-01 示例市": "新年散步"}
}
```

## 预览与执行

将 photo-archive.cjs 和 [photo-sync.cjs](scripts/photo-sync.cjs) 一起放到 ~/.local/lib/nas/。在能访问 Immich 数据库容器的账户下，先预览再决定是否启动服务。预览输出可能包含私人地点。

```bash
(
  set -a
  . "$HOME/.config/cachyos/nas-plan/photo-archive.env"
  node "$HOME/.local/lib/nas/photo-archive.cjs"
)
```

[用户单元](systemd/nas-photo-archive.service) 加 --apply 才更新文件。提供密钥时还会追加 Phone 标签、行程和命名相册，跳过已有共享相册。需要 user.read、album.create、albumAsset.create、tag.create、tag.asset。无需授予删除权限。标签可能触发 XMP 写入，旧标签和相册不会自动清除。

执行 `systemctl --user start nas-photo-archive.service` 后用 `journalctl --user -u nas-photo-archive.service -n 10` 检查。定时安排见[运行手册](10-schedule.md)。清理手机前先核实服务端原图和[独立备份](docs/recovery.md)。
