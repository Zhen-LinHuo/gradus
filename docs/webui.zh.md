# Gradus Web UI

安装器的 Web 面：与驱动 TUI 相同的核心状态机
（`gradus/review.scm`、`gradus/wizard.scm`、`gradus/selection.scm`、
`gradus/fs.scm`），由浏览器渲染。按 `architecture.md` 所述，Web 前端是核心的
客户端——它渲染字段、提交答案、轮询进度——从不持有安装状态。

## 技术栈

刻意**原生**：静态 HTML + CSS + JS，由 Guile web 服务器与 XML API 一同直接提供。
没有构建链、没有 npm、没有 CI 的 node 步骤——资源直接运行于安装环境（live ISO、
离线局域网）。交互就是 `fetch` + DOM；若某个界面需要更重的状态，可以加入一份
内置的 `preact/htm` 文件，同样无需构建步骤。

```
gradus/web/
  index.html      单页外壳：步骤导航 + 视图容器
  frame.css       布局骨架（顶部步骤条、表单列、底部动作区）
  tokens/*.css    每个在册风格一份（自定义属性，亮色 + 暗色）
  app.js          核心 API 客户端 + 字段渲染器 + 进度轮询器
```

## 主题

令牌遵循在册词汇表约定：每种风格是一个 `tokens/＜style＞.css` 的自定义属性
（`--color-*`、`--font-*`、`--space-*`、`--radius-*`），亮色作用域在 `:root`，
暗色在 `[data-theme="dark"]`。框架只读取自定义属性，因此换风格 = 换一张样式表。
暗色模式跟随 `prefers-color-scheme`，并通过 `data-theme` 提供手动覆盖。

当前提供的令牌文件：**apple**、**expo**、**dell-1996**、**opencode**。
外壳默认加载 **opencode** —— 这块屏幕大多由标识符而非散文构成，因此它的等宽
只用在值上、正文仍保持无衬线 —— 其余三套在切换器上一键可达。其他在册风格
随时可以按同样方式生成。

离线规则：不使用网络字体。每个令牌文件都指明系统/内置字体栈；其身份依赖授权字体
（Sohne、Aeonik Pro）的风格按各自的替换表回退。

### 署名

风格词汇——存在哪些风格、它们叫什么——沿用 `VoltAgent/awesome-design-md`
（MIT）中的 DESIGN.md 合集，apple、expo、dell-1996、opencode 均列于其中；
DESIGN.md 格式本身是 Google 的规范（`google-labs-code/design.md`，
Apache-2.0）。两者都与本仓库的 AGPL-3.0-or-later 兼容。

令牌文件是为本项目撰写的：没有从那些文档中复制任何调色板、组件样式或规则。
这些名字描述的是它们所模仿的观感，不暗示与背后公司存在任何关联；也不打包
任何字体——每个字体栈都指明系统字体加回退。

从外部引入一种风格时适用两条规则。其许可必须是 MIT、Apache-2.0 或 CC-BY；
任何非商业或禁止演绎的许可（CC-BY-NC、CC-BY-ND、SSPL）一律拒绝，因为
AGPL-3.0 承载不了它们。并且它的来源必须在此具名，使读者能分清哪些是我们的、
哪些不是。提供给 Guix 上游的任何内容都不出自 `tokens/`：那些补丁是 GPL-3.0，
且是为那棵树写的（见 `implementation.md`）。

## 布局

步骤列表放在**左侧栏**，而不是横向铺在顶部：竖排能容纳向导未来的任意步骤数
而不需要换行成第二行，同时整条路径一眼看全——YaST 与 Agama 出于同一理由
采用这个形状。风格选择与深浅色切换是**侧栏底部的两个控件**——一个风格下拉，
一个三态按钮（跟随系统/浅色/深色）——不干扰步骤列表，且随路径滚动时始终可见。
页面内容在侧栏让出的空间里居中。

## 浏览器做得更好的地方

`pages.md` 中的页面集合对两个前端是相同的。浏览器只是改变了其中两个页面的*手感*，
而不是它们收集什么：

- **每个列表都完整可见且可过滤。** 语言、时区、键盘、包组与磁盘列表渲染为原生
  可滚动控件并带过滤框。没有任何内容被藏在操作者够不到的折叠之下，也没有任何
  选项需要盲选。核心始终返回完整的选项列表；前端只决定一次在屏幕上显示多少。
