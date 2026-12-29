# 安装器契约

本文件是安装器接受什么、产出什么、承诺什么的权威定义。任何消费安装器的东西 ——
自动化流水线、CI 任务、拿着 U 盘的人 —— 都可以只依赖本文件。

契约版本：**1**。产品版本：**0.6.1**。

本契约中哪些部分已由软件实现，记录在 `README.md` 的路线图里。本文件陈述契约，
不叙述进度。

## 1. 范围

安装器把*安装决策*变成一台装好的 Guix System，以及描述它的 `operating-system` 声明。

它不是配置管理器。安装之后，机器由 `guix system reconfigure` 与安装器留下的
配置文件管理。

## 2. 调用方式

| 方式 | 命令形态 | 需要什么 | 写入什么 |
|:--|:--|:--|:--|
| 交互 | `gradus` | 无 | 目标盘，仅在显式确认之后 |
| 来自配置 | `gradus --config FILE` | `FILE` 中的文件系统必须能在目标机上解析 | 目标盘、引导器 |
| 无人值守 | `gradus --answers FILE [--target DEV] [--erase]` | 完整的答案文件；它点名的盘，或 `--target` | 答案描述的一切 |
| 校验 | 上述任一加 `--dry-run` | 同上 | 什么都不写 |

`--dry-run` 执行每项检查、渲染出结果 `operating-system`、打印到标准输出，
然后在不触碰任何设备的情况下退出。

### 2.1 选项参考（v1）

| 选项 | 效果 |
|:--|:--|
| `--config FILE` | 按原样安装这份 `operating-system` 声明 |
| `--answers FILE` | 从 `FILE` 读取安装决策；据此渲染配置 |
| `--target DEV` | 系统盘，取代答案文件点名的那个。它同时移动引导器：BIOS GRUB 安装进**设备**，系统在一块盘、引导器在另一块盘，机器起不来 |
| `--erase` | 授予写入该盘的同意。答案文件自己的 `erase` 标志是另一个同意的来源；两者皆无时，带有文件系统的盘会被拒绝 |
| `--proxy URL` | 安装过程中使用此 HTTP/HTTPS 代理，覆盖答案文件 |
| `--no-proxy LIST` | 逗号分隔的绕过代理的主机，覆盖答案文件 |
| `--root DIR` | 目标文件系统挂载到其下的挂载点（默认 `/mnt`） |
| `--dry-run` | 校验并打印；不写任何东西 |
| `--yes` | 对确认提示一律回答"是"。它需要 `--erase`：一台没有人守着的机器，不该替操作员确认一次擦除 |
| `--log FILE` | 除默认位置外，把记录写入 `FILE` |
| `--version` | 打印产品与契约版本，退出码 0 |

`--config` 与 `--answers` 互斥。`--target` 不与 `--config` 同用：那个模式要按原样安装声明，在命令行替换它的设备，装出来的就是文件里没有的系统。

## 3. 配置模式

在 `--config` 模式下，安装器**不修改**声明。它会：

1. 校验该声明（等价于 `guix system build --dry-run`）；
2. 在尝试任何挂载之前，检查其中每个 `file-system` 设备能否在目标机上解析 ——
   按标签或 UUID；
3. 检查引导器目标是否合理（存在 UEFI 系统分区，或有可用的 BIOS 启动区域）；
4. 把声明中的文件系统挂载到目标根之下；
5. 用该声明运行 `guix system init`；
6. 按声明所述安装引导器。

因此声明中的设备名是调用方的责任。此模式刻意不执行任何分区：配置无法表达分区尺寸，
从中推断布局只能是猜测。

## 4. 答案文件格式

答案文件是用 Scheme 的 `read` 读取的 S 表达式。它描述的是*安装*，而不是整个系统：
它携带事实和少量策略，其余一切由渲染器从所选配置填充。

下文的 `schema-version` 为 **2**。该版本新增的每个键都是可选的并取所示默认值，
因此版本 1 的文件仍然有效，而版本 2 的文件会被旧安装器以未知键错误拒绝，
而不是被静默地部分应用。

