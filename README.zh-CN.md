<p align="center">
  <img src="docs/images/icon.png" width="72" alt="ArcTeX">
</p>

<h1 align="center">ArcTeX</h1>

<p align="center">
  轻量、快速、功能完备的 macOS LaTeX 编辑器，支持 <strong>PowerPoint 插图实时更新</strong>。
</p>
<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="https://github.com/ssd1051/ArcTeX/releases/latest">下载 Apple 芯片版</a>
</p>

临近截稿时，论文插图往往需要反复调整。哪怕只改动图中的一个标注，也常常要重新导出 PDF、裁切、上传，再检查论文版面。

在 ArcTeX 中，**PowerPoint 幻灯片可以直接用作 LaTeX 插图**。建立关联后，只需在 PowerPoint 中调整标注、配色或布局。ArcTeX 会自动将幻灯片导出为 PDF，沿用原有裁切范围并实时更新论文预览，无需反复手动导出和上传。

![PowerPoint 中的单束光变为彩色光谱，随后添加波长标注。右侧 ArcTeX 论文预览同步显示两次改动。](docs/demos/live-zh.gif)

*演示使用示例幻灯片回放修改过程，右侧为 ArcTeX 实际编译的论文预览。播放时长已压缩。*

<details>
<summary>查看编辑器完整界面</summary>

ArcTeX 在同一个原生 macOS 窗口中呈现项目文件、LaTeX 源码和 PDF 预览。快速编译会复用图片和交叉引用缓存。修改正文时，支持局部排版的段落会先在原页更新，整篇论文同时在后台编译。

![ArcTeX 主窗口，左侧为项目文件和大纲，中间为 LaTeX 源码，右侧为包含三棱镜插图的论文 PDF](docs/images/workspace-zh.png)

*左侧大纲用于定位章节，中间编辑区显示 LaTeX 源码，右侧实时预览 PDF。通过第 25 行旁的「编辑 ▾」菜单可打开关联的幻灯片或调整裁切范围。*

</details>

## 安装与运行

ArcTeX 支持 **macOS 14 及以上版本**，使用 **Tectonic** 编译 LaTeX。本地编辑和编译无需登录账号。

通过 Homebrew 安装 Tectonic。

```sh
brew install tectonic
```

### Apple 芯片版

