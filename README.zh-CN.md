<p align="center">
  <img src="docs/images/icon.png" width="72" alt="ArcTeX">
</p>

<h1 align="center">ArcTeX</h1>

<p align="center">
  一款原生 macOS LaTeX 编辑器，支持实时 PDF 预览和 PowerPoint 插图联动。
</p>
<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="https://github.com/ssd1051/ArcTeX/releases/latest">下载 Apple 芯片版</a>
</p>

改完论文，发现图里还有一个标注写错了。用 ArcTeX 打开对应的 PowerPoint 幻灯片，改好标注，论文里的图就会跟着更新。你可以继续在本地文件夹里写 LaTeX，插图也不必来回导出。

![ArcTeX 主窗口，左侧是项目文件和大纲，中间是 LaTeX 源码，右侧是带三棱镜插图的论文 PDF](docs/images/workspace-zh.png)

试着在上图里找三个入口。左下角的 **Refraction** 能跳到对应章节，第 25 行旁的 **编辑 ▾** 能回到原始幻灯片。双击右侧 PDF 里的文字，可以找到对应源码，双击源码也能跳回 PDF。

## 先看见第一份 PDF

需要 **macOS 14 或更新版本** 和 **Tectonic**。如果你使用 Homebrew，在终端运行 `brew install tectonic` 即可安装编译器。只写论文和看预览，无需安装 PowerPoint，也无需登录 AI 或 Overleaf。