```scheme
;; answers.scm —— schema 版本 2
((schema-version . 2)
 (profile . "desktop")
 (locale . "en_GB.utf8")
 (timezone . "Europe/London")
 (keyboard . "gb")
 (host-name . "workstation")
 (root-password . "$y$j9T$…")        ; 哈希；也接受明文，读取时哈希
 (root-ssh . key-only)               ; disabled（默认）| key-only | password
 (root-ssh-keys "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation") ; key-only 允许 root 用它登录

 (ntp
  (policy . daemon)                  ; off | once | daemon（默认 daemon）
  (servers . ("0.pool.ntp.org")))     ; policy 为 daemon 时使用

 (proxy
  (http . "http://proxy.example.net:3128")
  (https . "http://proxy.example.net:3128")
  (no-proxy . ("localhost" "cache.example.net")))

 (source
  (channels                           ; 包从哪里来，按顺序
   ((channel . "guix")                ; 名字，或仓库 URL
    (pin . "d69c96f6c3e8b0d0e4b3e5e1a2c3d4e5f6a7b8c9"))  ; 可选：提交
   ((channel . "capsa")
    (pin . "70f01d2f8ae7e273aa7780007c3cdea755532aeb")))
  (substitute-services
   ((name . "official")
    (url . "https://ci.guix.gnu.org")
    (kind . official))
   ((name . "lan-cache")
    (url . "http://cache.example.net")
    (kind . builder)
    (key . "cache.example.net.pub")))
  (tls-certificates . ("ca.pem")))    ; PEM 文件或路径；被 live 环境信任，
                                      ; 并安装进目标机

 (storage
  (mode . simple)                   ; simple | lvm | existing
  (disk . "/dev/nvme0n1")
  (erase . #f)
  (table-type . gpt)                ; gpt（默认）| msdos
  (esp-size . 1024)                 ; MiB；ESP（EFI）或 BIOS 启动分区
  (swap-size . 0)                   ; MiB；0 表示无交换分区
  (root-size . 0)                   ; MiB；0 表示磁盘剩余部分
  (filesystem . "ext4")             ; 能力表中的任意名称
  (options . "noatime")             ; / 的挂载选项
  (encryption (mode . luks)         ; LUKS1 —— GRUB 必须在启动时读取根
              (name . "cryptroot")
              (passphrase . "…"))   ; 绝不写入声明
  (mounts                           ; 附加磁盘及其挂载点，
   ((device . "/dev/sdb")          ; 每块盘只在自己的 erase 标志下写入
    (erase . #t)
    (table-type . gpt)
    (partitions
     ((mount-point . "/gnu")        ; / /home /data /gnu 或任意绝对路径
      (size . 0)                    ; MiB；0 表示磁盘剩余部分
      (filesystem . "btrfs")
      (options . "compress=zstd:3,noatime")
      (gnu-directory . #f)          ; #t：该分区的 gnu/ 就是下文的 /gnu
      (subvolumes                   ; 仅 btrfs；创建并声明
       ((name . "home") (mount-point . "/home")))))))
  (data-volumes . ()))              ; 除非该卷 erase? 为 #t，否则绝不格式化

 (boot
  (bootloader . grub-efi)           ; grub-efi | grub-bios | extlinux | u-boot | none
  (target . "/dev/nvme0n1")
  (kernel . linux-libre)
  (extra-kernel-arguments . ("console=ttyS0,115200"))
  (timeout . 5)                     ; -1 无限期等待
  (default-entry . 0)                ; 非负菜单索引
  (update-nvram . #t)                ; EFI 下 #f 使用可移动介质路径；BIOS 忽略此项
  (terminal-outputs . (console serial))
  (terminal-inputs . (serial))
  (serial-unit . 0)                 ; ttyS0；GRUB 开口前两者都需要
  (serial-speed . 115200))

 (network
  (management . dhcp)               ; dhcp | static
  (kind . wireless)                 ; ethernet | wireless
  (interface . "wlp1s0")
  (security . wpa-psk)              ; none | wpa-psk | wpa-eap
  (ssid . "ExampleNet")
  (passphrase . "[REDACTED]")       ; 默认只在安装期间使用
  (persist-credentials . #f))       ; 明确为 #t 才写入 root-only 配置

 (users
  ((name . "alice")
   (groups . ("wheel" "audio" "video"))
   (ssh-keys . ("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGRQ5qo7QqONl9NTwcIQD6Pm0xZMTtmgdPdtWVVarZBT alice@workstation"))))

 (desktop
  (environments . (gnome sway)))     ; 系统服务与包集合

 (software
  (package-groups . ())
  (extra-packages . ())
  (manifest . #f))

 (files                             ; 安装后写入目标机
  ((source . "ca.pem")              ; 内容，或路径，或 URL
   (destination . "/etc/ssl/certs/site.crt")
   (owner . "root:root")
   (mode . "0644")))

 (scripts
  (pre-install . "pre.sh")          ; 在 live 环境中、写入之前运行
  (post-install . "post.sh")))      ; 在目标机内、声明之后运行
```

