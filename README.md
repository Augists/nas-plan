# NAS Plan · 用 Linux 服务器和四盘位硬盘柜搭建家用 NAS

家里已经有一台能同时跑多个应用的 Linux 服务器，缺的是存放照片和影音的大容量硬盘。于是给它接上一个四盘位 USB 硬盘柜，继续用原来的主机跑服务，让硬盘柜负责扩展容量。

手机可以自动上传照片，电脑通过一个共享目录浏览文件，电视等设备可以通过 Jellyfin 播放影音。这套方案优先保证**数据盘拆下来能读、容量不够可以逐块加盘、重要照片在整柜故障后仍有副本**。

仓库收录了这台机器使用的 [Docker Compose 配置](deploy/)、[主机配置模板](configs/)、[自动化脚本](scripts/)和 [systemd 单元](systemd/)。下图展示它们如何配合。

## 存储架构

[![局域网通过 Samba 和 mergerfs 访问数据盘，Immich 和影音容器直接挂载目录。数据库每日从系统盘导出到数据盘，SnapRAID 每日更新校验盘，照片每日、加密核心包每月备份到双云。](docs/storage.svg)](docs/storage.svg)

## 硬件背景

| 设备 | 本机配置 | 承担的工作 |
|---|---|---|
| Linux 服务器 | CachyOS，AMD Ryzen 5 5600G，6 核 12 线程，集成 Radeon 显卡 | 同时运行文件共享、照片索引、影音、下载和监控服务 |
| 系统盘 | 约 1 TB NVMe SSD，Btrfs | 存放系统、容器配置和 PostgreSQL 活动数据库，减少机械盘上的随机读写 |
| 外接硬盘柜 | 四盘位 D4 DAS，AS2107 集线器声明支持 5 和 10 Gbit/s，当前上行为 5 Gbit/s | 每块盘分别交给 Linux 管理，文件系统和校验方式由主机决定 |
| 数据盘 | 4 TB 机械盘，ext4，挂载到 `/mnt/disk1` | 存放照片、影音、下载、个人文件和数据库导出 |
| 校验盘 | 4 TB 机械盘，ext4，挂载到 `/mnt/parity` | 存放 SnapRAID 校验数据，独立于共享目录 |

**当前两块参与存储方案的 4 TB 硬盘，提供约 4 TB（3.6 TiB）的共享容量。** 四个盘位共用带宽和供电，多盘同时读写会争用链路，硬盘柜掉电也会让多块盘一起离线。这是照片还要备份到柜外的原因。

### USB 通路到底是 5 还是 10 Gbit/s？

![USB 根节点显示 10 Gbit/s，硬盘柜上行实际协商为 5 Gbit/s，四个盘位共享上行](docs/usb-path.svg)

