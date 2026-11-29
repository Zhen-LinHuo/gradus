# 实现

产品版本：0.3.0。契约版本：1。

## 语言：Guile Scheme

安装器用 Guile Scheme 编写，与 Guix 自身同一种语言。

这个决定不是感情用事。由此得到三个性质：

1. **单一配置模型。**产物是一个 Scheme 程序。用求值它的同一种语言生成它，
   就不存在第二套近似的 `operating-system`、服务或 gexp 模型需要同步维护。
2. **错误来自同一个求值器。**一份格式错误的声明，无论手写还是从答案渲染而来，
   都在同一处、以同样的消息失败。
3. **上游路径保持开放。**Guix 自己的安装器位于 `gnu/installer/`。
   Scheme 实现可以作为补丁向那里贡献页面；另一种语言的实现只能贡献想法。

两个实际后果强化了这个选择：安装镜像本就包含 Guile 与 Guix，无需携带额外的运行时闭包；
项目也可以打包成一个普通的 Guix 包。

## 与 Guix 的边界

用 Guix 的模块来**构造和检查**声明。把 `guix` 命令作为**子进程**来构建、校验和安装。

这样划分的原因是 ABI 纪律。Guix 的内部模块在版本之间会变；命令行接口才是有文档的契约。
任何必须与已安装 Guix 精确匹配的东西——解析派生、构建系统、运行 `guix system init`——
都走命令行。记录构造与答案校验使用模块，在那里版本不匹配是构建错误，而不是行为上的静默差异。

## 模块布局

```
gradus/
  answers.scm      答案文件记录、默认值、校验
  config.scm       从 operating-system 声明加载与规划
  fs.scm           文件系统能力表（每个文件系统一行）
  main.scm         可执行入口点
  package-groups.scm
                   读取包组清单
  provenance.scm   留在目标机上的产物
  render.scm       答案 → operating-system
  review.scm       审阅流程：查看、编辑、确认
  selection.scm    选择模型（镜像源、代理、内核参数）
  serialize.scm    答案与设备映射 → 自包含的 config.scm 文本
  storage.scm      分区、格式化、挂载、保留规则
  install.scm      挂载计划、guix system init、守护进程生命周期、日志
  utils.scm        子进程处理、退出码、秘密文件
  tui.scm          ncurses 前端（渲染向导页面模型）
  wizard.scm       页面与字段状态机（字段是纯数据）
  script.scm       命令行入口（--config / --answers / --tui）
tests/             SRFI-64 测试，每个模块一个文件
```

分层契约——哪个模块可以导入哪个模块，以及核心与前端之间的数据契约——
定义在 `docs/architecture.md` 中。模块位于 `(gradus …)` 命名空间。
一个提供给上游的模块移入 `(gnu installer …)` 并遵循那棵树的规则；
本仓库中的模块绝不声称拥有 `(gnu …)` 命名空间。

## 依赖

Guix。命令行的 `guix` 必须是运行它的同一个环境的一部分：安装器执行
`guix system init`、`guix system build`、`guix build`、`guix hash -S recursive`、
`guix keyring`、`guix publish`、`guix pull`。若系统里安装了一个不带这些子命令的
第三方 `guix`，安装会在有日志的地方失败；`conf/live.scm` 的 `%base-packages` 包含官方的
`guix`，因此 live medium 不需要额外步骤。

模块导入 `guix.scm`、`(guix …)`、`(gnu …)`、`(guix packages)`、`(guix gexp)`。
其余依赖由 Guile 运行时与 Guix 命令行提供。

## 编码约定

- 纯函数优先。副作用集中在 `storage.scm`、`install.scm`、`utils.scm` 与前端层。
- 字符串作为值，符号作为选择。文件系统类型是字符串；存储模式、NTP 策略、
  root SSH 策略是符号。不要为常量集合创建新类型——能力表就是数据。
- 状态作为输入流动，绝不隐藏在模块全局中。校验函数返回布尔值或条件，
  调用方决定是中止还是继续。`raise` 用于无法继续的情况。
- 括号是纪律：每个提交都必须通过 `make check-parens`。
- 简短。一个 `define` 做一件事；一个 `unless` 说明一个规则。
- 审查 `cond` 的子句顺序。先写更具体的判断。

## 文档语言

面向人的文档是英文。TUI 中文字符串仅用于用户可见的界面字符串，见 `tui.scm` 中的表。

## 上游贡献

一个模块想成为 Guix 安装器（`gnu/installer/`）的一部分，必须：

1. 对 Guix 自身是正确的——不是只对这个产品；
2. 保留 Guix 已有的模式——页面、配置文件、`answers.scm` 之类的模块；
3. 不复制本仓库中的任何内容；
4. 在上游用 Guix 的许可证（GPL-3.0-or-later）重写。

先用本仓库的验收测试验证想法，然后把模块重写为上游风格的补丁。

## 构建与测试

```sh
# 在本仓库中——每个目标各自锁定它需要的环境：
#   make check   GUILE 行：guix、guile、coreutils
#   make site    guix.scm（python、uv、make）+ uv.lock（mkdocs、Material、mike）
make check
guix shell -m guix.scm -- make site

#### 针对 Guix 检出，用于上游工作
./pre-inst-env guix system --help
```

三把锁，各管一类工作，各放在使用它的地方：测试从 Makefile 的 `GUILE` 行取 guile、
guix 模块集与 coreutils；站点的运行环境——python、uv、make——来自 `guix.scm`，
而站点自身使用的包——mkdocs、Material 主题、mike——来自 `uv.lock`。
`.guix/channels.scm` 钉住这三者据以解析的频道修订，正是它决定构建农场
有没有它们的替代：bordeaux 同一时刻只为 master 的一个修订提供替代，
因此跟随分支会把一次五秒的下载变成一场源码构建。于是 Guix 控制着 uv 用来管理
这些包的 Python，构建的任何部分都不必依赖 PyPI 当天提供什么。最后三个文件只为
文档构建而存在——安装器的任何部分都不依赖它们。

一个值得记录的教训：`guix shell --pure` 会剥离宿主 PATH，因此调用
`mount`、`losetup` 或 `partprobe` 的驱动会以 `execvp: No such file or directory` 失败。
运行安装器时要么不加 `--pure`，要么显式恢复所需的宿主目录。