`table-type` 是真实的选择而非提示。UEFI 固件通过 GPT 表项寻找引导器，因此
`grub-efi` 配 `msdos` 会被拒绝；LVM 目标以 GPT 准备（布局会在物理卷之前保留
BIOS 启动分区或 ESP），`msdos` 同样被拒绝。BIOS 两者皆可：GPT 上使用 1 MiB 的
BIOS 启动分区，msdos 上把 GRUB 嵌入 MBR 之后的间隙。

规则：

- 未知键是错误，不是被忽略。静默接受一个拼写错误，正是无人值守安装
  与操作者审阅过的内容产生差异的方式。
- **每一次拒绝都发生在写盘之前。** 声明无法表达的值，在读取答案时即被拒绝，
  并把原因附在携带它的键上。
- `software.package-groups` 命名安装器自带的包组。每个包组都是一个 Guix manifest
  文件，机器也可以单独用 `guix package -m <file>` 消费它；未知名称是错误，
  该组的包会加入 `software.extra-packages` 中列出的具名包。
- `software.manifest` 是可选的声明式包清单文件路径，格式为 Guix manifest
  形式，例如 `(specifications->manifest (list "hello" "git"))`。该键最多出现一次。
  Gradus 在运行安装前脚本或准备目标磁盘之前读取清单，逐项解析包规格，不执行
  清单中的代码。Gradus 按清单顺序将包规格追加到包组和
  `software.extra-packages` 之后。相对路径以安装器的当前工作目录为基准，
  而非答案文件所在目录。生成的声明直接包含包规格，保留版本和输出后缀，
  安装后不依赖该文件。任意 Scheme manifest 不受支持。
- `network.kind` 区分有线连接与无线连接，取 `ethernet`、`wireless`、`bond` 或
  `bridge`——即页面检测所能报告的种类；省略时默认为 `ethernet`。
  `network.security` 选择 `none`、`wpa-psk` 或 `wpa-eap`；带安全认证的
  无线连接必须有 SSID。WPA-PSK 口令和 EAP 口令都是答案中的秘密值：
  它们可供 live 安装器使用，但绝不写入 `/etc/config.scm`、Guix Store、
  命令行或安装记录。
- `network.name-servers` 属于静态寻址。使用 DHCP 的无头目标从租约取得
  解析器，而生成的 `dhcpcd-service-type` 没有 DNS 设置，因此 DHCP 连接上的
  服务器列表会被拒绝，而不是读取后丢弃。
- `network.persist-credentials` 默认为 `#f`。为 `#f` 时，凭据只存在于
  live 安装会话，安装完成后丢弃；目标若需要连接配置，只保留不含秘密的
  配置并在需要时重新索取。明确设为 `#t` 时，Gradus 将所选的
  NetworkManager 连接配置写入 `/etc/NetworkManager/system-connections/`，
  文件由 root 拥有且模式为 `0600`，使目标机能够自动重连。审阅页显示
  所选策略，但绝不显示秘密本身。持久化要求桌面 profile，因为读取该配置的
  是 NetworkManager；无头目标通过 `dhcpcd` 或 `static-networking` 提供连接，
  遇到 `#t` 会明确拒绝，而不是留下一个没有服务读取的文件。
- `wpa-eap` 的 `network.eap` 携带 EAP 方法、身份、可选匿名身份、口令或
  客户端证书以及 CA 证书选择。CA 为 `#f` 时允许继续，但必须明确警告
  认证服务器身份不会被校验。同一持久化策略适用于 EAP 口令；证书路径
  只作为 NetworkManager keyfile 的引用写入，不进入系统声明。
- `desktop.environments` 命名官方 Guix 安装器提供的环境：`gnome`、`xfce`、`mate`
  与 `plasma` 作为系统服务到来，`icewm`、`openbox`、`awesome`、`i3`、`ratpoison`、
  `exwm` 与 `sway` 作为包集合到来。未知名称是错误，`desktop` 内部的未知键同样是错误。
  配置必须与该选择一致：环境要求 `desktop` 或 `custom`，而没有环境的 `desktop` 是错误。
- 除 `schema-version`、`profile`、`storage` 与 `users` 外，每个键都是可选的；
  省略的键取文档化的默认值。
- `erase` 默认为 `#f`。数据卷绝不被隐式格式化；每个卷携带自己的 `erase?` 标志，
  `storage.mounts` 中的每块盘携带自己的 `erase` —— 一份同意绝不覆盖两块盘。
- `boot.timeout` 默认为 5 秒，0 表示立即启动，-1 表示无限期等待。
  旧答案中的 `boot.stop-at-menu` 为 `#t` 时优先使用 -1；为 `#f` 或省略时按 `timeout` 执行。