**这次连接实际跑在 5 Gbit/s 档位。** 图中标的是链路速率，文件传输还受机械盘、协议开销和并发负载影响。四个盘位的桥接器即使没有插盘也可能被系统识别。核对方法和判断边界见[USB 通路实测](PLAN-v2.md#usb-通路实测)。

## 技术总览

### 从硬盘到共享目录

| 层次 | 关键工具 | 在这套系统里怎么配合 |
|---|---|---|
| 磁盘与挂载 | Btrfs、ext4、UUID、fstab、systemd | NVMe 承载系统与活跃数据库。机械盘用 UUID 识别，避免重启后盘符变化。校验和备份脚本检查挂载点，避免缺盘时误操作 |
| 目录合并与共享 | mergerfs、FUSE、Samba / SMB | [合并服务](systemd/mergerfs-pool.service)先挂载数据目录，再由 Samba 导出一个 NAS 共享。通过 Linux 文件权限和 Samba 账户控制访问 |
| 本地容错 | SnapRAID、ionice | [同步](scripts/snapraid-sync.sh)更新校验，[抽检](scripts/snapraid-scrub.sh)以低 I/O 优先级检查部分数据。content 索引分别保存在系统盘和校验盘 |
| 部署与调度 | Docker Compose、systemd 服务和定时器、Bash、flock | 主机掌握磁盘和任务调度，应用分组运行在容器中。长任务使用锁避免同一实例重入，运行结果可在 journal 和任务日志中追踪 |

### 从客户端到应用

| 用途 | 关键工具 | 在这套系统里怎么配合 |
|---|---|---|
| 局域网、本机与异地访问 | Tailscale、UFW、systemd-socket-proxyd | 局域网按服务地址访问，异地设备通过 Tailscale 私网接入。本机用[回环转发](systemd/nas-loopback@.socket)访问绑定局域网地址的管理界面。防火墙与 Docker 端口映射要分别核查 |
| 手机备份与检索 | [Immich](deploy/immich/)、PostgreSQL、VectorChord、Valkey、Immich Machine Learning | 原件落盘，数据库保存相册关系和向量索引，Valkey 支撑后台作业，机器学习容器承担识别与检索相关计算 |
| 按事件浏览 | Node.js、SQL、Immich API、相对软链接 | [Phone](PHOTO-ARCHIVE.md) 只读查询拍摄信息，按时间与地点生成目录、HTML 搜索页和 CSV。提供专用密钥后可追加标签和相册 |
| 下载与整理 | [Prowlarr、Sonarr、Radarr、qBittorrent](deploy/media/) | Prowlarr 管理索引源，Sonarr 和 Radarr 分别管理剧集和电影，qBittorrent 下载。同盘目录支持硬链接导入，做种和媒体库可以共用文件内容 |
| 播放 | [Jellyfin](deploy/jellyfin/)、VA-API | 只读挂载媒体库，保留核显设备映射。需要转码时可在应用内启用硬件加速 |

### 从本机保护到异地恢复

![本地校验、每日图库复制、每月加密核心归档各自的输入、工具和核验方式](docs/protection.svg)

| 环节 | 关键工具 | 在这套系统里怎么配合 |
|---|---|---|
| 数据库备份 | pg_dumpall、gzip、Python sqlite3 | [每日导出](scripts/immich-db-dump.sh) PostgreSQL 并检查压缩文件。每月打包前给 OpenList、媒体管理和监控应用的 SQLite 数据库制作快照并检查 |
| 图库上云 | OpenList、WebDAV、rclone | [每端独立任务](scripts/cloud-sync.sh)分批复制小文件、XMP、历史图库和大文件，完成单向核对才更新成功标记。等长改写可能漏检 |
| 核心包上云 | GNU tar、zstd、age、SHA-256 | [归档脚本](scripts/core-archive.sh)收集配置、清单、快照和最近的数据库导出。加密后上传两个云端，再读回核对。解密私钥单独保管 |
| 磁盘健康 | smartmontools、smartd、Scrutiny、Nginx | smartd 监测硬盘异常，Scrutiny 展示 SMART 历史，Nginx 为其管理界面加上访问认证 |
| 可用性与告警 | Uptime Kuma、journalctl、Bark | Kuma 检查服务可达性，[每日体检](scripts/health-check.sh)另查挂载、容量、SMART 和任务上次成功时间，异常时推送通知 |
| 迁移与演练 | [磁盘清单](scripts/disk-manifest.sh)、sha256sum、cmp | 迁移前记录路径、大小、时间和抽样哈希。恢复时从两端取回样本，和原件逐字节比较 |

**方案边界**。当前双云使用阿里云盘和百度网盘。早期的 Restic 与 OSS 工具保留作可选方案，不参与上述定时流程。Tailscale、UFW 依赖本机网络配置，仓库没有附带私人网络规则。

## 为什么这样选

**只有一块数据盘，也先用 mergerfs。** 电脑始终访问同一个共享地址。以后增加数据盘时，把新目录加入池即可保留这个入口。每个文件完整落在一块盘上，即使主机坏了，也可以把完好的数据盘接到另一台 Linux 机器上读取。直接挂载磁盘目录的容器和备份任务仍需[单独调整路径](PLAN-v2.md#磁盘与共享)。

**根据文件的变化频率选择保护方式。** 照片和影音写入后很少修改，适合定时计算校验。代价是上一次成功同步之后的新文件可能无法靠校验盘恢复。持续写入的 PostgreSQL 则放在 SSD 上，每天导出一份可恢复的数据库文件。下载目录可以重新获取，默认排除在校验之外。

**按丢失后能否补回决定哪些内容上云。** 重点保留家庭照片、拍摄的视频和重建服务所需的配置与数据库。影音、下载和个人文档默认不随照片上传，重要文档需要另设备份。两端使用独立的复制任务，一端失败可以单独重试。复制不会自动清除远端多出的文件，但同名文件仍可能被覆盖。

## 一张手机照片的去向

1. **保存原件**。Immich 把文件写入数据盘的 `apps/immich/`，相册关系等信息保存在系统盘上的 PostgreSQL 中。
2. **分类浏览**。[Phone](PHOTO-ARCHIVE.md) 按日期、地点和事件生成软链接。电脑通过 Samba 打开 `NAS/Phone/` 就能浏览，同一张原图只占一份空间。
3. **分开备份**。原图每天复制到阿里云盘和百度网盘。数据库每天导出到数据盘，最新一份导出随每月的加密核心包上云。只从云端取回原图，无法还原完整相册。

想验证这条路径，可以按[小规模恢复演练](docs/recovery.md#小规模双云演练)从两端各取回一张照片，与本地原件逐字节比对。

## 文档导航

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