- **存储以表格编辑，而不是表单。** `storage.mounts` 中的每块盘是一行：设备、同意、
  挂载点、文件系统、尺寸、挂载选项。挂载点一列提供四个**预设**（`/`、`/home`、
  `/data`、`/gnu`）加上任何绝对路径，且 `/gnu` 那一行内嵌 `pages.md` 中的说明——
  那里放着什么，以及那块盘丢失会发生什么。加一块盘就是加一行；删一块盘就是删一行。

两者都是对 schema 已接受的答案所做的渲染选择，因此 TUI 与 `--answers`
无需等待浏览器就能获得同样的能力。

## API

核心通过同一台状态机暴露一个 XML API。前端读取向导状态、提交字段值、轮询进度；
核心在每次状态转移时校验，因此一个无效答案会被拒绝，所用的类型化条件与 CLI 报告的
完全相同。

选择 XML 作线格式，是因为 Guile 自己当不了线格式：核心的数据是 S 表达式，而浏览器
没有读取 S 表达式的读取器。XML 是 S 表达式最接近的可移植形态——两者都是由具名节点
构成、没有固定元数的树——所以 `sxml->xml` 与 `xml->sxml` 把同一结构原样搬过去，途中
不发明任何东西：不改键名，也不必在"列表"与"对象"之间做区分。浏览器回传的是按字段
顺序排列的值，正是 `page-apply` 要接收的形状。

| 方法 | 路径 | 用途 |
|:--|:--|:--|
| POST | `/api/pair` | 用配对码换取会话 cookie——LAN 监听器上其他端点都要求它；它是唯一开放的路由 |
| GET | `/api/wizard` | 当前步骤、其字段、字段值与选项列表 |
| POST | `/api/wizard/next` | 前进一个步骤；执行该步骤的校验 |
| POST | `/api/wizard/back` | 后退一个步骤 |
| POST | `/api/wizard/jump` | 按索引跳到某步骤；中间若有页面必须先答，则拒绝 |
| POST | `/api/wizard/values` | 设置当前步骤的字段值 |
| POST | `/api/install/begin` | 第一次确认（擦除同意） |
| GET | `/api/review` | 渲染出的声明及其背后的 answers |
| POST | `/api/install/run` | 第二次确认；启动安装 |
| GET | `/api/progress` | 阶段、日志尾部、退出状态 |

该 API 是状态机的传输层，而不是状态机的第二份实现：每一次变更都经过 TUI 所调用的
同一套校验，而安装本身就是同一次 `guix system init`。

### 消息形状

每个响应一个元素。属性说明"这是什么"，子元素说明"它说什么"。

```xml
<!-- GET /api/wizard -->
<wizard step="locale" index="1" language="1" can-back="yes" can-next="yes">
  <title>Localisation</title>
  <intro></intro>
  <steps>
    <step name="language" index="0" title="Interface language" current="no"/>
    <step name="locale" index="1" title="Localisation" current="yes"/>
    <!-- 每步一个，按向导顺序 -->
  </steps>
  <fields>
    <field label="Keyboard layout" kind="menu" value="us">
      <option>us</option>
      <option>gb</option>
      <!-- 完整列表，绝不只给样例 -->
    </field>
    <field label="NTP servers" kind="text" value="0.pool.ntp.org"></field>
  </fields>
</wizard>
```

| 消息 | 形状 |
|:--|:--|
| `POST /api/wizard/values` | `<values><value>…</value></values>`——每个字段一个，按字段顺序 |
| `POST /api/wizard/jump` | `<jump><index>3</index></jump>` |
| `POST /api/pair` | `<pair><code>…</code></pair>` |
| 无需多言的成功 | `<status ok="yes"/>` |
| 任何拒绝 | `<error code="400"><message>…</message><detail>…</detail></error>` |
| `GET /api/review` | `<review prepared="no">…<summary><row><key>…</key><value>…</value></row>…</summary></review>` |
| `GET /api/progress` | `<progress stage="idle"><log>…</log></progress>` |