- Gradus 读取旧答案中的 `boot.keep-generations` 时提示该数量不生效。
  它不限制引导菜单中的历史代，也不启用自动升级或删除系统代。
- 当 `bootloader` 为 `none` 时，声明中仍须写入 `(bootloader #f)`，因为该字段没有默认值。
  Gradus 向 `guix system init` 传入 `--no-bootloader`，保留现有引导器不变。
  审阅阶段会提醒操作者，这台机器无法自行启动。
- 替代服务的 `kind` 决定是否需要密钥。`mirror` 提供由原构建者签名的官方 store
  路径，不需要新密钥；`builder` 为自己的产物签名，必须携带一个。
- `network.interface` 是内核接口名：不超过 15 个字符，不含空白，也不含 `/` 与 `:`。
  它被原样写入 NetworkManager 的 keyfile 与 `wpa_supplicant` 命令行，因此一个能
  携带换行的名字注入的是一条 keyfile 设置，而不是指名一个设备。
- 安装器不写的值就不读回：答案文件是操作者的，安装器绝不改写它以求一致。
- 渲染器是确定性的：同一版本下，同一份答案文件与同一配置产生同一份声明。
- 加密在安装器无法兑现之处、在任何写盘之前被拒绝：`lvm` 存储下，以及与交换分区
  同时出现时（交换会位于容器之外，成为明文）。口令用于格式化容器，绝不写入声明；
  声明携带容器的 LUKS UUID，那是 GRUB 唯一能解锁的形式。没有该 UUID 的声明不会被写入。
- `storage.mounts` 条目命名的是挂载点，不是分区。非绝对路径的挂载点，
  或会遮蔽另一个已声明挂载点之父级的挂载点，都是错误。
- `gnu-directory` 标记唯一一个分区或数据卷：它的 `gnu/` 子目录就是系统的
  `/gnu`。这是一块还要承载其他目录树的盘 —— 项目、缓存、容器 —— 一并也
  承载 store 的方式，而不必让 store 独占一个分区。标记是操作者唯一要写的
  东西：它命名的结构由安装器推导，而且每次都以同一种方式推导 —— 因为顺序
  弄错的结果是机器起不来，而不是难看。被标记的卷先挂在自己的挂载点上，同一
  块设备随后再挂到 `/gnu`，好让引导器找得到 store，最后把该设备的 `gnu/`
  目录 bind 到 `/gnu` 之上 —— 前两者是启动文件系统、顺序如此，bind 紧随其后。
  挂载点已经是 `/gnu` 的条目上拒绝该标记：那是直接布局，不需要标记。第二个
  标记同样被拒绝 —— 一台系统只有一个 `/gnu`。在安装器会格式化的分区上，该
  标记创建 `gnu/`；在采用的卷上，它复用已有的 `gnu/`，缺失时只创建这一个
  目录。采用的卷无论哪种情况都绝不格式化。该分区的根还带一个指向 `gnu/store`
  的 `store` 符号链接：引导器直接读设备，不经过 bind，而 Guix 的 GRUB 生成器
  会把内核路径中的 `/gnu` 挂载点剥掉 —— 于是它要找的是那个设备上的 `/store/…`，
  只有这个符号链接让那条路径存在。
- `scripts` 被执行，而不是被安装器解释：`pre-install` 在目标被写入之前于 live 环境中
  运行，`post-install` 在声明安装之后、目标卸载之前于目标机内运行。
  `--dry-run` 两者都不运行。非零退出会停止安装，并以脚本自身的失败报告，
  而不是以安装器错误报告。

### 4.1 源与信任

安装器绝不添加自己的源。答案文件中的源列表按书写顺序使用，既用于 live 环境，
也用于目标机的 `guix-configuration`。

签名检查绝不放宽。镜像加速；它不担保。为 live 环境授权的密钥就是写入目标机的
同一组密钥，因此只在安装期间存在的密钥不会在首次启动时悄然消失。

`tls-certificates` 条目在安装期间被信任并保留在目标机上，使新系统上的第一次获取
也能成功。证书从文件或路径读取 —— 绝不通过它们本要认证的连接去获取。

其机制是一个由拼接构建的 PEM 包：本机已经信任的证书在前，答案文件指名的在后。
构建它不需要任何工具 —— 不需要 `openssl rehash`（`nss-certs` 自己只在构建期使用它），
而为了省一次文件复制就给安装介质添加一个运行时依赖，并不划算。
不是证书的源在包被写入之前就被拒绝，也因此在用它做任何获取之前就被拒绝。