从[发布页](https://github.com/ssd1051/ArcTeX/releases/latest)下载 Mac arm64 压缩包，解压后将 `ArcTeX.app` 移至「应用程序」。发布版采用本地临时签名，未经过 Apple 公证。如果 macOS 阻止应用启动，可按下方步骤从源码构建。

### 从源码构建

如尚未安装 Xcode 命令行工具，先运行 `xcode-select --install`，安装完成后执行以下命令。

```sh
git clone https://github.com/ssd1051/ArcTeX.git
cd ArcTeX
./build.sh
open Build/ArcTeX.app
```

首次启动时，ArcTeX 会打开示例论文 *The Geometry of Light* 的可编辑副本。首次编译需要联网下载宏包，可能耗时数分钟。按 **⌘N** 新建项目，或按 **⌘O** 打开本地项目文件夹或 `.tex` 文件。TeX 可以读取本地文件，打开来源不明的项目时，建议先选择「仅编辑」检查源码。

## PowerPoint 插图实时更新

先在 Mac 版 Microsoft PowerPoint 中保存演示文稿。macOS 请求授权时，允许 ArcTeX 控制 PowerPoint。

### 拖入演示文稿并插入图片

将 `.pptx` 文件拖到 `figure` 环境中的空行。选择幻灯片，调整裁切范围，再点击「确定」。ArcTeX 会将单页 PDF 保存到 `figures/` 目录，在拖入位置插入 `\includegraphics` 命令，并建立与原幻灯片的关联。

![将 Optics.pptx 拖到第 14 行，选择第 2 页并确认裁切。源码和论文预览中随即出现新插图。](docs/demos/drop-zh.gif)

<details>
<summary>动图 · 直接插入 PowerPoint 当前页</summary>

将光标移到插入位置，点击「插入幻灯片」（⇧⌘P）。若同时打开了多份演示文稿，选择目标文稿。

![通过工具栏插入 PowerPoint 当前页，确认裁切后，透镜光路图出现在论文中。](docs/demos/current-zh.gif)

</details>

<details>
<summary>动图 · 替换插图，保留图注和标签</summary>

将演示文稿拖到已有的 `\includegraphics` 命令上。选择新图后，原有宽度、图注和标签都会保留。

![用透镜光路图替换波长曲线，保留原命令参数、图注和标签。](docs/demos/replace-zh.gif)

</details>

<details>
<summary>静态图示 · 选页与裁切控件</summary>

| 1. 选择幻灯片 | 2. 设置裁切范围 |
| --- | --- |
| ![幻灯片选择窗口，第二页三棱镜示意图已选中](docs/images/slides-zh.png) | ![裁切框保留三棱镜示意图，排除幻灯片标题](docs/images/crop-zh.png) |
| 将演示文稿拖到源码空行，双击缩略图或按回车。如果 PowerPoint 已显示目标页，可直接选择「插入幻灯片」。 | 拖动边缘或角点调整裁切范围。「自动贴边」去除白边，「整页」恢复完整画面。选择「确定」插入图片。 |

</details>

### 关联文稿中已有的插图

将光标放到目标插图的 `\includegraphics` 命令中。点击「链接 PPT」，选择已打开演示文稿的当前页，再确认裁切。关联完成后，行号旁会出现「编辑 ▾」菜单。

![将已有的 setup.pdf 关联到 Optics.pptx 第 2 页，确认后在底栏查看新链接。](docs/demos/link-zh.gif)

### 更新已关联的插图

在源码行号旁选择「编辑 ▾ → 在 PowerPoint 中编辑」。保持演示文稿打开并启用「实时编译」。默认的「实时同步」模式会跟踪 PowerPoint 中的修改。修改图中的标注、配色或布局后，ArcTeX 会沿用已保存的裁切范围。仅当可见区域发生变化时，论文预览才会刷新。如需更改可见区域，选择「调整裁切范围…」。

<details>
<summary>动图 · 重新调整已插入图片的裁切范围</summary>

选择「编辑 ▾ → 调整裁切范围…」，拖动角点后点击「保存裁切」。插图会更新，源码中的图片引用保持不变。

![依次拖动两个角点去掉图形四周的留白，保存后查看论文中的裁切结果。](docs/demos/crop-zh.gif)

</details>

<details>
<summary>动图 · 暂停和恢复单张插图的同步</summary>

打开底栏的「PPT 链接」，点击目标插图旁的暂停按钮。论文暂时保留原图，恢复同步后再载入最新修改。

![暂停时论文仍显示原光谱图，恢复同步后显示新增的波长标注。](docs/demos/pause-zh.gif)

</details>

### 选择插图更新时机

从状态栏打开「PPT 链接」，或在菜单栏选择「文稿 → PPT 同步方式」。ArcTeX 会记住上次选择的模式。

| 模式 | 插图更新时机 |
| --- | --- |
| **实时同步** | 在 PowerPoint 中修改时更新。连续修改会合并处理，PowerPoint 可能短暂显示 PDF 导出窗口。 |
| **保存同步** | PowerPoint 完成保存后更新，包括其自身的自动保存。此模式会暂停 ArcTeX 对演示文稿的主动保存。 |
| **安静同步** | 保持演示文稿打开，切回 ArcTeX 时一次更新多处改动。 |
| **手动同步** | 点击「立即刷新」时更新。演示文稿的自动保存由单独的开关控制。 |

<img src="docs/images/links-zh.png" width="420" alt="PowerPoint 链接面板中的实时同步、保存同步、安静同步与手动同步">

关联的演示文稿默认开启自动保存，退出「保存同步」模式后会恢复原有设置。**保存范围涵盖整份文稿，包括其他幻灯片的改动**。如需手动保存，在底部状态栏打开「PPT 链接」，关闭「自动保存已链接的 PowerPoint 文稿」。

链接记录保存在本机。断开链接后，最近一次生成的插图 PDF 会保留在项目中。合作者取得 LaTeX 源码和插图 PDF 即可编译论文，无需原始演示文稿。

## 预览插图与重命名

在「项目文件」中单击 PDF 或图片，即可在右侧查看原图，同时继续在左侧编辑正文或图注。点击「论文」可返回原来的论文页码和缩放比例。支持多页 PDF、PNG、JPEG、静态 SVG，以及带有可读取的内嵌预览的 EPS 文件。

![文件栏和 LaTeX 源码都已更新为 dispersion.pdf，右侧显示与 PowerPoint 关联的三棱镜插图](docs/images/file-preview-zh.png)

### 重命名 PDF 并更新引用

将指针移到 PDF 上，点击铅笔图标或右键选择「重命名…」。输入新名称，例如 `dispersion.pdf`，按回车确认。ArcTeX 会更新项目中 `.tex` 和 `.ltx` 文件里能够明确匹配的直接引用，并保留 PowerPoint 关联、裁切范围和同步状态。由宏动态生成或存在歧义的路径仍需手动核对。

**改名仅从文件栏向源码同步。** 在 `\includegraphics` 中更改路径只会修改源码，磁盘文件名和原有 PowerPoint 关联保持不变。如需恢复原名，请在文件栏再次重命名。编辑器的撤销命令只适用于文本修改。

右键单击文件或文件夹，可以选择「复制相对路径」或「复制绝对路径」。与合作者共享论文时，建议使用 `figures/dispersion.pdf` 这样的项目相对路径。绝对路径包含文件在当前 Mac 上的具体位置。

### 独立缩放编辑区和预览区

按住 **⌘**，在目标区域使用鼠标滚轮或触控板双指滚动。在编辑区调整字号，在 PDF 或图片预览区调整画面比例。键盘快捷键作用于最近操作的区域。

## 快速编译与实时 PDF 预览

启用「实时编译」后，ArcTeX 在输入短暂停顿时启动编译，并复用图片和交叉引用缓存，减少重复排版。对于支持局部排版的修改，编辑器会先在原页显示修改后的段落。后台编译完成后，分页、浮动插图位置和引用编号以整篇排版结果为准。

- 双击源码或 PDF 中的文字，可在两侧定位对应段落。
- 交稿前按 **⇧⌘回车** 执行完整编译。若编译失败，预览区会保留上次成功的 PDF。编译诊断面板会自动打开。
- 按 **⇧⌘E** 导出最近一次编译成功的 PDF。ArcTeX 也会在主文件旁自动保存预览。如果同目录已有无关的 `main.pdf`，应用会使用其他文件名，例如 `main-ArcTeX.pdf`。

### 编译诊断与修复

按 **⇧⌘D** 可查看错误、警告、编译日志和最近 10 次失败记录。点击文件名和行号即可跳转到高亮的源码行。对于常见错误，可通过「预览修复」核对本地生成的修改建议。

<img src="docs/images/diagnostics-zh.png" width="590" alt="编译诊断指出 sections/optics.tex 的插图环境不匹配，并提供预览修复入口">

示例中，第 4 行以 `\begin{figure}` 开始，第 9 行却以 `\end{figure*}` 结束。核对建议后，可确认将其改为 `\end{figure}`。应用修改前，ArcTeX 会检查源码是否仍与报错时一致。

## 可选集成

### Overleaf 双向同步

按 **⇧⌘O** 打开「文件 → Overleaf 双向同步…」。PowerPoint 插图会自动更新到本地项目。与 Overleaf 交换文件时，由作者核对并确认传输方向。

| Git 双向同步 | ZIP 导入与导出 |
| --- | --- |
| ![Overleaf 连接面板，包含项目网址和 Git 令牌输入框](docs/images/overleaf-zh.png) | ![导出源码 ZIP 前核对主文件、样式文件和插图 PDF](docs/images/sync-zh.png) |
| 对于已开通 Git 访问权限的项目，填写 Overleaf 项目网址和 Git 令牌，选择「连接并比较」。令牌仅用于本次会话。 | 「导入 ZIP」可对比本地项目与下载的源码。「导出源码 ZIP」生成可手动上传的压缩包。两种方式均无需 Git 权限。 |

选择文件名可对照两个版本。在 Git 模式下，逐项选择「上传」「下载」或「跳过」，再选择「确认更改…」。存在冲突的文件默认跳过。ArcTeX 会在覆盖本地文件前创建备份。同步时排除主文稿的预览 PDF，插图 PDF 可随源码一同上传。

### AI 辅助编辑

选择「ArcTeX → AI 设置…」（**⌘,**），配置 Codex CLI、Claude Code 或 Gemini CLI。可通过「浏览…」选择可执行文件，也可点击「自动查找并测试」。「测试连接」只发送固定的测试消息，不包含论文正文，服务商可能计费。

对于支持的安装方式，ArcTeX 可通过 Codex CLI 只读使用本机已有的登录。若需单独登录，关闭「优先沿用本机 Codex 登录」后选择「登录 Codex」。命令行工具路径和模型名称保存在本机，手动填写的 API 密钥仅在本次会话中使用。

<details>
<summary>查看 AI 连接设置</summary>

<img src="docs/images/ai-settings-zh.png" width="640" alt="AI 设置中的服务、命令行工具、模型、临时密钥和自动诊断开关">

</details>

1. 选中段落，按 **⌘K** 打开 AI 编辑面板。未选择文字时，采纳的内容将插入光标所在位置。
2. 选择服务，输入编辑要求并按回车。
3. 核对生成的 LaTeX 内容。选择「应用建议」修改源码，或选择「放弃」保留原文。已应用的修改可按 **⌘Z** 撤销。

<img src="docs/images/assistant-zh.png" width="620" alt="AI 编辑面板展示合并英文句子的示例建议，以及放弃和应用建议按钮">

ArcTeX 将编辑指令和选区内容传递给所选命令行工具。服务商可能在云端处理这些内容，并使用相应账号的额度。

### 核对 AI 诊断的发送范围

使用 AI 分析报错前，可在错误卡片中展开「查看 AI 分析范围」，核对项目相对路径和源码片段。请求可能包含错误信息、行号、出错行、前后各最多三行源码、所在环境的起始行，以及最多 14 条相关路径。图片和参考文献文件只提供路径，不附带文件内容。

<img src="docs/images/context-zh.png" width="512" alt="分析范围预览列出主文件、出错文件、相关插图及上下文行">

「本项目自动 AI 诊断」默认关闭。开启后，ArcTeX 可将第一条符合条件的报错自动发送到所选服务。如需每次发送前核对内容，请保持关闭。程序会过滤常见密钥和本机路径，源码片段仍可能包含保密内容。所有修复建议都需确认后才会写入文稿。

## 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 新建项目 / 打开项目 | ⌘N / ⌘O |
| 显示或隐藏文件栏 / PDF 预览栏 | ⌘1 / ⌘2 |
| 查找和替换 | ⌘F |
| 放大或缩小当前区域 | ⌘+ / ⌘− |
| 恢复编辑区默认字号或让预览适合宽度 | ⌘0 |
| 插入 PowerPoint 当前页 | ⇧⌘P |
| 从磁盘插入图片或演示文稿 | ⇧⌘I |
| 打开 AI 编辑面板 | ⌘K |
| 打开 AI 设置 | ⌘, |
| 查看编译诊断与历史 | ⇧⌘D |
| 打开 Overleaf 同步面板 | ⇧⌘O |
| 立即编译 / 完整编译 | ⌘回车 / ⇧⌘回车 |
| 导出 PDF | ⇧⌘E |

<details>
<summary>本地存储与故障排查</summary>

- ArcTeX 在项目文件夹内自动保存源码。偏好设置、幻灯片链接、同步备份和示例副本保存在 `~/Library/Application Support/ArcTeX/`。应用和 Tectonic 的缓存位于 `~/Library/Caches/` 下。
- 项目可以存放在本机内置盘或外置盘。请直接选择实际文件夹，项目路径中不能包含符号链接。
- 如果编译长时间未完成，检查网络连接并运行 `tectonic --version`。ArcTeX 会在 Homebrew、`~/.cargo/bin` 和 `~/.local/bin` 中查找编译器。编译日志会显示缺失的宏包。
- 若无法读取幻灯片，检查「系统设置 → 隐私与安全性 → 自动化」。静态 PDF、PNG 和 JPEG 可直接插入。选择「文稿 → 从 PDF 选页…」可单独提取一页 PDF。

</details>

<details>
<summary>测试与打包</summary>

在 macOS 桌面会话中，从源码目录运行 `./test.sh`。脚本会准备独立的 TeX 缓存，测试原生界面、本地 Git 和 ZIP 文件传输，并检查行覆盖率是否达到 80%。AI 回复与 PowerPoint 交互使用测试数据。可选的示例渲染检查 `Tests/Sample.sh` 还需要 Poppler。

在已有提交的 Git 工作副本中运行 `Tools/package.sh`，即可从 `HEAD` 构建 Mac 应用包和源码包。输出目录为 `Release/`。

</details>