`kind` 只能是 `text`、`secret`、`menu`、`check`、`multi`、`table`、`action`
与 `note`——即 `pages.md` 定义的那套词汇，也就是全部。值按字段顺序
传递，因为那正是 `page-fields` 产出它们的顺序、也是 `page-apply` 接收它们的顺序
—— 与控制台读取的顺序相同。

声明了实体（`<!DOCTYPE`）的请求体会在解析器看到之前被拒绝：Guile 的解析器会解析
外部实体，而一个请求绝不应该指定本机上的文件。

### 表格、分组与汇总块（线格式）

一个 `table` 控件携带它的列、它的行，以及本页允许的行操作。行以 `<row>` 传递，
单元格按列顺序以 `<cell>` 传递，菜单列与字段一样用 `<option>` 列出选项：

```xml
<field label="替代服务" kind="table">
  <column name="Name" kind="text"/>
  <column name="URL" kind="text"/>
  <column name="Kind" kind="menu">
    <option>official</option><option>mirror</option><option>builder</option>
  </column>
  <actions><action>add</action><action>edit</action>
           <action>remove</action><action>up</action><action>down</action></actions>
  <detail>
    <column name="Key" kind="text"/>
    <column name="Test result" kind="text"/>
  </detail>
  <row><cell>sjtu</cell><cell>https://mirror.sjtu.edu.cn/guix</cell>
       <cell>mirror</cell><cell></cell><cell></cell></row>
</field>
```

`<detail>` 是**行页**收集的列：表格只显示摘要列，`edit` 打开该行的页面。
没有 `<detail>` 的表格把所有内容都放在摘要列里。只读汇总表就是**没有 `<actions>`**
的同一个元素——前端渲染行，不画按钮。

**分组**是只有标题的控件，它开启一段控件；页面结束时关闭该段。它像任何无值控件
一样在值列表里贡献一个空值，因此真实值的位置不会移动：

```xml
<field label="System disk" kind="section" value=""/>
```

**「安装设置」屏**是一页，其控件是 `summary`。每个 summary 指名它所代表的页面，
所以「更改」是一次跳转，而不是另一种调用：

```xml
<wizard step="settings" index="1" …>
  <fields>
    <field kind="summary" label="本地化" page="locale">
      <row key="语言"><value>English</value></row>
      <row key="键盘"><value>us</value></row>
    </field>
    <field kind="summary" label="存储" page="storage" read_only="no">
      <row key="磁盘"><value>/dev/vda（24 GiB）</value></row>
    </field>
    <field kind="summary" label="live 环境" page="" read_only="yes">
      <row key="固件"><value>BIOS</value></row>
    </field>
    <field kind="action" label="查看声明" value=""/>
    <field kind="action" label="安装" value=""/>
  </fields>
</wizard>
```

summary **不携带任何值**：它的行是其它页面拥有的答案的渲染，把它们回传，等于给同一个
设置安排第二个写者（`pages.md` 规则 4）。`page` 属性是「更改」要打开的页面；
为空表示该块不可打开，`read_only="yes"` 对否则会提供该动作的前端明说这一点。

「安装设置」屏**没有「下一步」**：跳到 `install` 是唯一的前进方式，用
`POST /api/wizard/jump` 指向安装步骤来完成。

### 从设置到安装

「安装设置」屏上按「安装」即调用 `POST /api/install/begin`
（`contract.md` 的擦除同意）：声明被准备好，审查变为 `prepared="yes"`，
随后进入 Install 屏。Install 屏提供**开始**，调用 `POST /api/install/run`，
并持续读取 `GET /api/progress`，直到日志显示安装完成。

从设置屏跳到任一子页**不需要回答任何东西**；返回时回到设置屏。
跳到 Install 而声明尚未准备好，会被 `409` 拒绝并给出原因。

## 可达性

服务器绑定到 live 环境的地址，使同一网络上的第二台机器能够驱动安装——
控制台 TUI 通过串口服务的无头场景，改由 HTTP 提供。地址与自签名证书的指纹
打印在被安装机器的控制台上，因为一张无人能核验的证书，等于邀请别人把 root
口令敲进错误的页面。

监听地址是一个**参数**而非常量：只有本机要访问时用 `127.0.0.1`；live 介质上用
`0.0.0.0`——介质自己没有浏览器，页面要从网络上另一台机器读取，绑 loopback 就没有
可连之处。

## 两种机器