该包落在目标机的 `/etc/gradus/ca-certificates.crt` —— 一个安装器本就拥有的目录，
绝不放在 `/etc/ssl`（那是系统配置拥有的）。`SSL_CERT_FILE`、`GIT_SSL_CAINFO`
与 `CURL_CA_BUNDLE` 都指向它：在 live 环境中是安装期间，之后是目标机的
`guix-configuration`。`GIT_SSL_CAINFO` 是 git 读取且没有它就拒绝工作的变量，
而这三个也正是 Guix 自己的服务所设置的。整条链端到端成立，只能在安装介质上证明，
而不是在开发机上 —— 测试 T13 对它进行测量。

频道是按**名字**声明的，不是指向一个文件：频道文件由安装器生成，供 Guix 读取。
名字若不是 URL，就对照发行版自己的词汇表解析；无法识别的名字原样传递，而不是
猜成一个 URL —— 猜错就是一个静默构建不起来的频道。

`pin` 是提交，不是分支：安装器拒绝分支名，因为「最新」正是目标机应该停止追逐的东西。
不写 `pin` 的频道跟随它的默认分支。

频道会在安装任何东西之前用 `guix pull -C` 应用到**运行中的安装环境** ——
`guix system init` 没有频道选项，所以声明要的包只能来自已经在那里的频道。
安装器把频道文件写到目标机的 `/etc/gradus/channels.scm`，并把每个频道解析到的提交
记入溯源；此后绝不再改写该文件。

## 5. 产物

成功安装后，在目标机上：

| 路径 | 内容 |
|:--|:--|
| `/etc/config.scm` | 实际被安装的那份 `operating-system` 声明 |
| `/etc/gradus/answers.scm` | 所用的答案，或说明使用了 `--config` 模式 |
| `/etc/gradus/provenance.scm` | 安装器版本、契约版本、Guix 修订、UTC 时间戳 |
| `/var/log/gradus-install.log` | 完整记录 —— 当 `/var/log` 只读（live 介质上即如此）时回退到 `/tmp/gradus-install.log`；实际使用哪一条由本次运行自己报告 |

`/etc/config.scm` 与被审阅的那份文件逐字节相同：不重新格式化，不事后重新生成。
溯源存在的意义，是让"这台机器上有什么"与"要求了什么"可以在不猜测的情况下比较。

声明与答案也可以从审阅页面保存到可移动介质。保存是一份被审阅的配置离开安装器、
进入仓库的方式。

## 6. 保证

1. **未经同意不写入任何东西。** 带有文件系统的设备除非被 `--erase` 点名否则被拒绝，
   且确认会重复设备名与它的尺寸。
2. **既有的文件系统不被打扰。** `erase? = #f` 的数据卷被挂载，绝不被准备。
   重装保存数据靠的就是这一条。
3. **声明就是产物。** 被安装的与被存放在目标机上的，是同一个文件，逐字节相同。
4. **拒绝先于写入。** 每一项可能失败的检查都在第一个字节抵达磁盘之前运行。
5. **失败按目标的实际情况报告**，而不是按它本应有的情况。

## 7. 退出状态

| 代码 | 含义 |
|:--|:--|
| 0 | 成功 |
| 1 | 用法错误 |
| 2 | 配置或答案文件中的校验错误 |
| 3 | 目标不适用（已挂载、缺失、过小、live 介质、权限不足） |
| 4 | 安装失败 |
| 5 | 被操作者中断 |

`scripts` 中声明的脚本失败属于安装失败：退出码 4，并在报告中带上脚本自身的状态与输出。

退出码 3 或 4 之后，安装器会准确报告哪一步失败、以及目标机上目前是什么状态。
它不会尝试自动修复。

## 8. 不保证

- v1 不支持从部分写入的磁盘续装。失败的安装从头重试；操作者会被告知目标处于什么状态。
- 不迁移、不升级已安装的系统。
- 不做安装后配置。那是 `guix system reconfigure` 的职责。
- 不回滚在运行中的 live 系统上执行过的激活。安装器只安装；它不改动一个正在运行的系统。

## 9. 兼容性与版本

- **契约版本**只在既有调用方会被破坏时改变：选项被删、答案文件键被删、产物路径改变、
  保证被改变。产品主版本跟随契约主版本。新增一个可选答案键 —— 包括 schema 版本 2
  新增的每一个键 —— 不算破坏：版本 1 的文件仍然有效。
- **产品版本**遵循 SemVer。新增页面、新增可选答案键或新增目标架构都是一次次版本递增。
- 答案文件声明自己的 `schema-version`；安装器拒绝它未实现的 schema，
  而不是忽略未知字段。
- 支持的 Guix System：产品发布时的当前稳定版本，记录在
  `/etc/gradus/provenance.scm` 中。