- **使用 Apple 芯片的 Mac** 可以从 [发布页](https://github.com/ssd1051/ArcTeX/releases/latest) 下载 Mac arm64 压缩包。解压后把 `ArcTeX.app` 移到「应用程序」。这个版本采用本地临时签名，未经过 Apple 公证。如果 macOS 阻止打开，可以按下面的步骤在本机编译。
- **从源码构建** 需要 Xcode 命令行工具。如果还没安装，先运行 `xcode-select --install`。构建脚本使用本机的 Swift 编译器、系统框架和 libarchive。

```sh
git clone https://github.com/ssd1051/ArcTeX.git
cd ArcTeX
./build.sh
open Build/ArcTeX.app
```

**先切换中文。** 首次启动默认显示英文。在菜单栏选择 **ArcTeX → Language → 简体中文**，也可以点击右下角的地球图标。下次启动会记住你的选择。切换时，正文、选区和撤销历史都会保留。

1. 打开 ArcTeX，它会为你复制一份可以直接改的示例文章 *The Geometry of Light*。首次编译需要联网下载宏包，可能要等几分钟。
2. 在 `main.tex` 中，把标题 `Refraction` 改成 `How light bends`。停笔片刻，看看右侧的小标题是否跟着变了。底栏的「实时编译」可以控制自动更新。
3. 按 **⌘O** 打开自己的项目文件夹或 `.tex` 文件。TeX 能读取本地文件，拿到陌生项目时可以先选「仅编辑」，检查后再编译。按 **⌘N** 可以新建论文。

## 把幻灯片变成论文插图

先在 Mac 版 Microsoft PowerPoint 中保存演示文稿。macOS 询问时，允许 ArcTeX 控制 PowerPoint。如果没有 PowerPoint，也可以直接插入 PDF、PNG 或 JPEG。

| 第一步，选中要用的那一页 | 第二步，只留下论文需要的部分 |
| --- | --- |
| ![选页窗口中已选中第二页三棱镜示意图](docs/images/slides-zh.png) | ![拖动裁切框，保留三棱镜图形并去掉幻灯片标题](docs/images/crop-zh.png) |
| 把 PPT 拖到源码空行，双击缩略图或按回车。如果 PowerPoint 正好停在目标页，直接点「插入幻灯片」。 | 拖动控制点，把标题留在框外。「自动贴边」可以去除白边，「整页」能恢复完整画面。点「确定」插入。 |

ArcTeX 把这张图存成单页 PDF，放进项目的 `figures/` 文件夹，并插入 `\includegraphics` 命令。想换掉已有的图，可以直接拖到那条命令上，原来的宽度、图注和标签都会保留。

**后来发现图里还要改一个字？** 在行号旁选择「编辑 ▾ → 在 PowerPoint 中编辑」。保持演示文稿打开，改动进入裁切框的可见区域后，右侧预览就会更新。如果只想改取图范围，选择「调整裁切范围…」。

<img src="docs/images/links-zh.png" width="420" alt="PowerPoint 链接面板，可立即刷新、编辑、暂停、断开链接或关闭自动保存">

**关联文稿默认开启自动保存，保存范围是整份 PPT，包括其他页面的改动。** 想自己控制保存时机，可以在底栏打开「PPT 链接」，关闭「自动保存已链接的 PowerPoint 文稿」。断开链接后，最近一次生成的 PDF 会留在项目里。链接记录保存在本机，合作者拿到源码和插图 PDF 就能编译。

## 让 AI 提出修改，自己决定是否采用

在本机安装并登录一种支持的命令行工具即可。ArcTeX 会在 Homebrew 和常用的用户安装目录里查找 `codex`（Codex CLI）、`claude`（Claude Code）或 `gemini`（Gemini CLI）。

1. 选中一段话，按 **⌘K**。如果没有选中文字，生成的内容会插到光标处。
2. 选择服务，输入要求，按回车。ArcTeX 会把你的指令和选区交给对应的命令行工具。服务商可能在云端处理这些内容，并使用你账号的额度。
3. 对照原文看建议。点「应用建议」才会改动源码，点「放弃」就保留原文。采用之后仍可按 **⌘Z** 撤销。

<img src="docs/images/assistant-zh.png" width="620" alt="AI 编辑面板中展示了一条合并英文句子的示例建议，底部可选择放弃或应用">

*上图使用预设的示例回复。体验编辑器和编译示例论文都不需要 AI 账号。*

## 和使用 Overleaf 的合作者交换文件

按 **⇧⌘O** 打开「文件 → Overleaf 双向同步…」。根据项目权限和协作方式选择入口。

| 连接项目 | 核对要分享的文件 |
| --- | --- |
| ![Overleaf 同步面板，包含 Git 双向同步、导入 ZIP 和导出源码 ZIP](docs/images/overleaf-zh.png) | ![导出源码 ZIP 前检查主文件、样式文件和插图 PDF](docs/images/sync-zh.png) |
| 项目有 Git 权限时，选择「Git 双向同步」，填入项目网址和 Git 令牌，再点「连接并比较」。令牌只用于本次连接。 | 「导入 ZIP」能比较下载的源码。「导出源码 ZIP」会在本地生成压缩包，由你上传。两种方式都不需要 Git 权限。 |

点文件名可以对照两边的内容。两端都改过的文件默认跳过，确认前请逐项检查传输方向。覆盖本地文件前，ArcTeX 会先备份。同步时会排除主文稿的预览 PDF，插图 PDF 仍可选中。

## 定稿与导出

| 想做什么 | 快捷键 |
| --- | --- |
| 收起或展开文件栏、PDF 预览栏 | ⌘1、⌘2 |
| 在源码中查找和替换 | ⌘F |
| 插入 PowerPoint 当前页 | ⇧⌘P |
| 从磁盘选择图片或演示文稿 | ⇧⌘I |
| 立即编译 | ⌘回车 |
| 交稿前完整编译一次 | ⇧⌘回车 |
| 导出最近一次编译成功的 PDF | ⇧⌘E |

ArcTeX 会自动保存源码，并把预览 PDF 写到主文件旁边。如果文件夹里已经有一份无关的 `main.pdf`，会另取文件名，例如 `main-ArcTeX.pdf`。编译失败时，右侧仍会显示上次成功的版本。点「查看日志」找到第一条错误，修好并重新编译后再导出。

<details>
<summary>本地数据、常见问题和测试</summary>

- 偏好设置、幻灯片链接、同步备份和示例副本保存在 `~/Library/Application Support/ArcTeX/`。应用和 Tectonic 的缓存位于 `~/Library/Caches/` 下。项目可以放在本机内置盘或外置盘，请直接选择实际文件夹，路径中不要包含符号链接。
- 首次编译长时间没有完成时，检查网络并运行 `tectonic --version`。应用会在 Homebrew、`~/.cargo/bin` 和 `~/.local/bin` 中查找编译器。左下角的编译日志会显示缺失的宏包。
- 无法读取幻灯片时，先打开已保存的演示文稿，再检查「系统设置 → 隐私与安全性 → 自动化」。只有静态 PDF 时，可以用「文稿 → 从 PDF 选页…」。
- 在 macOS 桌面会话中，从源码目录运行 `./test.sh`。脚本会编译 Swift 测试、准备独立的 TeX 缓存，并检查行覆盖率是否达到 80%。测试会操作原生窗口，使用本地 Git 和 ZIP 验证同步。AI 回复和 PowerPoint 使用测试数据。可选的示例渲染检查 `Tests/Sample.sh` 还需要 Poppler。
- 在已有提交的 Git 工作副本里运行 `Tools/package.sh`，会从 `HEAD` 构建 Mac 应用包和源码包，输出到 `Release/`。

</details>
