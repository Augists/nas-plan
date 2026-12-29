# 运行与告警

以下为上海时区的计划时间。部分任务带随机延迟，实际时间以本机定时器为准。

| 时间 | 单元名，不含后缀 | 结果 |
|---|---|---|
| 每日 01:00 | 用户级 nas-photo-archive | Phone 链接、索引和可选的相册标签 |
| 每日 01:30 | immich-db-dump | pg_dumpall 导出后 gzip 检查 |
| 每日 03:30 | snapraid-sync | 更新校验，缺盘时中止 |
| 每日 04:00 | cloud-sync@aliyun、cloud-sync@baidu | 分端上传和单向大小核对 |
| 每周六 04:30 | snapraid-scrub | 抽检 8%，跳过最近 2 天内已检查的块 |
| 每日 04:30 | health-check | 运行状态、挂载、容量、SMART 和备份时效 |
| 每月 1 日 05:00 | core-archive | 双端加密包及校验文件读回比对 |

```bash
systemctl list-timers --all 'cloud-sync*' 'snapraid*' 'immich*' 'core-archive*' 'health-check*'
systemctl --user list-timers nas-photo-archive.timer
systemctl --failed
systemctl --user --failed
journalctl -u snapraid-scrub.service -n 25
journalctl -u core-archive.service -n 10
stat -c '%y %n' ~/.local/state/nas-backup/{core-archive,immich-db-dump,cloud-sync-{aliyun,baidu}}.ok
journalctl -u health-check.service -n 20
journalctl --user -u nas-photo-archive.service -n 10
```

## 如何判断任务是否成功

- `list-timers` 的 LAST 只记录定时器触发时间。手动启动服务后，最近一次完成时间可能晚于 LAST。一次性服务成功后通常回到 `inactive`。用 `systemctl show -p Result -p ExecMainExitTimestamp 单元名.service` 查看结果，结束时间为空时查 journal 和成功标记，单凭 `Result=success` 无法确认执行过。
- [健康检查](scripts/health-check.sh)检查排期、服务结果和成功标记的年龄。默认阈值为 SnapRAID 同步 48 小时、数据库导出和每个云端各 36 小时、核心归档 792 小时（33 天）。同步标记默认在 `/var/lib/nas/last-sync-ok`。04:30 检查时当天的云同步可能仍在运行，前一天的成功标记也可能仍有效。
- Phone 整理和每周 scrub 没有纳入上述时效检查，分别查看用户和系统日志。scrub 成功只说明本轮抽检通过，可从日志中的 `not scrubbed` 查看尚未抽检的比例。

重启后确认数据盘、校验盘和池确实挂载，检查 Docker 容器健康、SMB 读取及 Immich 原图，再确认下次排期。

## 云端缺失或超时

每端依次传手机原图（小于 100 MiB）、XMP、历史照片、大文件，分段上限 6、3、2、7 小时，大文件单并发。单段失败仍尝试后续队列。整端上限 22 小时，失败时调用通知脚本。不要同时启用旧版 cloud-sync.timer。

- 每端日志在 `~/logs/cloud-sync-云盘名.log`。先检查 OpenList、远端授权和链路，尤其是文件锁、连接重置和超时。
- `~/.local/state/nas-backup/` 内 .status 记录阶段，.check 中非 `= ` 的行表示需要检查。临时报告不是完成凭证。只有上传和核对全部成功才刷新该端 .ok。
- 用 `sudo systemctl start --no-block cloud-sync@baidu.service` 单独重试百度，阿里使用对应实例。已匹配文件可跳过，中断的大文件可能整份重传。

健康检查使用各端独立成功标记。首次等待、运行失败和成功记录过期应分开判断。不要手动创建成功标记。需要检查通知时，`health-check.sh --test` 会实际发送消息。
