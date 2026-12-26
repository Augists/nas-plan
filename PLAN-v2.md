# 存储与备份设计

[![数据盘、系统盘、独立校验盘与双云的读写关系](docs/storage.svg)](docs/storage.svg)

## USB 通路实测

![服务器、AS2107 和四个盘位的 USB 速率](docs/usb-path.svg)

在这台机器上，数据盘与校验盘都经过同一个 AS2107 集线器。2026-12-27 从 Linux 读取的连接状态如下。重新插拔、换线或换接口后应重新核对。

| 观察位置 | 读数 | 可以得出的结论 |
|---|---|---|
| xHCI 根集线器 | `lsusb -t` 显示 10000M，根节点的 SSP 描述符只列出 5 Gbit/s | 根节点读数不能单独证明某个物理插口支持 10 Gbit/s |
| 硬盘柜 AS2107 | USB BOS 描述符列出收发各 5 和 10 Gbit/s 两档，当前 `speed` 为 5000 | 柜内集线器声明支持 10 Gbit/s，本次上行协商为 5 Gbit/s |
| 四个 D4 DAS 桥接器 | 各 5000M | 每个盘位分别连到集线器，同时传输时共享上行带宽 |

在 Linux 上先用 `lsusb -t` 看完整树，再用[只读检查脚本](scripts/usb-link.py)从实际挂载点反查路径。脚本读 sysfs，不读写磁盘内容，也不输出序列号。参数应为物理盘的直接挂载点。

```bash
lsusb -t
python3 scripts/usb-link.py /mnt/disk1
python3 scripts/usb-link.py /mnt/parity
```

沿输出从根节点往下找两块盘共同经过的集线器，重点看该节点的当前速率。SSP 是 SuperSpeedPlus，描述符列出的是设备报告的单通道能力。缺少该行时可能是描述符不可读或未提供，不能据此判定线材规格。

若要排查 10 Gbit/s，先确认主板对应物理接口的规格。维护时停写并安全卸载整柜磁盘，分别换用已知支持 10 Gbit/s 的线材和接口，每次只更换一个条件。重新挂载后复查上行速率。不要在同步或抽检中拔线。即便上行达到 10 Gbit/s，单个桥接器仍可能是 5 Gbit/s，主要收益在多盘并发。

## 为什么有两条访问路径

局域网电脑访问 Samba 的 `NAS` 共享。Samba 导出 `/mnt/pool`，mergerfs 把数据盘上的目录呈现在这里。目前池里只有 `/mnt/disk1` 一个分支，所以 `/mnt/pool/photos` 和 `/mnt/disk1/photos` 指向同一批历史照片。共享目录本身不增加备份份数。

容器直接挂载所需的磁盘目录，读写权限按用途区分。CachyOS 主机负责挂载、共享、校验和定时任务。更换容器时要保留原来的路径映射。

| 应用 | 主机目录 | 容器内的用途 |
|---|---|---|
| Immich | `/mnt/disk1/apps/immich` | `/data` 可写，管理手机上传的文件 |
| Immich | `/mnt/disk1/photos` | `/photos` 只读，索引已有图库 |
| Jellyfin | `/mnt/disk1/media` | `/data` 只读，扫描和播放影音 |
| qBittorrent | `/mnt/disk1/downloads` | `/data/downloads` 可写，默认不参与 SnapRAID 校验 |

只读限制仅对相应容器生效。通过可写共享修改文件仍会影响原件，尤其应避免直接移动 Immich 托管目录中的内容。

## 一份文件放在哪里

| 路径 | 用途 | 恢复来源 |
|---|---|---|
| `/mnt/disk1/photos` | 历史照片，挂给 Immich 的只读外部图库 | 两家云盘的 `cachynas/photos` |
| `/mnt/disk1/apps/immich` | 手机上传原图、实况视频和 XMP | 两家云盘的 `cachynas/apps/immich` |
| `/mnt/disk1/Phone` | 按时间、事件组织的相对软链接和搜索页 | 用原图、数据库和私人规则重建 |
| `~/docker/immich/db19` | PostgreSQL 活动数据 | 逻辑导出，不能直接复制正在写入的库 |
| `/mnt/disk1/backups/immich` | 每日数据库导出，保留最近 14 份 | 最近一份进入下次核心归档 |
| `~/backups/core` | age 加密的配置、清单和数据库包，本地保留 6 份 | 双云 `cachynas/core` 的加密包和校验文件 |
| `/mnt/disk1/media`、`downloads`、`docs`、`personal` | 影音、下载、文档、个人资料 | 默认照片任务不覆盖，重要文件须另设备份 |

## 磁盘与共享

数据盘采用独立文件系统。mergerfs 在 `/mnt/pool` 提供合并视图，Samba 分享该视图。一份文件完整保存在一块盘上。扩容时先确认校验盘可用空间足够容纳最大数据盘，再逐一调整挂载、mergerfs 分支和 SnapRAID 配置。[SnapRAID 模板](configs/snapraid.conf) 只列出一块数据盘。

SnapRAID 每次同步才更新校验，无法保护最后一次同步之后的所有变化。发现大量意外删除时先暂停同步。下载、回收站及临时文件等排除项以配置为准。不要把校验盘加入共享池。

实机还排除了 Immich 的 `thumbs/`、`encoded-video/` 和 `profile/`。前两者可由原件重新生成，头像需要单独保留。[通用模板](configs/snapraid.conf)没有默认排除这三个目录，部署时按实际需求决定。

**扩容时还要检查直接引用磁盘路径的服务。** 例如增加第二块 4 TB 数据盘后，合并视图可提供约 8 TB 的标称容量，但现有容器和[照片备份脚本](scripts/cloud-sync.sh)仍指向第一块盘。将照片迁往新盘前，先调整挂载和备份来源，再通过[小规模恢复演练](docs/recovery.md)确认新路径已受保护。

## 双云与核心归档

OpenList 将两家云盘提供给本机 WebDAV。rclone 使用 `aliyun` 和 `baidu` 两个独立 remote。照片任务使用 copy，远端多出的文件不会自动清理。同名内容仍可能被覆盖。检查只比较路径与大小，等长改写可能漏检。重要文件应抽样读回。

手机备份排除缩略图、转码、头像和应用内数据库备份。相册关系、收藏、用户和识别索引依赖数据库。云端照片可能比最近的月度数据库副本更新。迁移或大批量整理前，应另存最新数据库导出。

核心归档包含项目、应用配置、用户服务、部分系统配置和最新数据库导出。OpenList、媒体管理和监控使用独立 SQLite 快照。排除 Git 历史、本地基线、活动数据库和缓存。包含的账号和令牌受 age 加密保护，私钥及 OSS 凭据须另存。丢失私钥会导致备份无法解密。
