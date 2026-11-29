# 安装器契约

本文件是安装器接受什么、产出什么、承诺什么的权威定义。任何消费安装器的东西 ——
自动化流水线、CI 任务、拿着 U 盘的人 —— 都可以只依赖本文件。

契约版本：**1**。产品版本：**0.3.0**。

本契约中哪些部分已由软件实现，记录在 `README.md` 的路线图里。本文件陈述契约，
不叙述进度。

## 1. 范围

安装器把*安装决策*变成一台装好的 Guix System，以及描述它的 `operating-system` 声明。

它不是配置管理器。安装之后，机器由 `guix system reconfigure` 与安装器留下的配置文件管理。

## 2. 调用方式

| 方式 | 命令形态 | 需要什么 | 写入什么 |
|:--|:--|:--|:--|
| 交互 | `gradus` | 无 | 目标盘，仅在显式确认之后 |
| 来自配置 | `gradus --config FILE --target DEV` | `FILE` 中的文件系统必须能在目标机上解析 | 目标盘、引导器 |
| 无人值守 | `gradus --answers FILE --target DEV --erase` | 完整的答案文件 | 答案描述的一切 |
| 校验 | 上述任一加 `--dry-run` | 同上 | 什么都不写 |

`--dry-run` 执行每项检查、渲染出结果 `operating-system`、打印到标准输出，
然后在不触碰任何设备的情况下退出。

### 2.1 选项参考（v1）

| 选项 | 效果 |
|:--|:--|
| `--config FILE` | 按原样安装这份 `operating-system` 声明 |
| `--answers FILE` | 从 `FILE` 读取安装决策；据此渲染配置 |
| `--target DEV` | 接收引导器（以及在 `--erase` 下，系统）的设备 |
| `--erase` | 允许写入 `DEV`。没有它时，带有文件系统的设备会被拒绝 |
| `--proxy URL` | 安装过程中使用此 HTTP/HTTPS 代理。影响替代获取与镜像源访问，不影响声明中的配置 |
| `--dry-run` | 校验并打印计划，不写任何东西 |
| `--root DIR` | 目标挂载点（默认 `/mnt`） |
| `--tui` | 打开向导界面 |
| `--log FILE` | 把日志写到 `FILE` 而不是默认位置 |
| `--version`、`--help` | 打印版本或使用说明 |

`--target` 与 `--erase` 属于命令行（命令行接口），而答案文件（schema）描述的是系统，
不描述如何调用。

## 3. 成功与失败

### 3.1 成功

安装完成时，目标机上存在：

- `etc/config.scm` —— `operating-system` 声明；
- `etc/gradus/provenance.scm` —— 安装时刻的溯源记录；
- `etc/gradus/answers.scm` —— 操作者实际使用的答案文件副本；
- 被安装的系统本身。

若声明含通道，则目标机的 `/etc/guix/channels.scm` 中包含相同的通道。

### 3.2 失败与退出码

| 退出码 | 含义 |
|:--|:--|
| 0 | 成功 |
| 1 | 用法错误（未知选项、缺失参数） |
| 2 | 答案文件无效（未知键、缺失必填、校验失败、值无法被声明表达） |
| 3 | 安装前检查失败（缺设备、设备被占用、无法格式化、文件系统无法挂载） |
| 4 | 安装期间失败（`guix system init` 失败、引导器安装失败、后置脚本失败） |

**每次失败都附带一条人类可读的消息**，说明是什么失败了以及为什么。

## 4. 无人值守契约

无人值守安装的输入是一个 Scheme 数据文件。下面是 schema version 2 的一个例子：

