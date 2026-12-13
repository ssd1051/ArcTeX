<p align="center">
  <img src="docs/images/icon.png" width="72" alt="ArcTeX">
</p>

<h1 align="center">ArcTeX</h1>

<p align="center">
  原生 macOS LaTeX 编辑器，支持极速编译、PowerPoint 插图实时更新和 Overleaf 双向同步。
</p>
<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong> · <a href="https://github.com/ssd1051/ArcTeX/releases/latest">下载 Apple 芯片版</a>
</p>

ArcTeX 专为科研论文写作设计，帮助研究者更快地修改插图和正文。临近截稿时，哪怕只改动图中的一个标注，也常常要重新导出 PDF、裁切、上传，再检查论文版面。

ArcTeX 支持**将 PowerPoint 幻灯片直接用作 LaTeX 插图**。在 PowerPoint 中调整标注、配色或布局后，ArcTeX 会自动将幻灯片导出为 PDF，沿用原有裁切范围并实时更新本地论文预览，无需反复手动导出和上传。

修改正文时，ArcTeX 可在原页预览改动的段落，同时在后台编译整篇文稿。通过 Overleaf 双向同步，作者可以集中提交修订后的插图和源码，并逐项核对合作者的修改。

![ArcTeX 主窗口，左侧为项目文件和大纲，中间为 LaTeX 源码，右侧为包含三棱镜插图的论文 PDF](docs/images/workspace-zh.png)

*左侧大纲用于定位章节，中间编辑区显示 LaTeX 源码，右侧实时预览 PDF。通过第 25 行旁的「编辑 ▾」菜单可打开关联的幻灯片或调整裁切范围。*

## 安装与运行

ArcTeX 支持 **macOS 14 及以上版本**，使用 **Tectonic** 编译 LaTeX。PowerPoint、AI 编辑和 Overleaf 同步均为可选功能。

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

## PowerPoint 插图联动

### 插入或替换插图

先在 Mac 版 Microsoft PowerPoint 中保存演示文稿。macOS 请求授权时，允许 ArcTeX 控制 PowerPoint。

| 1. 选择幻灯片 | 2. 设置裁切范围 |
| --- | --- |
| ![幻灯片选择窗口，第二页三棱镜示意图已选中](docs/images/slides-zh.png) | ![裁切框保留三棱镜示意图，排除幻灯片标题](docs/images/crop-zh.png) |
| 将演示文稿拖到源码空行，双击缩略图或按回车。如果 PowerPoint 已显示目标页，可直接选择「插入幻灯片」。 | 拖动边缘或角点调整裁切范围。「自动贴边」去除白边，「整页」恢复完整画面。选择「确定」插入图片。 |

ArcTeX 将插图保存为 `figures/` 目录下的单页 PDF，并在源码中插入 `\includegraphics` 命令。将演示文稿拖到已有的 `\includegraphics` 命令上即可替换插图，保留原命令中的宽度等参数，以及图注和标签。

如需将文稿中已有的插图与幻灯片关联，在工具栏选择「链接 PPT」，选中目标插图，再选择已打开的演示文稿中的当前页。

### 更新已关联的插图

在源码行号旁选择「编辑 ▾ → 在 PowerPoint 中编辑」。保持演示文稿打开并启用「实时编译」。修改图中的标注、配色或布局后，ArcTeX 会沿用已保存的裁切范围。仅当可见区域发生变化时，论文预览才会刷新。如需更改可见区域，选择「调整裁切范围…」。

<img src="docs/images/links-zh.png" width="420" alt="PowerPoint 链接面板，可立即刷新、编辑、暂停、断开链接或关闭自动保存">

关联的演示文稿默认开启自动保存。**保存范围涵盖整份文稿，包括其他幻灯片的改动**。如需手动保存，在底部状态栏打开「PPT 链接」，关闭「自动保存已链接的 PowerPoint 文稿」。

链接记录保存在本机。断开链接后，最近一次生成的插图 PDF 会保留在项目中。合作者取得 LaTeX 源码和插图 PDF 即可编译论文，无需原始演示文稿。

## 快速编译与实时 PDF 预览

启用「实时编译」后，ArcTeX 在输入短暂停顿时启动编译，并复用图片和交叉引用缓存，减少重复排版。对于支持局部排版的修改，编辑器会先在原页显示修改后的段落。后台编译完成后，分页、浮动插图位置和引用编号以整篇排版结果为准。

- 双击源码或 PDF 中的文字，可在两侧定位对应段落。
- 交稿前按 **⇧⌘回车** 执行完整编译。若编译失败，预览区会保留上次成功的 PDF。选择「查看日志」可定位错误。
- 按 **⇧⌘E** 导出最近一次编译成功的 PDF。ArcTeX 也会在主文件旁自动保存预览。如果同目录已有无关的 `main.pdf`，应用会使用其他文件名，例如 `main-ArcTeX.pdf`。

## Overleaf 双向同步

按 **⇧⌘O** 打开「文件 → Overleaf 双向同步…」。PowerPoint 插图会自动更新到本地项目。与 Overleaf 交换文件时，由作者核对并确认传输方向。

| Git 双向同步 | ZIP 导入与导出 |
| --- | --- |
| ![Overleaf 连接面板，包含项目网址和 Git 令牌输入框](docs/images/overleaf-zh.png) | ![导出源码 ZIP 前核对主文件、样式文件和插图 PDF](docs/images/sync-zh.png) |
| 对于已开通 Git 访问权限的项目，填写 Overleaf 项目网址和 Git 令牌，选择「连接并比较」。令牌仅用于本次会话。 | 「导入 ZIP」可对比本地项目与下载的源码。「导出源码 ZIP」生成可手动上传的压缩包。两种方式均无需 Git 权限。 |

选择文件名可对照两个版本。在 Git 模式下，逐项选择「上传」「下载」或「跳过」，再选择「确认更改…」。存在冲突的文件默认跳过。ArcTeX 会在覆盖本地文件前创建备份。同步时排除主文稿的预览 PDF，插图 PDF 可随源码一同上传。

## AI 辅助编辑

在本机安装并登录 Codex CLI（`codex`）、Claude Code（`claude`）或 Gemini CLI（`gemini`）。ArcTeX 会在 Homebrew 和常用的用户安装目录中检测这些命令行工具。

1. 选中段落，按 **⌘K** 打开 AI 编辑面板。未选择文字时，采纳的内容将插入光标所在位置。
2. 选择服务，输入编辑要求并按回车。
3. 核对生成的 LaTeX 内容。选择「应用建议」修改源码，或选择「放弃」保留原文。已应用的修改可按 **⌘Z** 撤销。

<img src="docs/images/assistant-zh.png" width="620" alt="AI 编辑面板展示合并英文句子的示例建议，以及放弃和应用建议按钮">

ArcTeX 将编辑指令和选区内容传递给所选命令行工具。服务商可能在云端处理这些内容，并使用相应账号的额度。

## 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 新建项目 / 打开项目 | ⌘N / ⌘O |
| 显示或隐藏文件栏 / PDF 预览栏 | ⌘1 / ⌘2 |
| 查找和替换 | ⌘F |
| 插入 PowerPoint 当前页 | ⇧⌘P |
| 从磁盘插入图片或演示文稿 | ⇧⌘I |
| 打开 AI 编辑面板 | ⌘K |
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
