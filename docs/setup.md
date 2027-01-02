# 部署手册

从[存储设计](../PLAN-v2.md)核对数据范围。以下路径对应模板。先在副本中替换账户 nas、家目录、设备和地址，再安装到主机。不要直接把整套模板覆盖到已运行的系统。

## 主机和磁盘

1. 安装 mergerfs、SnapRAID、Samba、smartmontools、Docker 及 Compose。脚本还用到 Bash、Node.js、Python 3、jq、rclone、age、GNU tar 和 zstd。检查单元中 docker-compose 的绝对路径。
2. 用 `lsblk -o NAME,SIZE,MODEL,SERIAL,FSTYPE,UUID,MOUNTPOINTS` 对照实物。已有数据的盘先只读检查。磁盘测试工具的破坏性模式会覆盖数据。
3. 创建 /mnt/disk1、/mnt/parity 和 /mnt/pool。参考 [fstab](../configs/fstab.append) 填写真实 UUID。先用 `findmnt --verify` 检查，再分别挂载并用 `findmnt -M /mnt/disk1` 和 `findmnt -M /mnt/parity` 验证来源。nofail 允许缺盘启动，空目录仍可能指向系统盘。
4. 核对 FUSE 的 user_allow_other，使用 [mergerfs-pool.service](../systemd/mergerfs-pool.service) 管理池。不要同时启用 fstab 的合并挂载。检查 [snapraid.conf](../configs/snapraid.conf) 的校验路径、content 副本和排除项。首次 sync 前确认 diff 符合预期。
5. 按 /dev/disk/by-id 替换 [smartd.conf](../configs/smartd.conf) 的设备占位符，核对 USB 桥是否能读取 SMART。为 Samba 单独创建授权用户，运行 `testparm -s` 检查[共享配置](../configs/smb.conf)。共享根覆盖整个池，限制应用目录的写权限。

## 应用与网络

配置根目录为 `~/.config/cachyos/nas-plan/`，权限 700，凭据文件 600。复制 [apps.env 示例](../configs/apps.env.example) 为 apps.env，另建 networks.env，按现有路由选择不冲突的 MEDIA_SUBNET、MONITORING_SUBNET 和 IMMICH_SUBNET。使用默认网段时可留空。各服务使用独立密码。

| 部署目录 | 配置与验证 |
|---|---|
| [immich](../deploy/immich/) | 复制 Compose 与 .env.example 到 ~/docker/immich，填写 .env。模板默认仅在回环地址监听。需要局域网访问时设置 NAS_BIND_IP，并确保 Phone 仍能从 127.0.0.1 访问 2283。确认 /data 可写、/photos 只读，访问 2283。已有数据库升级先做逻辑导出，禁止让新主版本直接打开旧数据目录。 |
| [jellyfin](../deploy/jellyfin/) | 核对媒体映射和渲染设备组，访问 8096。 |
| [openlist](../deploy/openlist/) | 通过本地环境注入 OPENLIST_ADMIN_PASSWORD。核对服务配置 scheme.address 为 127.0.0.1，验证 5244 和两个 WebDAV remote 的读权限。 |
| [media](../deploy/media/) | qBittorrent 8080、Radarr 7878、Sonarr 8989、Prowlarr 9696。先配置登录，再检查下载和媒体目录的映射与属主。 |
| [monitoring](../deploy/monitoring/) | 先建立 Scrutiny 的 htpasswd 文件。由 monitoring-up.sh 解析盘符。检查 8081 未登录时拒绝访问，Uptime Kuma 3001 已初始化管理员。 |

在每个部署目录先带上对应环境执行 `docker-compose config --quiet`。host 网络和直接映射的端口不一定受 NAS_BIND_IP 限制。用 `ss -lnt`、Docker 端口列表和另一台局域网设备验证可达范围。不要把管理页面映射到公网。

## 运行任务

- 将 [脚本](../scripts/) 中的 health-check.sh、nas-notify.sh、smartd-notify.sh、snapraid-sync.sh、snapraid-scrub.sh 安装到 /usr/local/bin，由 root 持有。按 [health.env 示例](../configs/health.env.example) 设置 /etc/nas/health.env。通知配置参考 [notify.env.example](../configs/notify.env.example)，系统任务读取 /etc/nas/notify.env，用户任务读取配置根目录。仅允许受信任账户写入。
- [单元模板](../systemd/) 中 nas-media、nas-monitoring、nas-photo-archive 放入用户单元目录，按需启用 linger。其余按用途选装至 /etc/systemd/system。核对 User、ExecStart 和挂载依赖。双云、数据库导出、核心归档和监控启动脚本直接引用项目路径。
- 要监控 Phone 整理，在 `/etc/nas/health.env` 中将 `NAS_PHOTO_USER` 设为运行用户单元的账户，并启用该账户的 linger。升级时一并更新 `health-check.service` 和 `nas-photo-archive.service`，重新加载两级单元。首次成功运行用户服务后才有成功标记。
- 先按[Phone 手册](../PHOTO-ARCHIVE.md)预览。核对两端 remote，离线保管 age 私钥。分别执行系统和用户级 daemon-reload，按[运行手册](../10-schedule.md)逐项启用并核查日志。旧单实例同步、Restic、OSS 默认不启用。