```scheme
;; answers.scm — schema version 2
((schema-version . 2)
 (profile . "custom")              ; headless | desktop | custom
 (locale . "en_US.utf8")
 (timezone . "UTC")
 (host-name . "target")
 (proxy . "http://proxy:3128")
 (source
  (channels "/etc/guix/channels.scm")
  (substitute-services
    ((url . "https://mirror.example.com/guix") (kind . mirror)
     (key . "base64-encoded public key"))
    ((url . "https://ci.guix.gnu.org") (kind . official)))
  (tls-certificates . ("ca.pem")))

 (storage (mode . simple) (disk . "/dev/sda")
          (table-type . gpt)                 ; gpt | msdos
          (filesystem . "ext4")              ; any name in the capability table
          (options . "noatime")              ; mount options for /
          (esp-size . 1024) (swap-size . 0) (root-size . 0)
          (encryption (mode . luks) (name . "cryptroot")
                      (passphrase . "…"))
          (mounts
           ((device . "/dev/sdb") (erase . #t) (table-type . gpt)
            (partitions
             ((mount-point . "/gnu") (size . 0) (filesystem . "btrfs")
              (options . "compress=zstd,noatime")
              (subvolumes ((name . "home") (mount-point . "/home")))))))
          (data-volumes . ()))

 (boot (bootloader . grub-efi) (timeout . 5) (terminal-outputs console serial)
       (serial-unit . 0) (serial-speed . 115200)
       (extra-kernel-arguments "console=ttyS0,115200"))

 (network (management . static) (interface . "eno1")
          (address . "192.168.1.10/24") (gateway . "192.168.1.1")
          (name-servers . ("192.168.1.1")))

 (ntp (policy . daemon) (servers . ("pool.ntp.org"))) ; off | once | daemon

 (users ((name . "alice") (group . "users") (password . "$6$…")
         (ssh-keys . ("ssh-ed25519 AAAA… alice@host"))))
 (root-password . "$6$…")        ; #f means the account is locked
 (root-ssh . disabled)           ; disabled | key-only | password
 (root-ssh-keys . ("ssh-ed25519 AAAA… ops@bastion"))

 (desktop (environments . (gnome xfce))) ; environments the official installer offers

 (software (base-profile . "headless")
           (package-groups . ("core-devel" "server-file"))
           (extra-packages . ("htop" "tmux" "rsync")))

 (files ((source . "ca.pem") (destination . "/etc/ssl/certs/site.crt")
         (owner . "root:root") (mode . "0644")))

 (scripts (pre-install . "pre.sh") (post-install . "post.sh")))
```

规则：

- 未知键是错误，不是被忽略。静默接受一个拼写错误，正是无人值守安装
  与操作者审阅过的内容产生差异的方式。
- **每一次拒绝都发生在写盘之前。** 声明无法表达的值，在读取答案时即被拒绝，
  并把原因附在携带它的键上。
- `software.package-groups` 命名安装器自带的包组。每个包组都是一个 Guix manifest 文件，
  机器也可以单独用 `guix package -m <file>` 消费它；未知名称是错误，
  该组的包会加入 `software.extra-packages` 中列出的具名包。
- `desktop.environments` 命名官方 Guix 安装器提供的环境：`gnome`、`xfce`、`mate`
  与 `plasma` 作为系统服务到来，`icewm`、`openbox`、`awesome`、`i3`、`ratpoison`、
  `exwm` 与 `sway` 作为包集合到来。未知名称是错误，`desktop` 内部的未知键同样是错误。
  `profile` 必须与该选择一致：环境要求 `desktop` 或 `custom`，而没有环境的 `desktop` 是错误。
- 除 `schema-version`、`profile`、`storage` 与 `users` 外，每个键都是可选的；
  省略的键取文档化的默认值。
- `erase` 默认为 `#f`。数据卷绝不被隐式格式化；每个卷携带自己的 `erase?` 标志，
  `storage.mounts` 中的每块盘携带自己的 `erase` —— 一份同意绝不覆盖两块盘。
- `bootloader` 可以是 `none`。此时不安装任何引导器，既有的引导器保持不动；
  渲染器省略该字段，审阅摘要显示"不安装引导器"。
