# Gradus Web UI

安装器的 Web 面：与驱动 TUI 相同的核心状态机
（`gradus/review.scm`、`gradus/wizard.scm`、`gradus/selection.scm`、
`gradus/fs.scm`），由浏览器渲染。按 `architecture.md` 所述，Web 前端是核心的
客户端——它渲染字段、提交答案、轮询进度——从不持有安装状态。

## 技术栈

刻意**原生**：静态 HTML + CSS + JS，由 Guile web 服务器与 JSON API 一同直接提供。
没有构建链、没有 npm、没有 CI 的 node 步骤——资源直接运行于安装环境（live ISO、离线局域网）。
交互就是 `fetch` + DOM；若某个界面需要更重的状态，可以加入一份内置的 `preact/htm` 文件，
同样无需构建步骤。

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
其他在册风格随时可以按同样方式生成。

离线规则：不使用网络字体。每个令牌文件都指明系统/内置字体栈；其身份依赖授权字体
（Sohne、Aeonik Pro）的风格按各自的替换表回退。

## 浏览器做得更好的地方

`pages.md` 中的页面集合对两个前端是相同的。浏览器只是改变了其中两个页面的*手感*，
而不是它们收集什么：

- **语言与 locale**：原生 `<select>` 的弹出列表能完整显示全部条目——而控制台的
  列表是裁剪的，超出可视区的选项只能盲选。**过滤框**随打字缩小结果集，
  在数千个 locale 里直接打字找到目标是做不到的。
- **存储**：磁盘清单可以按容量排序，分区图按字节比例绘制；
  响应式布局在竖屏平板上不退化成三栏。

进度轮询只读取 TUI 同样消费的 `wizard-state`，因此**两个前端从未对"下一步"有不同的判断**。

## 构建与预览

```sh
make site        # 构建两种语言（见 Makefile；环境由 guix.scm 锁定）
```

本地预览由 `mkdocs build` 提供，或由 Guile 服务器直接提供 `gradus/web/`。
