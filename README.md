<p align="center">
  <img src="docs/images/icon.png" width="72" alt="ArcTeX">
</p>

<h1 align="center">ArcTeX</h1>

<p align="center">
  A native LaTeX editor for macOS with live PDF preview and figures linked to PowerPoint.
</p>
<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="https://github.com/ssd1051/ArcTeX/releases/latest">Download for Apple silicon</a>
</p>

Change a label in a PowerPoint slide and see the corrected figure in your paper. ArcTeX keeps the slide linked to a one-page PDF, so you can keep writing without exporting the figure again. Your paper stays in an ordinary folder of LaTeX files.

![ArcTeX showing the project outline, LaTeX source and the compiled optics paper with a linked prism diagram](docs/images/workspace-en.png)

In this example, **Refraction** in the outline takes you to the section. **Edit ▾** beside line 25 takes you back to the slide. Double-click a word in the PDF to find it in the source, or double-click the source to find it on the page.

## Get your first PDF

You need **macOS 14 or later** and **Tectonic**. If you use Homebrew, install the compiler with `brew install tectonic`. PowerPoint, an AI account and Overleaf are all optional.

- **Apple silicon** — Download the Mac arm64 ZIP from [Releases](https://github.com/ssd1051/ArcTeX/releases/latest), unzip it and move `ArcTeX.app` to Applications. The build is ad hoc signed and has no Apple notarization. If macOS blocks it, build locally using the commands below.
- **Build on your Mac** — Install the Xcode Command Line Tools with `xcode-select --install` if needed. The build uses the Swift compiler on your Mac and links the system frameworks and libarchive.

```sh
git clone https://github.com/ssd1051/ArcTeX.git
cd ArcTeX
./build.sh
open Build/ArcTeX.app
```

1. Open ArcTeX. It makes an editable copy of *The Geometry of Light*. The first compile can take several minutes while Tectonic downloads packages.
2. Change `Refraction` to `How light bends` in `main.tex`. Pause briefly and check the heading on the right. **Live Compile** in the bottom bar controls automatic builds.
3. Press **⌘O** to open your own project folder or `.tex` file. Choose **Edit Only** to inspect unfamiliar files before allowing TeX to read local files. Press **⌘N** to start a new paper.

**Interface language** — ArcTeX starts in English. Choose **ArcTeX → Language → 简体中文** or use the globe in the bottom-right corner. The choice persists across launches. Your open text, selection and undo history stay in place.

## Turn a slide into a figure

Save your presentation in Microsoft PowerPoint for Mac. When macOS asks, allow ArcTeX to control PowerPoint. You can insert a PDF, PNG or JPEG directly if you don't use PowerPoint.

| 1 · Pick a slide | 2 · Keep the figure |
| --- | --- |
| ![Slide picker with slide two selected](docs/images/slides-en.png) | ![Crop handles around the prism, leaving out the slide title](docs/images/crop-en.png) |
| Drop a presentation onto a blank line. Double-click a thumbnail or press Return. If the slide is already on screen, click **Insert Slide** instead. | Drag the handles to leave out the title. **Auto Crop** trims white edges. **Full Slide** resets the frame. Click **Confirm** to insert the PDF. |

ArcTeX saves the figure under `figures/` and inserts an `\includegraphics` command. To replace an existing figure, drop onto that command. Its width, caption and label stay in place.

**Need to fix the diagram later?** Choose **Edit ▾ → Edit in PowerPoint** beside the source line. Keep the presentation open while you edit. The preview refreshes when the visible part of the linked figure changes. Choose **Adjust Crop…** to reframe it.

<img src="docs/images/links-en.png" width="420" alt="PowerPoint Links panel with controls to refresh, edit, pause, unlink and turn off autosave">

**Autosave is on by default for linked presentations. It saves changes across the entire deck**, including edits to other slides. To manage saves yourself, open **PPT Links** in the bottom bar and turn off **Autosave linked PowerPoint presentations**. Unlinking leaves the last PDF in your paper. The link is stored on this Mac, so a coauthor only needs the project files and the PDF to compile.

## Review an AI edit

Install and sign in to one supported command-line tool on this Mac. ArcTeX looks for `codex` (Codex CLI), `claude` (Claude Code) or `gemini` (Gemini CLI) in common Homebrew and user-level installation folders.

1. Select a paragraph and press **⌘K**. Leave the selection empty to insert text at the cursor.
2. Choose the provider, type an instruction and press Return. ArcTeX passes the instruction and selected text to that CLI. The provider can process them remotely, and its usage limits apply.
3. Read the suggestion. **Apply Suggestion** changes the source and **Discard** leaves it alone. **⌘Z** undoes an applied edit.

<img src="docs/images/assistant-en.png" width="620" alt="Codex editing panel with a sample revision and separate Discard and Apply Suggestion buttons">

*This example uses a sample response. No account is needed to try the editor or compile the paper.*

## Share the project with Overleaf

Open **File → Overleaf Sync…** with **⇧⌘O**. Pick the method that matches how you work.

| Connect to a project | Review files before sharing |
| --- | --- |
| ![Overleaf project URL and token fields with the Git and ZIP options](docs/images/overleaf-en.png) | ![ZIP export review with the source, style file and linked PDF selected](docs/images/sync-en.png) |
| **Git Sync** needs Git access for the Overleaf project. Enter its URL and a Git access token, then click **Connect and Compare**. The token is used for the session. | **Import ZIP** compares downloaded sources. **Export ZIP** builds an archive for you to upload. ZIP transfers work without Git access. |

Click a file name to compare versions. Conflicting changes are skipped by default. Check each transfer direction before applying it. ArcTeX backs up local files before replacing them and excludes the main preview PDF from the transfer.

## Finish the paper

| What you want to do | Shortcut |
| --- | --- |
| Hide or restore the file list and the PDF pane | ⌘1 and ⌘2 |
| Find and replace in the source | ⌘F |
| Insert the current PowerPoint slide | ⇧⌘P |
| Choose an image or presentation from disk | ⇧⌘I |
| Compile now | ⌘Return |
| Run a full compile before sharing | ⇧⌘Return |
| Export the last successfully compiled PDF | ⇧⌘E |

ArcTeX autosaves the source and writes the preview PDF next to the main file. If an unrelated `main.pdf` already exists, it chooses a separate name such as `main-ArcTeX.pdf`. If compilation fails, the last good PDF stays visible. Click **View Log** to find the first error, fix it and compile again before exporting.

<details>
<summary>Local data, troubleshooting and tests</summary>

- Preferences, slide links, sync backups and the editable example live in `~/Library/Application Support/ArcTeX/`. The app and Tectonic keep caches under `~/Library/Caches/`. The source project can be on a local internal or external disk. Choose the folder directly. ArcTeX rejects symbolic links in project paths.
- If compilation stalls on first launch, check your connection and run `tectonic --version`. The app searches Homebrew, `~/.cargo/bin` and `~/.local/bin`. Check the bottom-left log for missing packages.
- If a slide cannot be read, open the saved presentation and check **System Settings → Privacy & Security → Automation**. To work from a static PDF, choose **Document → Choose Page from PDF…**.
- Run `./test.sh` from the checkout in a macOS desktop session. It builds the Swift tests, prepares an isolated TeX cache and checks at least 80% line coverage. The suite exercises native windows, local Git and ZIP transfers, and uses fixtures for AI responses and PowerPoint. The optional `Tests/Sample.sh` rendering check also needs Poppler.
- Run `Tools/package.sh` in a committed Git checkout to build the Mac and source archives from `HEAD`. The output goes to `Release/`.

</details>