- `root-password` 是 `#f` 表示 root 账户被锁定。rootSSH 访问不因此改变：
  密钥仍被安装（见 `root-ssh-keys`），策略由 `root-ssh` 单独决定。
- `desktop` 与 `profile` 的组合有约束：`custom` 需要非空的 `software`；
  环境要求 `desktop` 或 `custom`。
- `storage.mode` 可以是 `simple`、`lvm` 或 `existing`。`existing` 用于复用已有的
  LVM 或 mdadm 布局 —— 操作者已装好的数据盘、LVM 卷组 —— 由安装器识别。
  那些数据卷被**收养，从不创建**；每个数据卷携带自己的 `erase?` 标志。
- `storage.mounts` 是 schema version 2 中的键：它描述要创建在命名磁盘上的挂载点。
  每个条目携带自己的 `erase` 同意、自己的分区表类型，以及其分区的列表；
  每个分区携带挂载点、尺寸、文件系统、可选的挂载选项，以及（对 btrfs 而言）子卷。
- 文件系统可以是 `grub-efi` 或 `grub-bios`。对 EFI 机器，引导器是 `grub-efi`，
  且必须有一个 ESP。对 BIOS 机器，引导器是 `grub-bios`。

## 5. 安装过程中写入什么

| 阶段 | 写入 | 说明 |
|:--|:--|:--|
| 准备 | 分区、格式化、挂载 | 需要 `--erase`；由 `storage.mode` 决定 |
| 声明 | `etc/config.scm` | 由答案渲染 |
| 溯源 | `etc/gradus/provenance.scm` | 通道、镜像源、代理、文件系统标签、时间戳 |
| 答案副本 | `etc/gradus/answers.scm` | 操作者实际使用的文件，原样复制 |
| 目标文件 | `files` 列出的路径 | 在声明之后写入，按 owner 与 mode |
| 后置脚本 | 目标机内的 `/bin/sh` | 在声明之后、卸载之前执行 |
| 引导器 | 按引导器而定 | `grub-efi` 写入 ESP；`grub-bios` 写入 MBR 或 BIOS 启动分区 |

**安装器不写：** 桌面配置、用户的 shell 环境、网络管理器的连接配置 —— 这些属于声明。

## 6. 溯源

`etc/gradus/provenance.scm` 是一份 Scheme alist：

```scheme
((install-time . "2026-01-01T00:00:00Z")
 (channels . ((name . "nonguix") (url . "https://…") (commit . "…")))
 (substitute-services . ((url . "https://…") (kind . mirror)))
 (proxy . #f)
 (file-system-labels . (("GRADUS-ROOT" . "12345678-…") …))
 (schema-version . 2)
 (version . "0.3.0"))
```

溯源记录不包含口令、口令哈希或私钥。

## 7. 安全保证

- 未使用的设备不被触碰。
- 只有在 `--erase` 存在时才写入带有文件系统的设备。
- 无 `--erase` 时，`--config` 会拒绝带有文件系统的设备。
- 加密容器使用 LUKS2。
- 口令不被记录。脚本按路径调用。
- 答案中的代理 URL 凭据视为秘密。

## 8. 界面语言

控制台 TUI 提供英文。Web 前端提供英文与中文。选择在本地化页面完成，
由 `locale` 键承载。两种语言的页面结构相同。

## 9. 版本与兼容性

- 契约版本描述答案 schema 与命令行接口。
- 产品版本描述实现的成熟度。
- **新增一个可选答案键（包括 schema version 2 增加的每一个键）不算破坏性变更。**
  契约版本不会因此移动。
- 更改现有键的语义、删除键、或更改 CLI 的行为需要一次版本提升，
  并伴随一次迁移说明。

## 10. 上游边界

本契约与安装器在 `(gnu system)` 与 `(guix …)` 之上描述系统，而不是替代它们。
安装器的产物是一个 Guix System 声明。声明所消费的服务属于上游。
