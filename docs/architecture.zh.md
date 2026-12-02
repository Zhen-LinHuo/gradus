# 架构

Gradus 是一个安装器，多个前端。核心 —— 答案 schema、向导状态机、存储操作与安装管线 ——
对终端、浏览器或屏幕一无所知。前端渲染核心的数据并向它馈入输入。
控制台 TUI（`gradus/script.scm --tui`）与 Web 前端（`gradus/server.scm` 加 `gradus/web/`）
都是前端：前者说终端，后者以 XML 说在向导状态机之上，任何一方都不许为此改动核心。

契约版本：**1**。产品版本：**0.3.0**。

## 设计模式

这个模式是**建立在有限状态机之上的模型–视图–控制器（MVC + FSM）**。

- **模型（Model）** —— 核心的数据：答案 schema、选择模型、文件系统能力表，
  以及把它们变成一份声明的纯函数。纯记录、无 UI 导入，对每个前端只有一个真相。
  **硬件探测也属于这里**——磁盘、接口、carrier 状态、DHCP 发出的租约——
  因为两个前端绝不能对"这台机器有什么"给出不同答案。当前端 A 的错误答案
  也会在前端 B 成为错误时，该探测就属于核心；自己枚举设备的前端，
  等于把一个决定从模型里挪进了一个窗体。
- **视图（View）** —— 前端。它们渲染模型并回报输入；从不计算模型。
  ncurses TUI、Web 前端、以及 `--config`/`--answers` 命令行是同一个模型的三个视图。
- **控制器（Controller）** —— 状态机。`wizard.scm` 决定哪个页面接续哪个、以及"返回"能走多远；
  `review.scm` 决定一份声明何时适合安装。它们接收视图的输入、推动模型，
  并交给视图一个待绘制的新状态。

FSM 这一半解释了为什么"返回"不是一个栈，而是一个由状态机以守卫作答的问题。
MVC 这一半解释了为什么三个前端能共享一个真相 —— 而下面那条规则正是维持这一点的保障。

## 导航的两层

向导有**步骤**与**页面**，这个区分是结构性的，不是装饰性的：

- `wizard.scm` 里的 `%wizard-steps` 是**页面**列表：可到达的编辑屏，每个前端都走这些。
- `%visible-steps` 是**步骤**列表：浏览器侧边栏显示的东西。它是页面列表的**一种呈现**，
  允许把若干页面折叠成一个步骤。

设置屏和其它页一样是页面；使它成为 hub 的，是它的控件是**指名所代表页面**的 summary。
从它跳到某个页面不需要回答任何东西，返回时回到它——那是**状态机里的守卫**，
不是前端的约定，所以控制台以后可以采用同一形状，而模型不必改变。

控制台目前线性走查页面，并在最后显示渲染出的声明。那是同一个模型的另一种呈现；
模型里没有任何东西知道正在使用哪一种呈现。

## 分层

```mermaid
flowchart TB
    subgraph core["core — pure data and pure functions, no UI imports"]
        ANS["answers.scm<br/>answer schema and validation<br/>(raises typed conditions)"]
        WIZ["wizard.scm<br/>page and field state machine<br/>(fields are plain data)"]
        SEL["selection models<br/>(channels, substitutes, proxy,<br/>package patterns, kernel arguments)"]
        FS["filesystem capability table<br/>(one row per supported file system)"]
        OPS["storage.scm · install.scm<br/>render.scm · serialize.scm<br/>review.scm"]
    end
    subgraph fe["frontends — thin clients"]
        TUI["tui.scm<br/>(ncurses)"]
        WEB["web front end"]
        CLI["--config / --answers<br/>(no interaction)"]
    end
    TUI --> WIZ
    WEB --> WIZ
    WIZ --> ANS
    WIZ --> SEL
    WIZ --> OPS
    OPS --> FS
```

维持分层诚实的那条规则：**核心模块不得导入前端，前端也不得越过向导状态机
伸手进入存储或安装代码。** 前端从核心需要的任何东西，都必须能作为下面数据契约的一部分来表达。

## 核心的数据契约

### 1. 答案 schema（`answers.scm`）

什么是安装决策的唯一真相。键、类型、必填字段与跨字段规则都在这里。
两个前端与 CLI 都对它校验；校验器是同一份代码。

### 2. 向导页面模型（`wizard.scm`）

一个页面是一个字段列表；一个字段是纯数据：

```
(label, kind, value, options)
```