Web 前端是一条路径，不是唯一路径，且绝不可假设控制台存在。

- **机器有某种输出，而操作者在别处。** 屏幕、串口、服务处理器的控制台——
  存在某个可读之处，会话的信任锚就取自它。这是 Web 前端唯一会驱动安装的情形。
- **机器完全没有输出** —— 没有视频口也没有串口的 NAS 或软路由。安装是
  **无人值守**的：答案在另一台机器上准备好，随介质携带或在启动时取回，
  浏览器不驱动任何东西。这正是 `contract.md` 中的 `--answers`，
  它不需要配对、不需要指纹、也不需要控制台。

交互路径无法建立其信任锚时，答案是走无人值守路径，而不是放松检查。
控制台从不被假设；唯一被假设的是：谁要交互式驱动，谁就得拿出会话建立时所用的凭据。

## 鉴权

loopback 监听器什么都不问。本机上的浏览器没有可被攻击的网络路径，而本地安装正是
这种情形。

LAN 监听器要求证明操作者能读到这台机器的输出。证明就是**配对码**，与其他输出印在
同一处：

```text
Web UI:              https://192.168.1.5:8443/
pairing code:        K7M2QDXZ
certificate SHA-256: a65fdc99d251d045ee97a079261080f675e67ce9e85456bd84c256ffde52fde1
```

配对码在服务器启动时生成，在 `POST /api/pair` 处一次性换取会话 cookie，此后每个
LAN 请求都必须携带它；没有它，API 回 `401`，什么都不渲染。

它精确买到的是：网络上的其他人无法驱动这次安装。它买不到的是：它不能证明这台机器
是它自称的那台——那是指纹的职责，而两者都来自只有身处这台机器的人才能读到的输出。
两者互不替代。

## TLS

LAN 监听器是 HTTPS，因为配对码以及随后的口令本会沿同一条明文线路传输。

- 服务器启动时由 `certtool` 生成自签名证书与私钥，放在一个全新的临时目录里，
  控制台打印证书的 SHA-256。操作者拿它与浏览器拒绝信任的那个比对——同一种形状，
  肉眼可比。
- loopback 监听器保持纯 HTTP。没有任何东西离开本机，而本地安装不该为一条不可能
  被监听的连接弹出证书警告。
- 两个监听器在同一进程中并行。若 LAN 那个起不来——没有 gnutls、没有 certtool、
  端口被占——它会说明原因，而 loopback 继续服务：一种传输不可用，不许把安装器
  一起拖下水。

`gradus/tls.scm` 是唯一触碰 gnutls 的模块，且按需加载，因此那些从不在 LAN 上
监听的模式永远不需要它。

## live 介质

Web 前端从介质上运行，所以介质要带上它——离线局域网的全部所需都来自这个镜像：
没有 CDN、没有 npm、没有 registry。

- `gradus/web/` —— 外壳、四个 token 文件、`app.js`。服务器从磁盘提供它们，
  不从任何别处取。
- `GRADUS_WEB_ROOT` —— 这些文件的位置，为 live 系统设置好，免得安装器去猜。
  既不在检出目录里、又没有这个变量时，交互模式回退到控制台（见上节）：不在场的
  资源无法凭空变出来。
- `gnutls` —— Scheme 绑定与 `certtool`（证书由它生成）。只有 LAN 监听器需要它：
  控制台前端与 loopback 都不需要；缺失时安装器会说明，并继续在 loopback 地址上
  服务，而不是拒绝启动。

## 用哪个前端

交互式安装——契约 §2 中不带任何选项的 `gradus`——先试 Web 前端：它更友好，
openSUSE 的安装器也做了同样的选择。控制台是**回退**，而不是一个模式：当 Web 服务器
起不来（缺资源、端口被占），安装器仍以 TUI 出现。恰好哪种界面可用，绝不能决定这台
机器能不能被安装。

`--tui` 直接要求控制台；校验模式（`--dry-run`）也留在那里：Web 服务器没有
dry-run 的概念，把它送过去会真的开始安装。

无人值守安装两者都不经过——见上一节。

## 非目标

- 不引入构建工具、框架运行时或远程注册表资源。
- 浏览器端除当前步骤索引外不持有状态——刷新后从核心恢复。
- 暗色模式切换除 `localStorage` 外不持久化（纯外观）。