`kind` 是 `menu`、`text`、`password`、`check`、`action` 之一。默认值、选项列表与
逐字段校验都是数据，而不是前端里的代码分支。TUI 用 ncurses 绘制这个结构；
Web 前端把它渲染成 HTML。当一个页面需要新控件时，先在这里新增字段类型，
然后每个前端都实现它。

### 3. 选择模型（`selection.scm`）

镜像源与替代服务器的列表、代理设置、内核参数、包模式 —— 每个都是
从答案中读取、以列表形式呈现、并由前端收集的纯数据。

### 4. 文件系统能力表（`fs.scm`）

一个受支持的文件系统是一行数据，而不是散布在各模块中的一组分支。
通用处理是统一的：准备步骤用标签创建文件系统、识别步骤读回标签与 UUID、
挂载步骤用该识别寻址卷、`render.scm` 与 `serialize.scm` 声明它、
引导行说明引导器需要知道什么。

| 问题 | 由谁回答 |
|:--|:--|
| 哪个包提供工具 | `tool-package` |
| 如何创建并打标签 | `mkfs` 工具与标签参数 |
| 如何读回标签与 UUID | `identify` 命令 |
| 挂载后的源如何寻址 | `mount-source`：标签、UUID 或设备 |
| 最后一次写入后如何安定 | `settle` 命令，或无 |
| Guix 声明是什么样 | `declaration` |
| 引导器需要知道什么 | `boot-notes` |

### 5. 典型条件

校验失败会引发一个带消息的条件。核心不打印到 stdout；前端展示消息。
CLI 以非零退出码退出。TUI 会显示一条可读的错误。Web 前端返回一个 XML `<error>` 元素。
同一个条件类型在三处是一样的。

## 规格所在之处

规格由 `docs/` 中的文档承担：`contract.md`（答案 schema 与 CLI）、`pages.md`（每个页面收集什么）、
`install-flow.md`（阶段顺序与意图）、`testing.md`（验收测试与硬件矩阵）、
`webui.md`（Web 前端的堆栈、主题与 API）、`implementation.md`（语言、模块布局与 Guix 边界）。
核心不依赖文档的措辞；文档依赖核心的模块名。

## 横切不变量

**秘密。** 口令与密码绝不出现在命令行、日志行或溯源记录中。唯一的传输方式是
`with-secret-file`：`/dev/shm` 上一个 0600 的文件，按路径传给工具，操作结束后删除。

**日志。** 核心写入带阶段标记（`[1/4]` … `[4/4]`）的记录：默认为
`/var/log/gradus-install.log`，当该路径不可写时（live 介质上它只读）回退到
`/tmp/gradus-install.log`。实际路径会被报告，读者不会盯着一个没人写的文件。
安装所运行命令的输出也一并抄进同一份记录。
前端显示日志输出；它们从不写日志。

**语言。** 面向用户的字符串在核心中是表。控制台 TUI 只提供英文 —— Linux 控制台无法用其
512 字形的固定字体渲染 CJK —— Web 前端提供同一张表，包括中文。翻译是填一张表，而不是改两个代码库。

**挂载选项。** 答案以 `mount(8)` 的拼写携带一个字段，渲染器将其拆分：
Guix 命名为挂载标志的记号 —— `noatime` 写作 `no-atime` —— 写入声明的 `flags`，
其余部分（如 `compress=zstd`）写入其 `options`。反过来写，内核会在开机时拒绝该挂载，
而那时安装早已看起来完成了。

## 前端要求

一个 Gradus 前端是一个薄客户端，它必须：

- 渲染核心提供的页面结构；
- 在离开页面时提交字段值；
- 展示校验错误与拒绝；
- 展示安装日志；
- 不自己决定业务规则。

TUI 是第一个这样的客户端，它直接使用页面模型。Web 前端遵循同样的契约。

## 打包

构建介质由 `conf/live.scm` 定义。它包含 Guix、parted、cryptsetup、dosfstools、
e2fsprogs、util-linux、tmux、guile、guile-ncurses，以及安装器的模块。
安装器通过 `--answers`/`--config`/`--tui` 调用；它不需要图形栈，因为控制台是前端。

## 测试层次

| 层次 | 内容 | 运行方式 |
|:--|:--|:--|
| 单元 | 每个核心模块的 SRFI-64 测试 | `make check` |
| 走查 | 向导在 pty 中逐页通过，验证模式，不写任何东西 | `make walkthrough` |
| 矩阵 | 每个文件系统 × 固件组合的真实虚拟机安装 | `make vm-install` |
